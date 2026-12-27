import Foundation
import Testing
@testable import SpacrKit

@Suite struct CleanupScannerTests {
    @Test func sortsCachesByHowSafeTheyAre() async throws {
        let box = try Sandbox()
        try box.file("Library/Caches/com.example.closed/x", megabytes: 2)
        try box.file("Library/Caches/com.example.open/x", megabytes: 2)
        try box.file("Library/Caches/com.apple.Something/x", megabytes: 2)
        try box.file("Library/Caches/MysteryFolder/x", megabytes: 2)
        try box.file("Library/Caches/com.example.tiny/x")
        try box.file("Library/Caches/pip/x", megabytes: 2)
        try box.file("Library/Caches/thing-updater/x", megabytes: 2)
        try box.file("Library/Caches/Named/x", megabytes: 2)
        try box.file("Library/Caches/JetBrains/x", megabytes: 2)
        let app = try box.file("Apps/Named.app/Contents/Info.plist")
        try (["CFBundleIdentifier": "com.example.named"] as NSDictionary).write(to: app)
        let scanner = CleanupScanner(
            home: box.home, applicationFolders: [box.home.appending(path: "Apps")],
            runningApps: ["com.example.open", "com.jetbrains.WebStorm"],
            appName: { $0 == "com.example.open" ? "Open" : nil })
        let groups = await scanner.scan()

        let caches = try #require(groups.first { $0.kind == .appCaches }).items
        #expect(Set(caches.filter { $0.advice == .safe }.map(\.name)) == ["com.example.closed", "thing updates", "Named"])
        #expect(Set(caches.filter { $0.advice == .review }.map(\.name)) == ["Open", "MysteryFolder", "JetBrains"])
        // Claimed by the developer group, so it is not listed twice.
        #expect(groups.first { $0.kind == .developer }?.items.map(\.name) == ["pip cache"])
    }

    @Test func offersThePnpmStoreWithWhatIsNotShared() async throws {
        let box = try Sandbox()
        try box.pnpm("Library/pnpm/pnpm", format: "v11")
        try box.file("Library/pnpm/store/v11/files/00/unused", megabytes: 3)
        try box.file("Library/pnpm/store/v11/links/dep/x", megabytes: 5)
        let used = try box.file("Library/pnpm/store/v11/files/00/used", megabytes: 2)
        let copy = try box.file("Code/app/node_modules/dep/x")
        try FileManager.default.removeItem(at: copy)
        #expect(clonefile(used.path, copy.path, 0) == 0)

        let items = await CleanupScanner(home: box.home).scan().flatMap(\.items)
        #expect(items.map(\.target) == [.pnpmStore(box.home.appending(path: "Library/pnpm/store/v11"))])
        #expect(items.first?.size.reclaimable == 3 * MB)
        #expect(items.first?.advice == .review)
    }

    @Test func downloadsAreInstallersOrOldAndNeverPreselected() async throws {
        let box = try Sandbox()
        try box.file("Downloads/app.dmg", megabytes: 2)
        try box.file("Downloads/report.pdf", megabytes: 2)
        let today = await CleanupScanner(home: box.home).scan().flatMap(\.items)
        #expect(today.map(\.name) == ["app.dmg"])
        let later = await CleanupScanner(home: box.home, now: .now + 100 * 86_400).scan().flatMap(\.items)
        #expect(Set(later.map(\.name)) == ["app.dmg", "report.pdf"])
        #expect(later.filter { !$0.isPersonal || $0.advice == .safe }.isEmpty)
    }

