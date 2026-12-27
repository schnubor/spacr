import Foundation
import Synchronization

/// A linked Git worktree: a second checkout of a repository, as coding agents create them.
/// The repository's main checkout is never one of these.
public struct Worktree: Identifiable, Sendable, Hashable {
    /// Why removing a worktree could lose work. Spacr leaves these alone.
    public enum Blocker: Error, Sendable, Hashable, LocalizedError {
        case uncommittedChanges(Int)
        case hiddenChanges
        case containsWorktree(String)
        case containsRepository(String)
        case commitsWithoutBranch
        case unfinishedOperation
        case submodules
        case locked
        case inUse
        case unreadable

        public var errorDescription: String? {
            switch self {
            case .uncommittedChanges(let count): "Has \(count) uncommitted change\(count == 1 ? "" : "s")"
            case .hiddenChanges: "Has files that Git was told to ignore changes in"
            case .containsWorktree(let name): "Contains another worktree, \(name)"
            case .containsRepository(let name): "Contains another repository, \(name)"
            case .commitsWithoutBranch: "Has commits that aren't on any branch"
            case .unfinishedOperation: "Is in the middle of a merge, rebase or bisect"
            case .submodules: "Contains submodules"
            case .locked: "Is locked in Git"
            case .inUse: "A program is running in it"
            case .unreadable: "Git couldn't check it"
            }
        }
    }

    public var url: URL
    /// The repository's main checkout.
    public var repository: URL
    public var branch: String?
    public var lastUsed: Date?
    public var blocker: Blocker?
    /// Files that are in no commit because Git ignores them, and that differ from the main checkout.
    /// Usually `.env` files. They go when the worktree goes.
    public var ignoredFiles: [String] = []
    /// Unknown until measured.
    public var size: Measurement?

    public var id: String { url.plainPath }
    public var name: String { url.lastPathComponent }

    public var item: ReclaimableItem {
        ReclaimableItem(
            target: .worktree(url), name: name, detail: branch ?? "", advice: .review, date: lastUsed,
            size: size ?? Measurement())
    }
}

/// Finds out what would be lost with a worktree, and removes it if the answer is nothing.
enum Worktrees {
    /// One entry of `git worktree list`.
    struct Entry: Sendable, Equatable {
        var path: String
        var branch: String?
        var isDetached = false
        var isLocked = false
        var isPrunable = false
    }

    /// Where a worktree's own Git data lives, and the repository it belongs to.
    struct Link: Sendable {
        /// `<repository>/.git/worktrees/<id>`
        var adminFolder: String
        /// `<repository>/.git`
        var commonFolder: String
    }

