import Foundation

/// Something Spacr can remove.
public struct ReclaimableItem: Identifiable, Sendable, Hashable {
    public enum Target: Sendable, Hashable {
        case path(URL)
        /// Simulators are removed through `simctl`; deleting their folder confuses Xcode.
        case simulator(udid: String)
        /// A system version that simulators run. Also removed through `simctl`.
        case simulatorRuntime(id: String)
        /// Cleaned by pnpm, because projects can link straight into it.
        case pnpmStore(URL)
        /// A linked Git worktree. Removed through Git, so the repository forgets it too.
        case worktree(URL)
        /// Deletes the contents of the Trash.
        case trash(URL)
    }

    public enum Advice: Sendable, Hashable {
        /// Comes back by itself when needed. Selected by default.
        case safe
        /// Worth a look first. Never selected by default.
        case review
    }

    public var target: Target
    public var name: String
    public var detail: String
    public var note: String?
    public var advice: Advice
    /// Personal files only ever go to the Trash, so a mistake can be undone.
    public var isPersonal: Bool
    /// The app this belongs to, used for its icon.
    public var bundleID: String?
    public var date: Date?
    public var size: Measurement

    public init(
        target: Target, name: String, detail: String = "", note: String? = nil, advice: Advice,
        isPersonal: Bool = false, bundleID: String? = nil, date: Date? = nil, size: Measurement = Measurement()
    ) {
        self.target = target
        self.name = name
        self.detail = detail
        self.note = note
        self.advice = advice
        self.isPersonal = isPersonal
        self.bundleID = bundleID
        self.date = date
        self.size = size
    }

    public var id: String {
        switch target {
        case .path(let url), .worktree(let url): url.plainPath
        case .simulator(let udid): "simulator:" + udid
        case .simulatorRuntime(let id): "runtime:" + id
        case .pnpmStore(let url): "pnpm:" + url.plainPath
        case .trash(let url): "trash:" + url.plainPath
        }
    }

    public var url: URL? {
        switch target {
        case .path(let url), .worktree(let url), .trash(let url), .pnpmStore(let url): url
        case .simulator, .simulatorRuntime: nil
        }
    }

    /// What to measure to know how much space comes back.
    var measuredURL: URL? {
        // pnpm also removes unused packages from "links", but only pnpm can tell which those are.
        // So this is the least you get back.
        if case .pnpmStore(let url) = target { url.appending(path: "files") } else { url }
    }

    /// Whether the item can go to the Trash instead of being deleted right away.
    public var canBeTrashed: Bool {
        switch target {
        case .path, .worktree: true
        case .simulator, .simulatorRuntime, .pnpmStore, .trash: false
        }
    }
}

extension Sequence<ReclaimableItem> {
    public var totalReclaimable: Int64 { reduce(0) { $0 + $1.size.reclaimable } }
}
