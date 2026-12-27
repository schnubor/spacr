import Foundation
import Testing
@testable import SpacrKit

@Suite struct GrowthTests {
    private let MBs: Int64 = 1_000_000

    /// Sizes in MB. The home folder is the sum of its top-level folders.
    private func snapshot(_ sizes: [String: Int64], used: Int64 = 0, unreadable: [String] = [], at time: TimeInterval = 0) -> FolderSnapshot {
        var sizes = sizes.mapValues { $0 * MBs }
        sizes[""] = sizes.filter { !$0.key.contains("/") || $0.key == "/private/tmp" }.values.reduce(0, +)
        return FolderSnapshot(date: Date(timeIntervalSince1970: time), diskUsed: used * MBs, fileCount: 0, sizes: sizes, unreadable: unreadable)
    }

    private func changes(_ list: [Growth.Change]) -> [String: Int64] {
        Dictionary(uniqueKeysWithValues: list.map { ($0.path, $0.bytes / MBs) })
    }

    @Test func namesTheFolderThatExplainsTheChange() {
        let old = snapshot(["Library": 5000, "Library/Claude": 1000, "Library/Claude/vm": 800, "Library/Other": 4000])
        let new = snapshot(["Library": 9050, "Library/Claude": 5000, "Library/Claude/vm": 4800, "Library/Other": 4050])
        let growth = Growth(from: old, to: new)
        #expect(changes(growth.grown) == ["Library/Claude/vm": 4000])
        #expect(growth.grown[0].size == 4800 * MBs)
        #expect(!growth.grown[0].isRemainder)
        #expect(growth.shrunk.isEmpty)
    }

    @Test func manySmallChangesAddUpInTheFolderAroundThem() {
        let old = snapshot(["store": 1000, "store/a": 200, "store/b": 200, "store/c": 200, "store/big": 400])
        let new = snapshot(["store": 1740, "store/a": 280, "store/b": 280, "store/c": 280, "store/big": 900])
        let growth = Growth(from: old, to: new)
        #expect(changes(growth.grown) == ["store/big": 500, "store": 240])
        #expect(growth.grown.map(\.isRemainder) == [false, true])
    }

    @Test func growthAndShrinkingDoNotHideEachOther() {
        let old = snapshot(["Code": 3000, "Code/a": 2000, "Code/b": 1000])
        let new = snapshot(["Code": 3000, "Code/a": 500, "Code/b": 2500])
        let growth = Growth(from: old, to: new)
        #expect(changes(growth.grown) == ["Code/b": 1500])
        #expect(changes(growth.shrunk) == ["Code/a": -1500])
    }

    @Test func newAndDeletedFoldersAreOneChange() {
        let old = snapshot(["Code": 1000, "Code/old": 1000, "Code/old/.git": 500, "Code/old/node_modules": 500])
        let new = snapshot(["Code": 2000, "Code/new": 2000, "Code/new/.git": 700, "Code/new/node_modules": 1300])
        let growth = Growth(from: old, to: new)
        #expect(changes(growth.grown) == ["Code/new": 2000])
        #expect(changes(growth.shrunk) == ["Code/old": -1000])
    }

    @Test func newlyReadableFoldersAreNotGrowth() {
        let old = snapshot(["Library": 1000, "Library/Logs": 1000], unreadable: ["Library/Mail", "Library/Never"])
        let new = snapshot(
            ["Library": 9300, "Library/Logs": 1300, "Library/Mail": 8000, "Library/Mail/V10": 8000], used: 300,
            unreadable: ["Library/Never"])
        let growth = Growth(from: old, to: new)
        #expect(changes(growth.grown) == ["Library/Logs": 300])
        #expect(growth.outside == 0)
        #expect(changes(Growth(from: new, to: old).shrunk) == ["Library/Logs": -300])
    }

    @Test func namesFoldersOutsideTheHomeFolder() {
        let old = snapshot(["Code": 1000, "/private/tmp": 200], used: 5000)
        let new = snapshot(["Code": 1000, "/private/tmp": 9200, "/private/tmp/demo": 9000], used: 14000)
        let growth = Growth(from: old, to: new)
        #expect(changes(growth.grown) == ["/private/tmp/demo": 9000])
        #expect(growth.outside == 0)
    }

    @Test func tellsWhatChangedElsewhere() {
        let growth = Growth(from: snapshot(["a": 1000], used: 5000), to: snapshot(["a": 1500], used: 7500))
        #expect(growth.disk == 2500 * MBs)
        #expect(growth.outside == 2000 * MBs)
    }

    @Test func comparesWithAScanFromAnotherDayIfThereIsOne() {
        let dates = [500_000, 499_000, 400_000, 100_000].map { Date(timeIntervalSince1970: $0) }
        #expect(Growth.defaultBaseline(for: dates[0], in: dates) == dates[2])
        #expect(Growth.defaultBaseline(for: dates[0], in: Array(dates[...1])) == dates[1])
        #expect(Growth.defaultBaseline(for: dates[0], in: [dates[0]]) == nil)
    }
}