    /// Nil unless the folder is a linked worktree. In a main checkout `.git` is a folder, not a file.
    static func link(of path: String) -> Link? {
        guard
            let text = try? String(contentsOfFile: path + "/.git", encoding: .utf8), text.hasPrefix("gitdir: ")
        else { return nil }
        var admin = text.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)
        if !admin.hasPrefix("/") { admin = URL(filePath: path + "/" + admin).standardizedFileURL.plainPath }
        let parts = admin.components(separatedBy: "/worktrees/")
        guard parts.count > 1, let id = parts.last, !id.contains("/") else { return nil }
        return Link(adminFolder: admin, commonFolder: parts.dropLast().joined(separator: "/worktrees/"))
    }

    /// The main checkout comes first, as in Git's own output.
    static func list(commonFolder: String) async throws -> [Entry] {
        parse(try await Git.run(["--git-dir", commonFolder, "worktree", "list", "--porcelain", "-z"]))
    }

    static func parse(_ output: String) -> [Entry] {
        var entries: [Entry] = []
        for line in Git.fields(output) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : nil
            switch parts.first {
            case "worktree": entries.append(Entry(path: value ?? ""))
            case "branch": entries[entries.count - 1].branch = value?.replacing("refs/heads/", with: "", maxReplacements: 1)
            case "detached": entries[entries.count - 1].isDetached = true
            case "locked": entries[entries.count - 1].isLocked = true
            case "prunable": entries[entries.count - 1].isPrunable = true
            default: break
            }
        }
        return entries
    }

    /// Working folders of the user's running programs: terminals, agents, dev servers.
    static func foldersInUse() async -> [String]? {
        // lsof exits with an error if it can't look at a single process, so ignore its status.
        guard
            let data = try? await Shell.run(
                "/bin/sh", ["-c", "/usr/sbin/lsof -a -d cwd -u \(getuid()) -Fn 2>/dev/null; exit 0"])
        else { return nil }
        let folders = String(decoding: data, as: UTF8.self).split(separator: "\n")
            .filter { $0.hasPrefix("n/") }.map { String($0.dropFirst()) }
        // This process always has a working folder, so an empty answer means the check failed.
        return folders.isEmpty ? nil : folders
    }

    struct Findings: Sendable {
        var blocker: Worktree.Blocker?
        var ignoredFiles: [String] = []
    }

    /// Git's own check before removing a worktree only covers uncommitted changes. It says nothing
    /// about ignored files, and that includes other worktrees inside an ignored folder.
    /// Throws if cancelled, because a check that stopped halfway has not shown that anything is safe.
    static func inspect(_ entry: Entry, all: [Entry], inUse: [String]?) async throws(CancellationError) -> Findings {
        let path = entry.path
        let inside = path + "/"
        guard let link = link(of: path) else { return Findings(blocker: .unreadable) }

        if entry.isLocked { return Findings(blocker: .locked) }
        if let nested = all.first(where: { $0.path.hasPrefix(inside) && !$0.isPrunable }) {
            return Findings(blocker: .containsWorktree(URL(filePath: nested.path).lastPathComponent))
        }
        guard let inUse else { return Findings(blocker: .unreadable) }
        if inUse.contains(where: { $0 == path || $0.hasPrefix(inside) }) { return Findings(blocker: .inUse) }

        let exists = { (name: String) in FileManager.default.fileExists(atPath: link.adminFolder + "/" + name) }
        let operations = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply", "sequencer"]
        if operations.contains(where: exists) { return Findings(blocker: .unfinishedOperation) }
        if exists("modules") { return Findings(blocker: .submodules) }

        do {
            if entry.isDetached {
                let refs = try await Git.run(["-C", path, "for-each-ref", "--count=1", "--contains", "HEAD", "--format=%(refname)"])
                if refs.isEmpty { return Findings(blocker: .commitsWithoutBranch) }
            }
            // The flags override settings that could hide files from us. "matching" lists ignored
            // folders without looking inside; "traditional" does, and takes 25 times as long.
            let status = try await Git.run([
                "-C", path, "status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=normal",
                "--ignored=matching", "--ignore-submodules=none",
            ])
            let lines = Git.fields(status).filter { !$0.isEmpty }
            let changes = lines.count { !$0.hasPrefix("!! ") }
            if changes > 0 { return Findings(blocker: .uncommittedChanges(changes)) }

            // Lower case and "S" mark files whose changes `git status` does not report.
            let flagged = Git.fields(try await Git.run(["-C", path, "ls-files", "-v", "-z"])).contains { line in
                guard let tag = line.first, tag.isLowercase || tag == "S" else { return false }
                return FileManager.default.fileExists(atPath: inside + line.dropFirst(2))
            }
            if flagged { return Findings(blocker: .hiddenChanges) }

            let ignored = lines.map { String($0.dropFirst(3)) }.filter { !isGenerated($0) }
            // Git reports a repository in any other folder as a change, so only these need a search.
            let folders = ignored.filter { $0.hasSuffix("/") }.map { inside + $0.dropLast() }
            if let nested = try await nestedRepository(in: folders) { return Findings(blocker: .containsRepository(nested)) }

            let main = all.first?.path
            return Findings(ignoredFiles: ignored.filter { !isCopy($0, of: main, in: path) }.sorted(by: envFirst))
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return Findings(blocker: .unreadable)
        }
    }

    /// A repository cloned into an ignored folder is invisible to Git. Clones that tools keep among
    /// dependencies and build output don't count, because they can be fetched again.
    private static func nestedRepository(in folders: [String]) async throws -> String? {
        let found = Mutex<String?>(nil)
        await FileWalker<Void>().walk(folders.map { .init(path: $0, context: ()) }) { node, result in
            guard let entries = try? result.get() else { return [] }
            if entries.contains(where: { $0.name == ".git" }) {
                found.withLock { $0 = URL(filePath: node.path).lastPathComponent }
            }
            if found.withLock({ $0 }) != nil { return [] }
            return entries
                .filter { $0.kind == .directory && !generatedFolders.contains($0.name) }
                .map { .init(path: node.path + "/" + $0.name, context: ()) }
        }
        try Task.checkCancellation()
        return found.withLock { $0 }
    }

    private static let generatedFolders: Set<String> = [
        "node_modules", ".next", ".nuxt", ".turbo", ".svelte-kit", ".parcel-cache", ".angular", ".cache", ".vercel",
        "dist", "build", "out", "coverage", "target", ".build", "Pods", ".venv", "venv", ".gradle", ".dart_tool",
        "test-results", "playwright-report", ".husky", "__pycache__", ".pytest_cache", "DerivedData", ".vitest-attachments",
    ]

    private static func isGenerated(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains(where: generatedFolders.contains) { return true }
        guard let name = parts.last else { return true }
        return name == ".DS_Store" || ["tsbuildinfo", "log", "pyc"].contains((name as NSString).pathExtension)
    }

    private static func isCopy(_ file: String, of main: String?, in path: String) -> Bool {
        guard let main, !file.hasSuffix("/") else { return false }
        return FileManager.default.contentsEqual(atPath: path + "/" + file, andPath: main + "/" + file)
    }

    private static func envFirst(_ a: String, _ b: String) -> Bool {
        let isEnv = { (path: String) in (path as NSString).lastPathComponent.hasPrefix(".env") }
        return isEnv(a) == isEnv(b) ? a < b : isEnv(a)
    }

    struct NotAWorktree: Error, LocalizedError {
        var errorDescription: String? { "It is not a linked Git worktree." }
    }

    /// Checks everything again first, because work may have started here since the scan.
    /// The branch and its commits stay in the repository.
    /// - Parameter moveAway: Moves the folder instead of deleting it.
    static func remove(_ url: URL, moveAway: (@Sendable (URL) throws -> Void)? = nil) async throws {
        // Git reports real paths, so compare with those.
        let path = url.resolvingSymlinksInPath().plainPath
        guard let link = link(of: path) else { throw NotAWorktree() }
        let all = try await list(commonFolder: link.commonFolder)
        guard let entry = all.dropFirst().first(where: { samePath($0.path, path) }) else { throw NotAWorktree() }
        if let blocker = try await inspect(entry, all: all, inUse: foldersInUse()).blocker { throw blocker }
        try Task.checkCancellation()

        let removal = ["--git-dir", link.commonFolder, "worktree", "remove", entry.path]
        if let moveAway {
            try moveAway(URL(filePath: path, directoryHint: .notDirectory))
            // The folder is gone, so this only clears the repository's record of it.
            // Git tidies that up by itself eventually, so a failure here doesn't matter.
            _ = try? await Git.run(removal)
        } else {
            // Without --force, so Git refuses if it finds changes after all.
            _ = try await Git.run(removal)
        }
    }

    static func samePath(_ a: String, _ b: String) -> Bool {
        a == b || URL(filePath: a).resolvingSymlinksInPath().plainPath == URL(filePath: b).resolvingSymlinksInPath().plainPath
    }
}
