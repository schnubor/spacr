import Foundation
import Testing
@testable import SpacrKit

@Suite struct PathGuardTests {
    private func refusal(_ guardian: PathGuard, _ url: URL) -> PathGuard.Refusal? {
        do throws(PathGuard.Refusal) { try guardian.check(url); return nil } catch { return error }
    }

    @Test(arguments: [
        "Library/Caches/com.example.app/data", "Library/Developer/Xcode/DerivedData/App/x", ".npm/_cacache/x",
        "Code/site/node_modules/x", "Downloads/setup.dmg", "Library/Preferences/com.example.app.plist",
    ])
    func allowsOrdinaryItems(path: String) throws {
        let box = try Sandbox()
        try box.file(path)
        #expect(refusal(PathGuard(home: box.home), box.home.appending(path: path)) == nil)
    }

    @Test(arguments: [
        ".ssh/id_ed25519", ".config/gh/hosts.yml", "Library/Keychains/login.keychain-db", "Library/Mail/V10/x",
        "Library/Mobile Documents/notes.txt", "library/keychains/x", "Library/pnpm/store/v11/files/x",
        "Pictures/Photos Library.photoslibrary/originals/a.heic",
    ])
    func refusesProtectedItems(path: String) throws {
        let box = try Sandbox()
        try box.file(path)
        #expect(refusal(PathGuard(home: box.home), box.home.appending(path: path)) == .protected)
    }

    @Test(arguments: ["Documents", "Library", "Library/Caches", "Library/Application Support", ".ssh", "Library/pnpm/store"])
    func refusesWholeFolders(path: String) throws {
        let box = try Sandbox()
        try box.file(path + "/x/y")
        #expect(refusal(PathGuard(home: box.home), box.home.appending(path: path)) == .protected)
    }

    @Test func refusesEverythingOutsideHome() throws {
        let box = try Sandbox()
        let guardian = PathGuard(home: box.home)
        #expect(refusal(guardian, box.home) == .outsideAllowedFolders)
        #expect(refusal(guardian, URL(filePath: "/usr/bin/true")) == .outsideAllowedFolders)
        #expect(refusal(guardian, URL(filePath: "/")) != nil)
        try box.file("a/b")
        #expect(refusal(guardian, box.home.appending(path: "a/../../\(UUID().uuidString)")) != nil)
        #expect(refusal(guardian, box.home.appending(path: "a/missing")) == .missing)
    }

    /// A cache folder that is really a link to somewhere else must not lead us there.
    @Test func seesThroughLinkedParents() throws {
        let box = try Sandbox()
        let other = try Sandbox()
        try other.file("precious/file")
        try box.file("Library/Keychains/login")
        let caches = box.home.appending(path: "Library/Caches")
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        let files = FileManager.default
        try files.createSymbolicLink(at: caches.appending(path: "out"), withDestinationURL: other.home)
        try files.createSymbolicLink(at: caches.appending(path: "keys"), withDestinationURL: box.home.appending(path: "Library/Keychains"))

        let guardian = PathGuard(home: box.home)
        #expect(refusal(guardian, caches.appending(path: "out/precious")) == .outsideAllowedFolders)
        #expect(refusal(guardian, caches.appending(path: "keys/login")) == .protected)
        // Removing the link itself is fine.
        #expect(refusal(guardian, caches.appending(path: "out")) == nil)
    }

    @Test func onlyAllowsAppsInApplicationFolders() throws {
        let box = try Sandbox()
        let apps = try Sandbox()
        try apps.file("Some.app/Contents/Info.plist")
        try apps.file("Utilities/x")
        let guardian = PathGuard(home: box.home, applicationFolders: [apps.home])
        #expect(refusal(guardian, apps.home.appending(path: "Some.app")) == nil)
        #expect(refusal(guardian, apps.home.appending(path: "Utilities")) == .protected)
        #expect(refusal(guardian, apps.home.appending(path: "Some.app/Contents")) == .outsideAllowedFolders)
    }
}
