import Foundation

public struct RemovalReport: Sendable {
    public struct Failure: Sendable, Identifiable {
        public var id: String
        public var name: String
        public var reason: String
        /// macOS blocked it, so giving Spacr more access could help.
        public var isPermission: Bool
    }

    public var deleted: [ReclaimableItem] = []
    public var trashed: [ReclaimableItem] = []
    public var failures: [Failure] = []

    public init() {}

    public var removedIDs: Set<String> { Set((deleted + trashed).map(\.id)) }
}

public struct Remover: Sendable {
    public enum Mode: Sendable {
        /// Moves items to the Trash. Space comes back once the Trash is emptied.
        case trash
        /// Deletes items right away, except personal files, which still go to the Trash.
        case delete
    }

    struct NotTrashable: Error, LocalizedError {
        var errorDescription: String? { "It can only be deleted, not moved to the Trash." }
    }

    public typealias TrashFile = @Sendable (URL) throws -> Void
    public typealias DeleteSimulator = @Sendable (String) async throws -> Void
    public typealias PruneStore = @Sendable (URL) async throws -> Void

    private let pathGuard: PathGuard
    private let trashFile: TrashFile
    private let deleteSimulator: DeleteSimulator
    private let deleteRuntime: DeleteSimulator
    private let pruneStore: PruneStore

    public init(
        pathGuard: PathGuard,
        trashFile: @escaping TrashFile = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        deleteSimulator: @escaping DeleteSimulator = { try await Simulators.delete(udid: $0) },
        deleteRuntime: @escaping DeleteSimulator = { try await Simulators.deleteRuntime(id: $0) },
        pruneStore: @escaping PruneStore = { try await Pnpm.prune($0) }
    ) {
        self.pathGuard = pathGuard
        self.trashFile = trashFile
        self.deleteSimulator = deleteSimulator
        self.deleteRuntime = deleteRuntime
        self.pruneStore = pruneStore
    }

    /// Works through every item even if some fail, and reports exactly what happened to each.
    /// Cancelling the task finishes the current item and leaves the rest.
    @concurrent
    public func remove(
        _ items: [ReclaimableItem], mode: Mode,
        onProgress: @escaping @Sendable (Int) -> Void = { _ in }
    ) async -> RemovalReport {
        var report = RemovalReport()
        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }
            do {
                // "Move to Trash" promises an undo, so it must never delete for good.
                if mode == .trash, !item.canBeTrashed { throw NotTrashable() }
                switch item.target {
                case .path(let url):
                    try pathGuard.check(url)
                    let url = URL(filePath: url.plainPath, directoryHint: .notDirectory)
                    if mode == .trash || item.isPersonal {
                        try trashFile(url)
                        report.trashed.append(item)
                    } else {
                        try FileManager.default.removeItem(at: url)
                        report.deleted.append(item)
                    }
                case .worktree(let url):
                    try pathGuard.check(url)
                    if mode == .trash {
                        try await Worktrees.remove(url, moveAway: trashFile)
                        report.trashed.append(item)
                    } else {
                        try await Worktrees.remove(url)
                        report.deleted.append(item)
                    }
                case .simulator(let udid):
                    try await deleteSimulator(udid)
                    report.deleted.append(item)
                case .simulatorRuntime(let id):
                    try await deleteRuntime(id)
                    report.deleted.append(item)
                case .pnpmStore(let url):
                    try await pruneStore(url)
                    report.deleted.append(item)
                case .trash(let url):
                    try emptyTrash(url)
                    report.deleted.append(item)
                }
            } catch is CancellationError {
                break // stopped before anything happened to this item
            } catch {
                let isPermission = Self.isPermission(error)
                report.failures.append(.init(
                    id: item.id, name: item.name,
                    reason: isPermission ? "macOS did not allow it." : error.localizedDescription, isPermission: isPermission))
            }
            onProgress(index + 1)
        }
        return report
    }

    private func emptyTrash(_ url: URL) throws {
        guard url.lastPathComponent == ".Trash" else { throw PathGuard.Refusal.protected }
        var firstError: (any Error)?
        for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            do { try FileManager.default.removeItem(at: child) } catch { firstError = firstError ?? error }
        }
        if let firstError { throw firstError }
    }

    private static func isPermission(_ error: any Error) -> Bool {
        let cocoa = error as NSError
        let underlying = cocoa.userInfo[NSUnderlyingErrorKey] as? NSError
        return [cocoa, underlying].compactMap(\.self).contains {
            ($0.domain == NSCocoaErrorDomain && [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains($0.code))
                || ($0.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains($0.code))
        }
    }
}