    /// Whatever the scanner suggests, the guard has to accept, or the user sees pointless errors.
    @Test func everySuggestionPassesTheGuard() async throws {
        let box = try Sandbox()
        for path in ["Library/Caches/com.example.a/x", "Library/Caches/Odd/x", "Library/Logs/App/x", ".npm/_cacache/x",
                     ".cache/uv/x", ".cache/other/x", "Library/Developer/Xcode/DerivedData/App/x", "Downloads/a.dmg",
                     "Library/Application Support/MobileSync/Backup/123/x"] {
            try box.file(path, megabytes: 2)
        }
        let items = await CleanupScanner(home: box.home).scan().flatMap(\.items)
        #expect(items.count == 9)
        for item in items { try PathGuard(home: box.home).check(#require(item.url)) }
    }

    @Test func recognisesBundleIDs() {
        #expect(CleanupScanner.looksLikeBundleID("com.spotify.client"))
        #expect(CleanupScanner.looksLikeBundleID("co.perspective.studio.ShipIt"))
        #expect(!CleanupScanner.looksLikeBundleID("CloudKit"))
        #expect(!CleanupScanner.looksLikeBundleID("PFSceneTaxonomyData.index"))
        #expect(!CleanupScanner.looksLikeBundleID("Spark Desktop"))
    }

    @Test func readsSimulatorsAndSkipsBootedOnes() {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[
          {"udid":"A","name":"iPhone 18","state":"Shutdown","isAvailable":true,"dataPathSize":5000000,"lastUsedAt":"2026-11-04T07:36:06Z"},
          {"udid":"B","name":"Old","state":"Shutdown","isAvailable":false,"dataPathSize":7},
          {"udid":"C","name":"Running","state":"Booted","isAvailable":true}]}}
        """
        let items = Simulators.parse(Data(json.utf8))
        #expect(items.map(\.name) == ["iPhone 18", "Old"])
        #expect(items.map(\.advice) == [.review, .review])
        #expect(items[0].detail == "iOS 27.0")
        #expect(items[0].date != nil)
    }

    @Test func offersRuntimesWithoutARunningSimulator() {
        func runtime(_ id: String, _ version: String, deletable: Bool = true, state: String = "Ready") -> String {
            """
            "\(id)":{"identifier":"\(id)","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.\(version)",
            "build":"24A1","sizeBytes":8000000000,"state":"\(state)","deletable":\(deletable)}
            """
        }
        let runtimes = "{" + [
            runtime("idle", "iOS-26-5"), runtime("busy", "iOS-27-0"), runtime("unused", "xrOS-27-3"),
            runtime("fixed", "tvOS-27-0", deletable: false), runtime("going", "watchOS-27-0", state: "Deleting"),
        ].joined(separator: ",") + "}"
        let devices = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":[
          {"udid":"A","name":"a","state":"Shutdown","isAvailable":true,"lastUsedAt":"2026-10-26T14:22:02Z"},
          {"udid":"B","name":"b","state":"Shutdown","isAvailable":true,"lastUsedAt":"2026-12-03T10:25:42Z"}],
        "com.apple.CoreSimulator.SimRuntime.iOS-27-0":[
          {"udid":"C","name":"c","state":"Shutdown","isAvailable":true},
          {"udid":"D","name":"d","state":"Booted","isAvailable":true}]}}
        """
        let items = Simulators.parseRuntimes(Data(runtimes.utf8), devices: Data(devices.utf8)).sorted { $0.name > $1.name }
        #expect(items.map(\.target) == [.simulatorRuntime(id: "unused"), .simulatorRuntime(id: "idle")])
        #expect(items.map(\.name) == ["visionOS 27.3 system version", "iOS 26.5 system version"])
        #expect(items.map(\.advice) == [.review, .review])
        #expect(items[1].date == (try? Date("2026-12-03T10:25:42Z", strategy: .iso8601)))
        #expect(items[1].size.reclaimable == 8_000_000_000)
        // Without the list of simulators nobody knows what is running.
        #expect(Simulators.parseRuntimes(Data(runtimes.utf8), devices: Data()).isEmpty)
    }
}

@Suite struct ProjectScannerTests {
    @Test func groupsArtifactsByRepository() async throws {
        let box = try Sandbox()
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try box.file("Code/mono/.git/HEAD")
        try box.file("Code/mono/package.json", modified: old)
        try box.file("Code/mono/node_modules/a/x", megabytes: 2)
        try box.file("Code/mono/apps/web/package.json", modified: old)
        try box.file("Code/mono/apps/web/node_modules/b/x", megabytes: 2)
        try box.file("Code/mono/apps/web/.next/x", megabytes: 2)
        let projects = await ProjectScanner().scan([box.home.appending(path: "Code")])
        #expect(projects.map(\.name) == ["mono"])
        #expect(projects[0].artifactKinds == [".next", "node_modules"])
        #expect(projects[0].reclaimable == 6 * MB)
        // Fresh build output must not make an old project look active.
        #expect(projects[0].lastWorkedOn == old)
    }

