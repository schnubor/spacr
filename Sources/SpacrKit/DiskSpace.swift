import Foundation

public struct DiskSpace: Sendable, Equatable {
    public var total: Int64
    public var free: Int64
    public var used: Int64 { max(0, total - free) }

    public init(total: Int64, free: Int64) {
        self.total = total
        self.free = free
    }

    /// Uses the same "available" figure as Finder, which includes space macOS can purge on its own.
    public static func current(for url: URL = FileManager.default.homeDirectoryForCurrentUser) -> DiskSpace? {
        let fresh = URL(filePath: url.plainPath) // resource values are cached per URL
        guard
            let values = try? fresh.resourceValues(forKeys: [
                .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
            ]),
            let total = values.volumeTotalCapacity
        else { return nil }
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        let plain = Int64(values.volumeAvailableCapacity ?? 0)
        return DiskSpace(total: Int64(total), free: important > 0 ? important : plain)
    }
}
