import Foundation
import Synchronization
import Testing
@testable import SpacrKit

/// Real repositories in a throwaway folder: `Code/app`, with worktrees added by each test.
@Suite struct WorktreeTests {
    private struct Repo {
        let box: Sandbox
        var app: URL { box.home.appending(path: "Code/app") }

        init() async throws {
            box = try Sandbox()
            try box.file("Code/app/index.ts")
            try Data(".env\nnode_modules\n.agents\n*.log\n".utf8).write(to: box.home.appending(path: "Code/app/.gitignore"))
            try await git("init", "-q", "-b", "main")
            try await commit("first")
        }

        func git(in folder: String? = nil, _ arguments: String...) async throws {
            let path = folder.map { box.home.appending(path: $0) } ?? app
            _ = try await Git.run([
                "-C", path.plainPath, "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
                "-c", "core.hooksPath=/dev/null",
            ] + arguments)
        }

        func commit(in folder: String? = nil, _ message: String) async throws {
            try await git(in: folder, "add", "-A")
            try await git(in: folder, "commit", "-q", "--allow-empty", "-m", message)
        }

        func add(_ path: String, branch: String) async throws {
            try await git("worktree", "add", "-q", "-b", branch, box.home.appending(path: path).plainPath)
        }

        func write(_ text: String, to path: String) throws {
            let url = box.home.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func scan() async -> [String: Worktree] {
            let found = await WorktreeScanner(home: box.home).scan([box.home.appending(path: "Code")])
            return Dictionary(uniqueKeysWithValues: found.map { ($0.name, $0) })
        }

        /// Goes through the same door as the app.
        func remove(_ worktree: Worktree, _ mode: Remover.Mode = .delete, trash: URL? = nil) async -> RemovalReport {
            await Remover(pathGuard: PathGuard(home: box.home), trashFile: { url in
                guard let trash else { throw CocoaError(.featureUnsupported) }
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
            }).remove([worktree.item], mode: mode)
        }

        func branches() async throws -> [String] {
            try await Git.run(["-C", app.plainPath, "branch", "--format=%(refname:short)"]).split(separator: "\n").map(String.init)
        }

        func registered() async throws -> Int { try await Worktrees.list(commonFolder: app.plainPath + "/.git").count - 1 }
    }

    @Test func removesACleanWorktreeAndKeepsItsBranch() async throws {
        let repo = try await Repo()
        try await repo.add("Code/app/.agents/fix", branch: "fix")
        try repo.write("work", to: "Code/app/.agents/fix/new.ts")
        try await repo.commit(in: "Code/app/.agents/fix", "work")
        try repo.box.file("Code/app/.agents/fix/node_modules/x", megabytes: 1)

        let fix = try #require(await repo.scan()["fix"])
        #expect(fix.blocker == nil)
        #expect(fix.branch == "fix")
        #expect(fix.lastUsed != nil)
        let report = await repo.remove(fix)
        #expect(report.failures.map(\.reason) == [])
        #expect(!repo.box.exists("Code/app/.agents/fix"))
        #expect(repo.box.exists("Code/app/index.ts"))
        #expect(try await repo.registered() == 0)
        #expect(try await repo.branches() == ["fix", "main"])
    }

    @Test func leavesUncommittedWorkAlone() async throws {
        let repo = try await Repo()
        try await repo.add("Code/changed", branch: "a")
        try await repo.add("Code/untracked", branch: "b")
        try repo.write("edited", to: "Code/changed/index.ts")
        try repo.write("new", to: "Code/untracked/new.ts")
        // This setting hides new files from `git status`, and from Git's own check before removing.
        try await repo.git("config", "status.showUntrackedFiles", "no")

        let found = await repo.scan()
        #expect(found["changed"]?.blocker == .uncommittedChanges(1))
        #expect(found["untracked"]?.blocker == .uncommittedChanges(1))
        for worktree in found.values {
            for mode in [Remover.Mode.delete, .trash] {
                let report = await repo.remove(worktree, mode, trash: repo.box.home.appending(path: ".Trash"))
                #expect(report.removedIDs.isEmpty)
                #expect(report.failures.map(\.reason) == ["Has 1 uncommitted change"])
            }
        }
        #expect(repo.box.exists("Code/changed/index.ts"))
        #expect(repo.box.exists("Code/untracked/new.ts"))
    }