    @Test func nestedRepositoriesAreTheirOwnProjects() async throws {
        let box = try Sandbox()
        let old = Date(timeIntervalSince1970: 1_600_000_000), recent = Date(timeIntervalSince1970: 1_700_000_000)
        for (path, date) in [("Code/app", old), ("Code/app/.claude/worktrees/fix", recent)] {
            try box.file(path + "/.git")
            try box.file(path + "/deep/er/source.ts", modified: date)
            try box.file(path + "/package.json", modified: old)
            try box.file(path + "/node_modules/a/x", megabytes: 2)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: box.home.appending(path: path + "/.git").path)
        }
        let projects = await ProjectScanner().scan([box.home.appending(path: "Code")])
        let dates = Dictionary(uniqueKeysWithValues: projects.map { ($0.name, $0.lastWorkedOn) })
        #expect(dates == ["app": old, "fix": recent])
    }

    @Test func ignoresFoldersWithoutEvidence() async throws {
        let box = try Sandbox()
        try box.file("Code/thesis/target/chapter", megabytes: 2)
        try box.file("Code/thesis/build/final", megabytes: 2)
        try box.file("Code/thesis/node_modules/x", megabytes: 2)
        #expect(await ProjectScanner().scan([box.home.appending(path: "Code")]).isEmpty)
    }

    @Test func developerCheckIgnoresFoldersWithoutCode() async throws {
        let box = try Sandbox()
        let projects = box.home.appending(path: "Projects")
        #expect(await DeveloperCheck.look(in: [projects]) == DeveloperCheck())
        try box.file("Projects/Logo/build/final.psd")
        try box.file("Projects/a/b/c/d/e/package.json") // too deep for a quick look
        #expect(await DeveloperCheck.look(in: [projects]) == DeveloperCheck())
        try box.file("Projects/client/site/package.json")
        #expect(await DeveloperCheck.look(in: [projects]) == DeveloperCheck(hasProjects: true))
    }

    @Test func overlappingRootsAreScannedOnce() {
        let roots = ["/a/Code", "/a/Code/x", "/a/Codex", "/a/Code/"].map { URL(filePath: $0) }
        #expect(ProjectScanner.withoutNested(roots) == ["/a/Code", "/a/Codex"])
    }
}

@Suite struct LargeFileScannerTests {
    @Test func findsOnlyPersonalBigFiles() async throws {
        let box = try Sandbox()
        try box.file("Movies/big.mov", megabytes: 3)
        try box.file("Movies/small.mov", megabytes: 1)
        try box.file("Library/big", megabytes: 3)
        try box.file(".hidden/big", megabytes: 3)
        try box.file("Pictures/Photos Library.photoslibrary/big", megabytes: 3)
        try box.file("Code/x/node_modules/big", megabytes: 3)
        let files = await LargeFileScanner(home: box.home, threshold: 2 * MB).scan()
        #expect(files.map(\.name) == ["big.mov"])
        #expect(files.first?.detail == "~/Movies")
    }
}

@Suite struct AppScannerTests {
    private func install(_ name: String, id: String, in box: Sandbox) throws {
        let url = try box.file("Apps/\(name).app/Contents/Info.plist")
        try (["CFBundleIdentifier": id, "CFBundleShortVersionString": "1.2"] as NSDictionary).write(to: url)
    }

    @Test func listsThirdPartyAppsWithTheirLeftovers() async throws {
        let box = try Sandbox()
        try install("Notes", id: "com.apple.Notes", in: box)
        try install("Sketchy", id: "com.example.sketchy", in: box)
        try box.file("Library/Application Support/com.example.sketchy/x", megabytes: 2)
        try box.file("Library/Preferences/com.example.sketchy.plist")
        try box.file("Library/Preferences/com.example.sketchy2.plist")
        try box.file("Library/Application Support/Sketchy/x", megabytes: 1)
        let scanner = AppScanner(home: box.home, applicationFolders: [box.home.appending(path: "Apps")])
        let apps = await scanner.scan()
        #expect(apps.map(\.name) == ["Sketchy"])

        let leftovers = await scanner.leftovers(of: apps[0])
        #expect(leftovers.map(\.name) == ["com.example.sketchy", "Sketchy", "com.example.sketchy.plist"])
        #expect(leftovers.map(\.advice) == [.safe, .review, .safe])
        #expect(leftovers.filter { !$0.isPersonal }.isEmpty)
    }
}