@Suite struct FolderScannerTests {
    private func scan(_ box: Sandbox, access: Bool = true) async throws -> FolderSnapshot {
        try #require(await FolderScanner(home: box.home, hasFullDiskAccess: access).scan())
    }

    @Test func addsUpFoldersAndLeavesOutSmallOnes() async throws {
        let box = try Sandbox()
        try box.file("Code/app/big", megabytes: 6)
        try box.file("Code/app/node_modules/dep/x", megabytes: 6)
        try box.file("Code/tiny/x", megabytes: 1)
        try box.file("a/b/c/d/e/f/g/h/i/x", megabytes: 6)
        let snapshot = try await scan(box)
        #expect(snapshot.sizes == [
            "": 19 * MB, "Code": 13 * MB, "Code/app": 12 * MB, "Code/app/node_modules": 6 * MB,
            "a": 6 * MB, "a/b": 6 * MB, "a/b/c": 6 * MB, "a/b/c/d": 6 * MB, "a/b/c/d/e": 6 * MB, "a/b/c/d/e/f": 6 * MB,
            "a/b/c/d/e/f/g": 6 * MB,
        ])
        #expect(snapshot.fileCount == 4)
    }

    @Test func looksAtFoldersOutsideTheHomeFolder() async throws {
        let box = try Sandbox(), outside = try Sandbox()
        try box.file("a/x", megabytes: 6)
        try outside.file("demo/x", megabytes: 7)
        let snapshot = try #require(await FolderScanner(
            home: box.home, outsideFolders: [outside.home.path, "/no/such/folder"], hasFullDiskAccess: true).scan())
        #expect(snapshot.sizes == [
            "": 13 * MB, "a": 6 * MB, outside.home.path: 7 * MB, outside.home.path + "/demo": 7 * MB])
        #expect(snapshot.unreadable.isEmpty)
    }

    @Test func clonesAndHardLinksAreNotGrowth() async throws {
        let box = try Sandbox()
        let cloned = try box.file("store/cloned", megabytes: 12)
        let linked = try box.file("store/linked", megabytes: 12)
        let before = try await scan(box)
        try box.file("app/own")
        #expect(clonefile(cloned.path, box.home.appending(path: "app/cloned").path, 0) == 0)
        try FileManager.default.linkItem(at: linked, to: box.home.appending(path: "app/linked"))
        let after = try await scan(box)
        #expect(before.sizes[""] == 24 * MB)
        #expect(after.sizes == ["": 24 * MB, "store": 12 * MB, "app": 12 * MB])
    }

    @Test func leavesPrivateFoldersAloneWithoutFullDiskAccess() async throws {
        let box = try Sandbox()
        try box.file("Library/Containers/app/x", megabytes: 6)
        try box.file("Pictures/Photos Library.photoslibrary/x", megabytes: 6)
        try box.file("Pictures/mine", megabytes: 6)
        let limited = try await scan(box, access: false)
        #expect(limited.sizes[""] == 6 * MB)
        #expect(limited.unreadable == ["Library/Containers", "Pictures/Photos Library.photoslibrary"])
        // Granting access later must not look like growth.
        let full = try await scan(box)
        #expect(full.sizes[""] == 18 * MB)
        #expect(Growth(from: limited, to: full, minimum: MB).grown.isEmpty)
    }

    @Test func aStoppedScanGivesNothing() async throws {
        let box = try Sandbox()
        try box.file("a/x", megabytes: 6)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await FolderScanner(home: box.home, hasFullDiskAccess: true).scan()
        }
        #expect(await task.value == nil)
    }
}

@Suite struct SnapshotStoreTests {
    @Test func savesAndListsNewestFirst() throws {
        let box = try Sandbox()
        let store = SnapshotStore(folder: box.home.appending(path: "Snapshots"))
        #expect(store.dates().isEmpty)
        let snapshots = [1_700_000_000, 1_700_200_000].map {
            FolderSnapshot(date: Date(timeIntervalSince1970: $0), diskUsed: 1, fileCount: 2, sizes: ["": 3, "ä/b": 4], unreadable: ["c"])
        }
        for snapshot in snapshots { try store.save(snapshot) }
        try box.file("Snapshots/.DS_Store")
        #expect(store.dates() == snapshots.reversed().map(\.date))
        #expect(try store.load(snapshots[0].date) == snapshots[0])
    }

    @Test func keepsOneSnapshotPerPastDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let day = 86_400.0
        let dates = [10 * day + 1, 10 * day + 2, 11 * day + 1, 12 * day + 1, 12 * day + 2].map { Date(timeIntervalSince1970: $0) }
        #expect(SnapshotStore.expired(dates, calendar: calendar) == [dates[0]])
        let many = (0..<100).map { Date(timeIntervalSince1970: Double($0) * day) }
        #expect(SnapshotStore.expired(many, calendar: calendar) == Array(many[..<10]))
    }
}
