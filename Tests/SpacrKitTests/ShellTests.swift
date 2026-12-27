import Foundation
import Testing
@testable import SpacrKit

@Suite struct ShellTests {
    /// Waiting for a tool used to hang now and then, so run plenty of them at once.
    @Test(.timeLimit(.minutes(1))) func manyShortToolsAllFinish() async throws {
        let finished = try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<400 {
                group.addTask { String(decoding: try await Shell.run("/bin/echo", ["\(index)"]), as: UTF8.self) }
            }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(finished.count == 400)
    }

    @Test(.timeLimit(.minutes(1))) func largeOutputOnBothPipesDoesNotBlock() async throws {
        let script = "head -c 3000000 /dev/zero; head -c 3000000 /dev/zero >&2"
        #expect(try await Shell.run("/bin/sh", ["-c", script]).count == 3_000_000)
    }

    @Test func reportsWhatTheToolSaid() async {
        await #expect { try await Shell.run("/bin/sh", ["-c", "echo nope >&2; exit 3"]) } throws: { $0.localizedDescription == "nope" }
        await #expect { try await Shell.run("/bin/sh", ["-c", "echo nope; exit 3"]) } throws: { $0.localizedDescription == "nope" }
        await #expect(throws: (any Error).self) { try await Shell.run("/no/such/tool", []) }
    }
}
