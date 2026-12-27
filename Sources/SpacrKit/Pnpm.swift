import Foundation

/// The pnpm store. Projects can link straight into it, so only pnpm itself may clean it.
public enum Pnpm {
    struct Failure: Error, LocalizedError {
        var errorDescription: String? { "The pnpm version that belongs to this store was not found." }
    }

    /// One installed copy of pnpm.
    struct Tool: Sendable {
        var executable: URL
        var arguments: [String] = []
        /// Where pnpm finds `node`. Apps opened from the Finder don't get the PATH of your shell.
        var path: String

        func run(_ arguments: [String], home: URL) async throws -> String {
            let data = try await Shell.run(
                executable.plainPath, self.arguments + arguments,
                environment: [
                    "HOME": home.plainPath, "PATH": path + ":/usr/bin:/bin",
                    "COREPACK_ENABLE_NETWORK": "0", // looking for a pnpm version must not download one
                ],
                // Inside a project, pnpm switches to the version that project asks for.
                directory: URL(filePath: "/"))
            return String(decoding: data, as: UTF8.self)
        }
    }

    static let systemFolders = [URL(filePath: "/opt/homebrew/bin"), URL(filePath: "/usr/local/bin")]

    /// Stores that an installed pnpm can clean. Others are left out, because nothing can be done about them.
    static func items(home: URL, systemFolders: [URL] = systemFolders) async -> [ReclaimableItem] {
        let stores = stores(home: home)
        guard !stores.isEmpty else { return [] }
        let owners = await owners(home: home, systemFolders: systemFolders)
        return stores.filter { owners[$0.lastPathComponent] != nil }.map { store in
            ReclaimableItem(
                target: .pnpmStore(store), name: "pnpm store", detail: store.abbreviated(home: home),
                note: "Frees at least this much, and pnpm downloads packages again when needed", advice: .review)
        }
    }

    public static func prune(
        _ store: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws {
        try await prune(store, home: home, systemFolders: systemFolders)
    }

    static func prune(_ store: URL, home: URL, systemFolders: [URL]) async throws {
        guard stores(home: home).contains(where: { $0.plainPath == store.plainPath }) else { throw PathGuard.Refusal.missing }
        guard let tool = await owners(home: home, systemFolders: systemFolders)[store.lastPathComponent] else { throw Failure() }
        _ = try await tool.run(["store", "prune", "--store-dir", root(home: home).plainPath], home: home)
    }

    // MARK: - Finding stores and the pnpm they belong to

    private static func root(home: URL) -> URL { home.appending(path: "Library/pnpm/store") }

    /// pnpm keeps one store per format, such as "v10" and "v11".
    private static func stores(home: URL) -> [URL] {
        matches("v*", in: root(home: home)).filter {
            FileManager.default.fileExists(atPath: $0.appending(path: "files").plainPath)
        }
    }

    /// The pnpm to use for each store format. A pnpm only ever prunes its own format, and which
    /// one that is only pnpm knows, so ask every copy. The newest copy wins.
    private static func owners(home: URL, systemFolders: [URL]) async -> [String: Tool] {
        let root = root(home: home)
        let tools = tools(home: home, systemFolders: systemFolders)
        let formats = await withTaskGroup(of: (Int, String?).self) { group in
            for (index, tool) in tools.enumerated() {
                group.addTask {
                    let output = try? await tool.run(["store", "path", "--store-dir", root.plainPath], home: home)
                    let line = output?.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
                    let store = URL(filePath: line.trimmingCharacters(in: .whitespaces))
                    let isInRoot = store.deletingLastPathComponent().resolvingSymlinksInPath().plainPath
                        == root.resolvingSymlinksInPath().plainPath
                    return (index, isInRoot ? store.lastPathComponent : nil)
                }
            }
            return await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        return formats.sorted { $0.key < $1.key }.reduce(into: [:]) { owners, format in
            if owners[format.value] == nil { owners[format.value] = tools[format.key] }
        }
    }

    /// Where Node version managers and pnpm's own installer put their programs.
    private static let programFolders = [
        "Library/pnpm", "Library/pnpm/bin", "Library/pnpm/.tools/pnpm/*/bin", ".volta/bin",
        ".nvm/versions/node/*/bin", ".local/share/fnm/node-versions/*/installation/bin",
        "Library/Application Support/fnm/node-versions/*/installation/bin",
        ".local/share/mise/installs/node/*/bin", ".asdf/installs/nodejs/*/bin",
    ]

    static func tools(home: URL, systemFolders: [URL]) -> [Tool] {
        let folders = programFolders.flatMap { matches($0, in: home) } + systemFolders
        func isExecutable(_ url: URL) -> Bool { FileManager.default.isExecutableFile(atPath: url.plainPath) }
        let node = folders.first { isExecutable($0.appending(path: "node")) }

        // Corepack keeps every version a project asked for, while its `pnpm` command only runs one of them.
        let corepack = node.map { node in
            [".cache/node/corepack/v1/pnpm/*/bin", ".cache/node/corepack/pnpm/*/bin"]
                .flatMap { matches($0, in: home) }
                .flatMap { [$0.appending(path: "pnpm.mjs"), $0.appending(path: "pnpm.cjs")] }
                .filter { FileManager.default.fileExists(atPath: $0.plainPath) }
                .map { Tool(executable: node.appending(path: "node"), arguments: [$0.plainPath], path: node.plainPath) }
        } ?? []
        let installed = folders.map { ($0, $0.appending(path: "pnpm")) }.filter { isExecutable($0.1) }.map { folder, pnpm in
            // Its own folder first: a pnpm installed with npm belongs to the Node version next to it.
            Tool(executable: pnpm, path: [folder, node].compactMap { $0?.plainPath }.joined(separator: ":"))
        }
        return corepack + installed
    }

    /// Existing folders that match a path in which one component may contain "*", newest version first.
    private static func matches(_ pattern: String, in base: URL) -> [URL] {
        pattern.split(separator: "/").map(String.init).reduce([base]) { folders, component in
            guard component.hasSuffix("*") else { return folders.map { $0.appending(path: component) } }
            return folders.flatMap { folder in
                ((try? FileManager.default.contentsOfDirectory(atPath: folder.plainPath)) ?? [])
                    .filter { $0.hasPrefix(component.dropLast()) && !$0.hasPrefix(".") }
                    .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                    .map { folder.appending(path: $0) }
            }
        }
    }
}
