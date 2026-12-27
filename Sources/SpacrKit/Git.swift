import Foundation

/// The few Git commands Spacr needs.
enum Git {
    private static let environment = [
        "GIT_OPTIONAL_LOCKS": "0", // looking at a repository must not write to it
        "GIT_TERMINAL_PROMPT": "0",
        "LC_ALL": "C",
    ]

    static func run(_ arguments: [String]) async throws -> String {
        String(decoding: try await Shell.run("/usr/bin/git", arguments, environment: environment), as: UTF8.self)
    }

    /// Splits output of commands run with `-z`, where names can contain anything, even line breaks.
    static func fields(_ output: String) -> [String] {
        output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
    }
}
