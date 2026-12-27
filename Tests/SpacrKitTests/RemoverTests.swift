import Foundation
import Synchronization
import Testing
@testable import SpacrKit

@Suite struct RemoverTests {
    private final class Log: Sendable {
        let trashed = Mutex<[String]>([])
        let simulators = Mutex<[String]>([])
        let tools = Mutex<[String]>([])
    }

    /// Records instead of touching the real Trash or real simulators.
    private func remover(_ box: Sandbox, _ log: Log) -> Remover {
        Remover(
            pathGuard: PathGuard(home: box.home),
            trashFile: { url in
                log.trashed.withLock { $0.append(url.lastPathComponent) }
                try FileManager.default.removeItem(at: url)
            },
            deleteSimulator: { udid in log.simulators.withLock { $0.append(udid) } },
            deleteRuntime: { id in log.tools.withLock { $0.append(id) } },
            pruneStore: { url in log.tools.withLock { $0.append(url.lastPathComponent) } })
    }

    @Test func deletesCachesButTrashesPersonalFiles() async throws {
        let box = try Sandbox(), log = Log()
        let cache = ReclaimableItem(target: .path(try box.file("Library/Caches/a.b.c")), name: "cache", advice: .safe)
        let movie = ReclaimableItem(target: .path(try box.file("Movies/m.mov")), name: "movie", advice: .review, isPersonal: true)
        let report = await remover(box, log).remove([cache, movie], mode: .delete)
        #expect(report.deleted == [cache])
        #expect(report.trashed == [movie])
        #expect(log.trashed.withLock { $0 } == ["m.mov"])
        #expect(!box.exists("Library/Caches/a.b.c"))
    }

    @Test func trashModeNeverDeletesForGood() async throws {
        let box = try Sandbox(), log = Log()
        try box.file(".Trash/keep")
        let items = [
            ReclaimableItem(target: .path(try box.file("Library/Caches/a.b.c")), name: "cache", advice: .safe),
            ReclaimableItem(target: .simulator(udid: "X"), name: "sim", advice: .safe),
            ReclaimableItem(target: .simulatorRuntime(id: "R"), name: "runtime", advice: .safe),
            ReclaimableItem(target: .pnpmStore(box.home), name: "store", advice: .safe),
            ReclaimableItem(target: .trash(box.home.appending(path: ".Trash")), name: "Trash", advice: .review),
        ]
        let report = await remover(box, log).remove(items, mode: .trash)
        #expect(report.deleted.isEmpty)
        #expect(report.trashed == [items[0]])
        #expect(report.failures.count == 4)
        #expect(log.simulators.withLock { $0 }.isEmpty)
        #expect(log.tools.withLock { $0 }.isEmpty)
        #expect(box.exists(".Trash/keep"))
    }

    @Test func leavesRuntimesAndStoresToTheirTools() async throws {
        let box = try Sandbox(), log = Log()
        try box.file("Library/pnpm/store/v11/files/x")
        let items = [
            ReclaimableItem(target: .simulatorRuntime(id: "R"), name: "runtime", advice: .review),
            ReclaimableItem(target: .pnpmStore(box.home.appending(path: "Library/pnpm/store/v11")), name: "store", advice: .review),
        ]
        let report = await remover(box, log).remove(items, mode: .delete)
        #expect(report.deleted == items)
        #expect(log.tools.withLock { $0 } == ["R", "v11"])
        #expect(box.exists("Library/pnpm/store/v11/files/x"))
    }

    @Test func keepsGoingAfterAFailure() async throws {
        let box = try Sandbox(), log = Log()
        let key = ReclaimableItem(target: .path(try box.file(".ssh/id")), name: "key", advice: .safe)
        let cache = ReclaimableItem(target: .path(try box.file("Library/Caches/a.b.c")), name: "cache", advice: .safe)
        let report = await remover(box, log).remove([key, cache], mode: .delete)
        #expect(report.failures.map(\.id) == [key.id])
        #expect(report.removedIDs == [cache.id])
        #expect(box.exists(".ssh/id"))
    }

    @Test func tellsPermissionProblemsApart() async throws {
        let box = try Sandbox(), log = Log()
        let locked = try box.file("Library/Caches/locked/x").deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let items = [
            ReclaimableItem(target: .path(locked.appending(path: "x")), name: "locked", advice: .safe),
            ReclaimableItem(target: .path(try box.file(".ssh/id")), name: "key", advice: .safe),
        ]
        let report = await remover(box, log).remove(items, mode: .delete)
        #expect(report.failures.map(\.isPermission) == [true, false])
    }

    @Test func emptiesTheTrashButKeepsTheFolder() async throws {
        let box = try Sandbox(), log = Log()
        try box.file(".Trash/a/b")
        try box.file(".Trash/.hidden")
        let item = ReclaimableItem(target: .trash(box.home.appending(path: ".Trash")), name: "Trash", advice: .review)
        let report = await remover(box, log).remove([item], mode: .delete)
        #expect(report.failures.isEmpty)
        #expect(box.exists(".Trash"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.home.appending(path: ".Trash").path).isEmpty)
    }

    @Test func removesALinkAndLeavesItsTargetAlone() async throws {
        let box = try Sandbox(), log = Log()
        try box.file("Documents/precious/file")
        try box.file("Library/Caches/x")
        let link = box.home.appending(path: "Library/Caches/link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.home.appending(path: "Documents/precious"))
        // The trailing slash is what Foundation adds when it thinks this is a folder.
        let item = ReclaimableItem(target: .path(URL(filePath: link.path + "/")), name: "link", advice: .safe)
        let report = await remover(box, log).remove([item], mode: .delete)
        #expect(report.failures.isEmpty)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil)
        #expect(box.exists("Documents/precious/file"))
    }
}
