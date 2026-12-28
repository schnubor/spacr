import Foundation
import Synchronization

/// How big your folders were at one moment.
public struct FolderSnapshot: Codable, Sendable, Equatable {
    public var date: Date
    /// Used space on the whole disk, to tell how much changed outside the home folder.
    public var diskUsed: Int64
    public var fileCount: Int
    /// Bytes by path. Paths in the home folder are relative to it, others start with "/", and "" is the sum
    /// of everything. Each size includes everything inside.
    /// Folders below `minimumSize` are left out and only count towards their parents.
    public var sizes: [String: Int64]
    /// Folders Spacr could not look into, or left alone so macOS would not ask for permission.
    public var unreadable: [String]

    static let minimumSize: Int64 = 5_000_000
}

public struct FolderScanner: Sendable {
    /// Places outside the home folder where space tends to disappear.
    public static let commonOutsideFolders = [
        "/Applications", "/Library", "/Users/Shared", "/opt", "/private/tmp", "/private/var/folders",
    ]

    /// Deeper folders count towards the last one tracked. Deep enough for a project's node_modules.
    private static let maximumDepth = 7
    /// Changes inside these are never interesting on their own.
    private static let opaqueFolders: Set<String> = ["node_modules", ".git"]
    /// Without Full Disk Access, macOS asks for permission for each of these.
    private static let privateFolders: Set<String> = [
        "Library/Containers", "Library/Group Containers", "Library/Mobile Documents", "Library/CloudStorage",
    ]
    private static let privatePackages: Set<String> = ["photoslibrary", "musiclibrary", "tvlibrary"]

    private struct Place: Sendable {
        var bucket: Int
        /// Relative path if this folder has a bucket of its own.
        var path: String?
        var depth: Int
    }

    private struct State: Sendable {
        /// Parents always come before their children.
        var parents = [-1]
        var paths = [""]
        var bytes: [Int64] = [0]
        var unreadable: [String] = []
        var files = 0
        var lastUpdate = ContinuousClock.now
    }

    private let home: URL
    private let outsideFolders: [String]
    private let hasFullDiskAccess: Bool
    private let inBackground: Bool

    public init(home: URL, outsideFolders: [String] = [], hasFullDiskAccess: Bool, inBackground: Bool = false) {
        self.home = home
        self.outsideFolders = outsideFolders
        self.hasFullDiskAccess = hasFullDiskAccess
        self.inBackground = inBackground
    }

