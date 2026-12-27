import Foundation

/// What changed between two snapshots.
public struct Growth: Sendable, Equatable {
    public struct Change: Identifiable, Sendable, Equatable {
        /// Relative to the home folder, or starting with "/" outside of it. "" stands for many small
        /// changes all over the place.
        public var path: String
        public var bytes: Int64
        /// Size of the whole folder now.
        public var size: Int64
        /// Some folders inside are listed on their own, and this is only what is left.
        public var isRemainder: Bool

        public var id: String { path }
    }

    public static let defaultMinimum: Int64 = 100_000_000

    public var from: Date
    public var to: Date
    /// Change of the used space on the whole disk.
    public var disk: Int64
    /// The part of it that is not in any folder Spacr compared, such as macOS itself.
    public var outside: Int64
    /// Biggest first. No change is counted twice.
    public var grown: [Change]
    /// Biggest first, with negative bytes.
    public var shrunk: [Change]

    public init(from old: FolderSnapshot, to new: FolderSnapshot, minimum: Int64 = defaultMinimum) {
        // A folder only one of the scans could look into did not grow or shrink, so leave it out of both.
        let hidden = Set(old.unreadable).symmetricDifference(new.unreadable)
        let before = Self.sizes(of: old, without: hidden)
        let after = Self.sizes(of: new, without: hidden)

        var children: [String: [String]] = [:]
        for path in Set(before.keys).union(after.keys) where !path.isEmpty {
            children[Self.parent(of: path), default: []].append(path)
        }

        /// Goes down to the folders that explain a change, so you see "Claude/vm_bundles" and not "Library".
        func explain(_ path: String) -> [Change] {
            let size = after[path] ?? 0
            let bytes = size - (before[path] ?? 0)
            // Folders that are new or gone are one change, whatever is in them.
            let isWhole = before[path] == nil || after[path] == nil
            let inside = isWhole ? [] : (children[path] ?? []).flatMap(explain)
            let rest = bytes - inside.reduce(0) { $0 + $1.bytes }
            guard abs(rest) >= minimum else { return inside }
            return inside + [Change(path: path, bytes: rest, size: size, isRemainder: !inside.isEmpty)]
        }

        let changes = explain("")
        from = old.date
        to = new.date
        disk = new.diskUsed - old.diskUsed
        outside = disk - ((after[""] ?? 0) - (before[""] ?? 0))
        grown = changes.filter { $0.bytes > 0 }.sorted { ($0.bytes, $1.path) > ($1.bytes, $0.path) }
        shrunk = changes.filter { $0.bytes < 0 }.sorted { ($0.bytes, $0.path) < ($1.bytes, $1.path) }
    }

    /// The snapshot to compare with by default: at least a day old if there is one, because
    /// little changes between two scans in a row.
    public static func defaultBaseline(for latest: Date, in dates: [Date]) -> Date? {
        let earlier = dates.filter { $0 < latest }
        return earlier.filter { latest.timeIntervalSince($0) >= 86_400 }.max() ?? earlier.max()
    }

    private static func parent(of path: String) -> String {
        if FolderScanner.commonOutsideFolders.contains(path) { return "" }
        return path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    }

    private static func sizes(of snapshot: FolderSnapshot, without hidden: Set<String>) -> [String: Int64] {
        var sizes = snapshot.sizes
        for path in hidden {
            // Already gone if a folder around it is hidden as well.
            guard let bytes = sizes[path] else { continue }
            sizes = sizes.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
            var ancestor = path
            while !ancestor.isEmpty {
                ancestor = parent(of: ancestor)
                sizes[ancestor]? -= bytes
            }
        }
        return sizes
    }
}
