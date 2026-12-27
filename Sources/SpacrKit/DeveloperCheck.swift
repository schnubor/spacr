import Foundation
import Synchronization

/// A quick look at whether there is any code on this Mac, so people without it don't see sections about it.
public struct DeveloperCheck: Sendable, Equatable {
    public var hasProjects = false
    public var hasWorktrees = false

    public init(hasProjects: Bool = false, hasWorktrees: Bool = false) {
        self.hasProjects = hasProjects
        self.hasWorktrees = hasWorktrees
    }

    /// Deep enough for "Code/client/app" and "worktrees/app/fix", and shallow enough to take no time.
    private static let maximumDepth = 4

    /// Stops as soon as it knows both answers.
    @concurrent
    public static func look(in folders: [URL]) async -> DeveloperCheck {
        let state = Mutex(DeveloperCheck())
        let roots = ProjectScanner.withoutNested(folders).map { FileWalker<Int>.Node(path: $0, context: 0) }
        await FileWalker<Int>().walk(roots) { node, result in
            guard let entries = try? result.get() else { return [] }
            let git = entries.first { $0.name == ".git" }
            let isProject = git != nil || entries.contains { $0.kind == .file && ProjectScanner.evidence.contains($0.name) }
            let hasWorktrees = switch git?.kind {
            case .directory: Self.hasWorktrees(commonFolder: node.path + "/.git")
            case .file: Worktrees.link(of: node.path) != nil
            default: false
            }
            let isDone = state.withLock { state in
                state.hasProjects = state.hasProjects || isProject
                state.hasWorktrees = state.hasWorktrees || hasWorktrees
                return state.hasProjects && state.hasWorktrees
            }
            // Git knows the worktrees of a repository, so there is no need to look inside it.
            guard !isDone, git == nil, node.context < Self.maximumDepth else { return [] }
            return entries
                .filter { $0.kind == .directory && !$0.isMountPoint && $0.name != "node_modules" }
                .map { .init(path: node.path + "/" + $0.name, context: node.context + 1) }
        }
        return state.withLock { $0 }
    }

    /// Git keeps a record of worktrees that were deleted without telling it, so check that one is still there.
    private static func hasWorktrees(commonFolder: String) -> Bool {
        let records = commonFolder + "/worktrees"
        return ((try? FileManager.default.contentsOfDirectory(atPath: records)) ?? []).contains { name in
            let record = records + "/" + name
            guard let text = try? String(contentsOfFile: record + "/gitdir", encoding: .utf8) else { return false }
            let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return FileManager.default.fileExists(atPath: link.hasPrefix("/") ? link : record + "/" + link)
        }
    }
}
