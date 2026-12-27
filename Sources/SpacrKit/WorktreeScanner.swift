import Foundation
import Synchronization

/// Finds linked worktrees of the repositories in a set of folders.
public struct WorktreeScanner: Sendable {
    /// Reading a large checkout's status is mostly waiting for the disk.
    private static let parallelChecks = 6

    private let home: URL

    public init(home: URL) { self.home = home }

    /// Finds every worktree and checks what would be lost with it. Oldest first.
    /// Cancelling the task returns the ones checked until then.
    @concurrent
    public func scan(
        _ folders: [URL], onUpdate: @escaping @Sendable (_ checked: [Worktree], _ total: Int) -> Void = { _, _ in }
    ) async -> [Worktree] {
        guard await Shell.hasDeveloperTools() else { return [] }
        let inUse = await Worktrees.foldersInUse()
        let homePath = home.resolvingSymlinksInPath().plainPath

        var jobs: [(entry: Worktrees.Entry, all: [Worktrees.Entry], lastUsed: Date?)] = []
        for repository in await repositories(in: folders) {
            guard let all = try? await Worktrees.list(commonFolder: repository) else { continue }
            for entry in all.dropFirst() where !entry.isPrunable {
                let path = URL(filePath: entry.path).resolvingSymlinksInPath().plainPath
                guard path.hasPrefix(homePath + "/") else { continue }
                jobs.append((entry, all, Self.lastUsed(entry.path)))
            }
        }
        jobs.sort { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }

        let total = jobs.count
        onUpdate([], total)
        return await withTaskGroup(of: Worktree?.self) { group in
            var waiting = jobs.makeIterator()
            var checked: [Worktree] = []
            func startNext() {
                guard !Task.isCancelled, let job = waiting.next() else { return }
                group.addTask {
                    guard let findings = try? await Worktrees.inspect(job.entry, all: job.all, inUse: inUse) else { return nil }
                    return Worktree(
                        url: URL(filePath: job.entry.path), repository: URL(filePath: job.all[0].path),
                        branch: job.entry.branch, lastUsed: job.lastUsed, blocker: findings.blocker,
                        ignoredFiles: findings.ignoredFiles)
                }
            }
            for _ in 0..<Self.parallelChecks { startNext() }
            for await worktree in group {
                if let worktree {
                    checked.append(worktree)
                    onUpdate(Self.sorted(checked), total)
                }
                startNext()
            }
            return Self.sorted(checked)
        }
    }

    /// Measures worktrees in the given order. Cancelling the task stops it.
    @concurrent
    public func measure(_ worktrees: [Worktree], onFinish: @escaping @Sendable (Worktree.ID, Measurement) -> Void) async {
        _ = await DiskMeasure.measure(worktrees.map(\.id)) { onFinish(worktrees[$0].id, $1) }
    }

    private static func sorted(_ worktrees: [Worktree]) -> [Worktree] {
        worktrees.sorted { ($0.lastUsed ?? .distantPast, $0.id) < ($1.lastUsed ?? .distantPast, $1.id) }
    }

    /// The latest of the last commit or checkout, the last `git add`, and the last change to the folder itself.
    private static func lastUsed(_ path: String) -> Date? {
        guard let admin = Worktrees.link(of: path)?.adminFolder else { return nil }
        return [admin + "/logs/HEAD", admin + "/HEAD", admin + "/index", path].compactMap {
            try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date
        }.max()
    }

    /// Shared Git folders of all repositories that have worktrees. Stops at each repository,
    /// because Git knows where its worktrees are, so there is no need to search through them.
    private func repositories(in folders: [URL]) async -> [String] {
        let found = Mutex<Set<String>>([])
        let roots = ProjectScanner.withoutNested(folders).map { FileWalker<Void>.Node(path: $0, context: ()) }
        await FileWalker<Void>().walk(roots) { node, result in
            guard let entries = try? result.get() else { return [] }
            if let git = entries.first(where: { $0.name == ".git" }) {
                let common: String? = switch git.kind {
                case .directory: node.path + "/.git"
                case .file: Worktrees.link(of: node.path)?.commonFolder
                default: nil
                }
                if let common, let resolved = realpath(common, nil) {
                    defer { free(resolved) }
                    let path = String(cString: resolved)
                    if FileManager.default.fileExists(atPath: path + "/worktrees") { found.withLock { _ = $0.insert(path) } }
                }
                return []
            }
            return entries
                .filter { $0.kind == .directory && !$0.isMountPoint && $0.name != "node_modules" }
                .map { .init(path: node.path + "/" + $0.name, context: ()) }
        }
        return found.withLock { $0 }.sorted()
    }
}
