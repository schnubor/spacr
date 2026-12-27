import Foundation
import Testing
@testable import SpacrKit

extension Sandbox {
    /// A stand-in for pnpm that knows one store format and writes down what it was asked to prune.
    func pnpm(_ path: String, format: String) throws {
        let url = try file(path)
        try """
        #!/bin/sh
        [ "$3" = --store-dir ] || exit 1
        case "$2" in
          path) echo "$4/\(format)" ;;
          prune) echo "\(path) $PWD $4" >> "$HOME/pruned" ;;
        esac
        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    var pruned: String? { try? String(contentsOf: home.appending(path: "pruned"), encoding: .utf8) }
}

@Suite struct PnpmTests {
    private func store(_ format: String, in box: Sandbox) throws -> URL {
        try box.file("Library/pnpm/store/\(format)/files/00/x")
        return box.home.appending(path: "Library/pnpm/store/\(format)")
    }

    @Test func onlyOffersStoresWithAMatchingPnpm() async throws {
        let box = try Sandbox()
        _ = try store("v10", in: box)
        let v11 = try store("v11", in: box)
        #expect(await Pnpm.items(home: box.home, systemFolders: []).isEmpty)
        try box.pnpm(".nvm/versions/node/v24.0.0/bin/pnpm", format: "v11")
        #expect(await Pnpm.items(home: box.home, systemFolders: []).map(\.target) == [.pnpmStore(v11)])
    }

    @Test func prunesWithTheNewestMatchingVersion() async throws {
        let box = try Sandbox()
        let v10 = try store("v10", in: box)
        for (version, format) in [("9.9.0", "v3"), ("10.2.0", "v10"), ("10.10.0", "v10"), ("11.0.0", "v11")] {
            try box.pnpm("Library/pnpm/.tools/pnpm/\(version)/bin/pnpm", format: format)
        }
        try await Pnpm.prune(v10, home: box.home, systemFolders: [])
        let root = box.home.appending(path: "Library/pnpm/store").path
        #expect(box.pruned == "Library/pnpm/.tools/pnpm/10.10.0/bin/pnpm / \(root)\n")
    }

    @Test func refusesUnknownFoldersAndStoresWithoutPnpm() async throws {
        let box = try Sandbox()
        try box.pnpm("Library/pnpm/pnpm", format: "v11")
        let v10 = try store("v10", in: box)
        let elsewhere = try box.file("Code/store/v11/files/x").deletingLastPathComponent().deletingLastPathComponent()
        await #expect(throws: Pnpm.Failure.self) { try await Pnpm.prune(v10, home: box.home, systemFolders: []) }
        await #expect(throws: PathGuard.Refusal.missing) { try await Pnpm.prune(elsewhere, home: box.home, systemFolders: []) }
        #expect(box.pruned == nil)
    }

    @Test func runsCorepackVersionsWithTheNewestNode() throws {
        let box = try Sandbox()
        for path in [".nvm/versions/node/v9.0.0/bin/node", ".nvm/versions/node/v24.1.0/bin/node"] {
            let node = try box.file(path)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node.path)
        }
        try box.file(".cache/node/corepack/v1/pnpm/10.1.0/bin/pnpm.cjs")
        try box.file(".cache/node/corepack/v1/pnpm/11.1.0/bin/pnpm.mjs")
        let tools = Pnpm.tools(home: box.home, systemFolders: [])
        #expect(tools.map { $0.arguments.first.map { URL(filePath: $0).lastPathComponent } } == ["pnpm.mjs", "pnpm.cjs"])
        #expect(tools.allSatisfy { $0.executable.path.contains("v24.1.0") })
    }
}
