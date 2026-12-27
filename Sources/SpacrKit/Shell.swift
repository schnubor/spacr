import Foundation
import Synchronization

enum Shell {
    struct Failure: Error, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Apple's `git` and `xcrun` pop up an installer on Macs without developer tools, so check quietly first.
    static func hasDeveloperTools() async -> Bool {
        (try? await run("/usr/bin/xcode-select", ["-p"])) != nil
    }

    /// Runs a tool and returns its standard output.
    static func run(
        _ executable: String, _ arguments: [String], environment: [String: String] = [:], directory: URL? = nil
    ) async throws -> Data {
        let process = Process()
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice

        return try await withCheckedThrowingContinuation { continuation in
            // Not `waitUntilExit()`: it can miss the exit and hang when called from another thread
            // than the one that started the process, which is normal in async code.
            let group = DispatchGroup()
            group.enter()
            process.terminationHandler = { _ in group.leave() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                group.leave()
                continuation.resume(throwing: error)
                return
            }
            // Drain both pipes at once, so neither can fill up and block the tool. These reads block,
            // so they stay off Swift's cooperative threads.
            let data = Mutex(Data())
            let message = Mutex(Data())
            DispatchQueue.global().async(group: group) {
                let all = (try? output.fileHandleForReading.readToEnd()) ?? Data()
                data.withLock { $0 = all }
            }
            DispatchQueue.global().async(group: group) {
                let all = (try? errors.fileHandleForReading.readToEnd()) ?? Data()
                message.withLock { $0 = all }
            }
            group.notify(queue: .global()) {
                if process.terminationStatus == 0 {
                    continuation.resume(returning: data.withLock { $0 })
                } else {
                    // Some tools, pnpm among them, report errors on standard output.
                    let texts = [message.withLock { $0 }, data.withLock { $0 }].map {
                        String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    continuation.resume(throwing: Failure(message: texts.first { !$0.isEmpty } ?? ""))
                }
            }
        }
    }
}