    /// The scan said it was clean, then someone started working.
    @Test func checksAgainRightBeforeRemoving() async throws {
        let repo = try await Repo()
        try await repo.add("Code/fix", branch: "fix")
        let fix = try #require(await repo.scan()["fix"])
        #expect(fix.blocker == nil)
        try repo.write("late", to: "Code/fix/late.ts")
        #expect(await repo.remove(fix).removedIDs.isEmpty)
        #expect(repo.box.exists("Code/fix/late.ts"))
    }

    /// Git alone would delete the inner ones without a word, because they sit in ignored folders.
    @Test func keepsWorktreesThatContainOthers() async throws {
        let repo = try await Repo()
        try await repo.add("Code/outer", branch: "outer")
        try await repo.add("Code/outer/.agents/inner", branch: "inner")
        try repo.write("unsaved", to: "Code/outer/.agents/inner/unsaved.ts")
        try await repo.add("Code/host", branch: "host")
        try repo.write("x", to: "Code/host/.agents/clone/file")
        _ = try await Git.run(["init", "-q", repo.box.home.appending(path: "Code/host/.agents/clone").plainPath])

        let found = await repo.scan()
        #expect(found["outer"]?.blocker == .containsWorktree("inner"))
        #expect(found["host"]?.blocker == .containsRepository("clone"))
        for name in ["outer", "host"] { #expect(await repo.remove(try #require(found[name])).removedIDs.isEmpty) }
        #expect(repo.box.exists("Code/outer/.agents/inner/unsaved.ts"))
        #expect(repo.box.exists("Code/host/.agents/clone/file"))
    }

    @Test func keepsWorktreesWithWorkGitWouldForget() async throws {
        let repo = try await Repo()
        for name in ["detached", "safe", "locked", "merging", "hidden"] { try await repo.add("Code/\(name)", branch: name) }
        try await repo.git(in: "Code/detached", "checkout", "-q", "--detach")
        try await repo.commit(in: "Code/detached", "on no branch")
        try await repo.git(in: "Code/safe", "checkout", "-q", "--detach") // still on a branch's commit
        try await repo.git("worktree", "lock", repo.box.home.appending(path: "Code/locked").plainPath)
        try repo.write("", to: "Code/app/.git/worktrees/merging/MERGE_HEAD")
        try await repo.git(in: "Code/hidden", "update-index", "--assume-unchanged", "index.ts")
        try repo.write("edited", to: "Code/hidden/index.ts")

        let found = await repo.scan()
        #expect(found["detached"]?.blocker == .commitsWithoutBranch)
        #expect(found["safe"]?.blocker == nil)
        #expect(found["locked"]?.blocker == .locked)
        #expect(found["merging"]?.blocker == .unfinishedOperation)
        #expect(found["hidden"]?.blocker == .hiddenChanges)
    }

    @Test func keepsWorktreesInUse() async throws {
        let repo = try await Repo()
        try await repo.add("Code/busy", branch: "busy")
        let server = Process()
        server.executableURL = URL(filePath: "/bin/sleep")
        server.arguments = ["30"]
        server.currentDirectoryURL = repo.box.home.appending(path: "Code/busy")
        try server.run()
        defer { server.terminate() }
        let busy = try #require(await repo.scan()["busy"])
        #expect(busy.blocker == .inUse)
        #expect(await repo.remove(busy).removedIDs.isEmpty)
    }

    @Test func listsIgnoredFilesThatDifferFromTheMainCheckout() async throws {
        let repo = try await Repo()
        try repo.write("KEY=1", to: "Code/app/.env")
        for (name, value) in [("same", "KEY=1"), ("own", "KEY=2")] {
            try await repo.add("Code/\(name)", branch: name)
            try repo.write(value, to: "Code/\(name)/.env")
            try repo.write("noise", to: "Code/\(name)/debug.log")
            try repo.write("noise", to: "Code/\(name)/node_modules/x")
        }
        let found = await repo.scan()
        #expect(found["same"]?.ignoredFiles == [])
        #expect(found["own"]?.ignoredFiles == [".env"])
        #expect(found["own"]?.blocker == nil)
    }

    @Test func trashKeepsEverythingAndClearsTheRecord() async throws {
        let repo = try await Repo()
        try await repo.add("Code/fix", branch: "fix")
        try repo.write("KEY=2", to: "Code/fix/.env")
        let trash = repo.box.home.appending(path: ".Trash")
        let report = await repo.remove(try #require(await repo.scan()["fix"]), .trash, trash: trash)
        #expect(report.trashed.count == 1)
        #expect(repo.box.exists(".Trash/fix/.env"))
        #expect(try await repo.registered() == 0)
        // The branch is free again, so the worktree can be brought back.
        try await repo.git("worktree", "add", "-q", repo.box.home.appending(path: "Code/fix").plainPath, "fix")
        #expect(repo.box.exists("Code/fix/index.ts"))
    }

    /// A check that was stopped halfway must not count as "nothing found".
    @Test func developerCheckFindsRepositoriesAndTheirWorktrees() async throws {
        let repo = try await Repo()
        let code = [repo.box.home.appending(path: "Code")]
        #expect(await DeveloperCheck.look(in: code) == DeveloperCheck(hasProjects: true, hasWorktrees: false))
        try await repo.add("elsewhere/fix", branch: "fix")
        #expect(await DeveloperCheck.look(in: code) == DeveloperCheck(hasProjects: true, hasWorktrees: true))
        // The worktree alone gives it away too, as in the folders of coding agents.
        #expect(await DeveloperCheck.look(in: [repo.box.home.appending(path: "elsewhere")]).hasWorktrees)
        // Git still lists a worktree that was deleted without telling it.
        try FileManager.default.removeItem(at: repo.box.home.appending(path: "elsewhere/fix"))
        #expect(await DeveloperCheck.look(in: code) == DeveloperCheck(hasProjects: true, hasWorktrees: false))
    }

    @Test func stoppingNeverRemovesUncheckedWorktrees() async throws {
        let repo = try await Repo()
        try await repo.add("Code/fix", branch: "fix")
        let fix = try #require(await repo.scan()["fix"])
        let report = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) { try Task.checkCancellation() }
            await #expect(throws: (any Error).self) { try await Worktrees.remove(fix.url) }
            return await repo.remove(fix)
        }.value
        #expect(report.removedIDs.isEmpty)
        #expect(repo.box.exists("Code/fix/index.ts"))
    }

    @Test func neverTouchesTheMainCheckout() async throws {
        let repo = try await Repo()
        try await repo.add("Code/fix", branch: "fix")
        #expect(await repo.scan()["app"] == nil)
        let main = Worktree(url: repo.app, repository: repo.app)
        #expect(await repo.remove(main).failures.map(\.reason) == ["It is not a linked Git worktree."])
        #expect(repo.box.exists("Code/app/.git"))
    }

    @Test func measuresInTheGivenOrder() async throws {
        let repo = try await Repo()
        try await repo.add("Code/fix", branch: "fix")
        try repo.box.file("Code/fix/node_modules/x", megabytes: 2)
        let sizes = Mutex<[String: Int64]>([:])
        let fix = try #require(await repo.scan()["fix"])
        await WorktreeScanner(home: repo.box.home).measure([fix]) { id, size in sizes.withLock { $0[id] = size.reclaimable } }
        #expect(sizes.withLock { $0[fix.id] ?? 0 } >= 2 * MB)
    }
}
