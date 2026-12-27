import Foundation
import Testing
@testable import SpacrKit

/// A throwaway folder that stands in for a home directory.
final class Sandbox: Sendable {
    let home: URL
    init() throws {
        home = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath().appending(path: "spacr-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: home) }

    @discardableResult
    func file(_ path: String, megabytes: Double = 0, modified: Date? = nil) throws -> URL {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Random bytes: compressible data could occupy less than its length.
        var data = Data(count: Int(megabytes * 1_048_576))
        if !data.isEmpty { data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) } }
        try data.write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        return url
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home.appending(path: path).path) }
}

let MB: Int64 = 1_048_576

@Suite struct DiskMeasureTests {
    @Test func addsUpNestedFolders() async throws {
        let box = try Sandbox()
        try box.file("a/one", megabytes: 1)
        try box.file("a/b/two", megabytes: 2)
        try box.file("a/b/c/three", megabytes: 3)
        let result = await DiskMeasure.measure([box.home.path])[0]
        #expect(result.allocated == 6 * MB)
        #expect(result.reclaimable == 6 * MB)
    }

    @Test func hardLinksOnlyCountWhenEveryLinkGoes() async throws {
        let box = try Sandbox()
        let original = try box.file("store/file", megabytes: 2)
        try box.file("project/own", megabytes: 1)
        try FileManager.default.linkItem(at: original, to: box.home.appending(path: "project/linked"))
        let results = await DiskMeasure.measure([box.home.appending(path: "project").path, box.home.path])
        #expect(results[0] == Measurement(allocated: 3 * MB, reclaimable: 1 * MB))
        #expect(results[1] == Measurement(allocated: 3 * MB, reclaimable: 3 * MB))
    }

    @Test func clonesOnlyCountWhenEveryCloneGoes() async throws {
        let box = try Sandbox()
        let original = try box.file("store/file", megabytes: 2)
        try box.file("project/own", megabytes: 1)
        let clone = box.home.appending(path: "project/clone")
        #expect(clonefile(original.path, clone.path, 0) == 0)
        let results = await DiskMeasure.measure([box.home.appending(path: "project").path, box.home.path])
        #expect(results[0] == Measurement(allocated: 3 * MB, reclaimable: 1 * MB))
        #expect(results[1] == Measurement(allocated: 3 * MB, reclaimable: 3 * MB))
    }

    @Test func doesNotFollowSymlinks() async throws {
        let box = try Sandbox()
        try box.file("outside/big", megabytes: 4)
        try box.file("inside/small", megabytes: 1)
        try FileManager.default.createSymbolicLink(
            at: box.home.appending(path: "inside/link"), withDestinationURL: box.home.appending(path: "outside"))
        let result = await DiskMeasure.measure([box.home.appending(path: "inside").path])[0]
        #expect(result.allocated == 1 * MB)
    }

    @Test func reportsEachPathAndToleratesMissingOnes() async throws {
        let box = try Sandbox()
        try box.file("x/f", megabytes: 1)
        let file = try box.file("single", megabytes: 1)
        let results = await DiskMeasure.measure([box.home.appending(path: "x").path, "/nope/nothing", file.path])
        #expect(results.map(\.allocated) == [1 * MB, 0, 1 * MB])
    }
}