    /// Takes minutes on a full disk. Returns nil if it was cancelled, because half a snapshot
    /// would look as if the other half had been deleted.
    @concurrent
    public func scan(onProgress: @escaping @Sendable (_ files: Int) -> Void = { _ in }) async -> FolderSnapshot? {
        let hasFullDiskAccess = hasFullDiskAccess
        var initial = State()
        var roots = [FileWalker<Place>.Node(path: home.plainPath, context: Place(bucket: 0, path: "", depth: 0))]
        for folder in outsideFolders {
            initial.parents.append(0)
            initial.paths.append(folder)
            initial.bytes.append(0)
            roots.append(.init(path: folder, context: Place(bucket: initial.paths.count - 1, path: folder, depth: 0)))
        }
        let state = Mutex(initial)

        await FileWalker<Place>(inBackground: inBackground).walk(roots) { node, result in
            let place = node.context
            let entries: [FileEntry]
            switch result {
            case .success(let found): entries = found
            case .failure(let error):
                // Folders come and go while the scan runs. Only the ones still there are unreadable.
                if let path = place.path, error.code != ENOENT { state.withLock { $0.unreadable.append(path) } }
                return []
            }

            var bytes: Int64 = 0
            var files = 0
            var folders: [(name: String, path: String?)] = []
            for entry in entries {
                if entry.kind != .directory {
                    bytes += entry.share
                    files += 1
                } else if !entry.isMountPoint {
                    let path = place.path.map { $0.isEmpty ? entry.name : $0 + "/" + entry.name }
                    let isTracked = place.depth < Self.maximumDepth && !Self.isOpaque(node.path)
                    folders.append((entry.name, isTracked ? path : nil))
                }
            }

            let (children, update) = state.withLock { state in
                state.bytes[place.bucket] += bytes
                state.files += files
                let children = folders.compactMap { folder -> FileWalker<Place>.Node? in
                    let path = node.path + "/" + folder.name
                    guard let relative = folder.path else {
                        return .init(path: path, context: Place(bucket: place.bucket, path: nil, depth: place.depth + 1))
                    }
                    if !hasFullDiskAccess, Self.isPrivate(relative) {
                        state.unreadable.append(relative)
                        return nil
                    }
                    state.parents.append(place.bucket)
                    state.paths.append(relative)
                    state.bytes.append(0)
                    return .init(path: path, context: Place(bucket: state.paths.count - 1, path: relative, depth: place.depth + 1))
                }
                guard state.lastUpdate.duration(to: .now) > .milliseconds(250) else { return (children, nil as Int?) }
                state.lastUpdate = .now
                return (children, state.files)
            }
            if let update { onProgress(update) }
            return children
        }

        guard !Task.isCancelled, let disk = DiskSpace.current(for: home) else { return nil }
        var result = state.withLock { $0 }
        guard !result.unreadable.contains("") else { return nil }
        for index in result.parents.indices.dropFirst().reversed() {
            result.bytes[result.parents[index]] += result.bytes[index]
        }
        var sizes = ["": result.bytes[0]]
        for (path, bytes) in zip(result.paths, result.bytes) where bytes >= FolderSnapshot.minimumSize { sizes[path] = bytes }
        return FolderSnapshot(
            // Whole seconds, because the file name of a snapshot is its date.
            date: Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down)),
            diskUsed: disk.used, fileCount: result.files, sizes: sizes, unreadable: result.unreadable.sorted())
    }

    private static func isOpaque(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return opaqueFolders.contains(name)
            || LargeFileScanner.packageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private static func isPrivate(_ path: String) -> Bool {
        privateFolders.contains(path) || privatePackages.contains((path as NSString).pathExtension.lowercased())
    }
}

extension FileEntry {
    /// This file's part of the space it occupies together with its hard links and clones. The parts add
    /// up to what is really used, so a new clone of an old file does not look like growth.
    var share: Int64 { allocated / Int64(max(1, hardLinks)) / Int64(max(1, cloneCount)) }
}

/// Keeps snapshots as files, one per scan.
public struct SnapshotStore: Sendable {
    private static let maximumCount = 90
    private let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// Newest first.
    public func dates() -> [Date] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.plainPath)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .compactMap { TimeInterval($0.dropLast(5)) }
            .map { Date(timeIntervalSince1970: $0) }
            .sorted(by: >)
    }

    public func load(_ date: Date) throws -> FolderSnapshot {
        try JSONDecoder().decode(FolderSnapshot.self, from: Data(contentsOf: file(date)))
    }

    /// Saves a snapshot and drops the ones no longer worth keeping.
    public func save(_ snapshot: FolderSnapshot) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: file(snapshot.date), options: .atomic)
        for date in Self.expired(dates()) { try? FileManager.default.removeItem(at: file(date)) }
    }

    private func file(_ date: Date) -> URL { folder.appending(path: "\(Int(date.timeIntervalSince1970)).json") }

    /// Keeps every snapshot of the latest day, and the last one of each day before.
    static func expired(_ dates: [Date], calendar: Calendar = .current) -> [Date] {
        guard let latest = dates.max() else { return [] }
        var days: Set<Date> = []
        let kept = dates.sorted(by: >).filter { date in
            days.insert(calendar.startOfDay(for: date)).inserted || calendar.isDate(date, inSameDayAs: latest)
        }.prefix(maximumCount)
        return dates.filter { !kept.contains($0) }
    }
}
