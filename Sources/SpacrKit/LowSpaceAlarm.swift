/// Decides when to warn about low disk space: once when it runs low, and again only after there was
/// clearly enough in between.
public struct LowSpaceAlarm: Sendable, Equatable {
    public private(set) var hasWarned: Bool

    public init(hasWarned: Bool = false) { self.hasWarned = hasWarned }

    public mutating func shouldWarn(free: Int64, limit: Int64) -> Bool {
        if free < limit {
            defer { hasWarned = true }
            return !hasWarned
        }
        // Free space goes up and down all the time, so being just above the limit is not enough.
        if free >= limit + limit / 10 { hasWarned = false }
        return false
    }
}
