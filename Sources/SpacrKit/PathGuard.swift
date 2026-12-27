import Foundation

/// The last check before anything is removed. Scanners only propose sensible paths, but every
/// removal passes through here again, so a scanner bug cannot take out something that matters.
public struct PathGuard: Sendable {
    public enum Refusal: Error, Equatable, LocalizedError {
        case missing, outsideAllowedFolders, protected

        public var errorDescription: String? {
            switch self {
            case .missing: "It no longer exists."
            case .outsideAllowedFolders: "It is outside the folders Spacr is allowed to change."
            case .protected: "It is on Spacr's protected list."
            }
        }
    }

    private let home: String
    private let applicationFolders: [String]

    /// Neither these folders nor anything inside them can be removed.
    private static let protectedTrees = [
        ".ssh", ".gnupg", ".aws", ".config", ".kube", ".password-store",
        "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Accounts", "Library/Calendars",
        "Library/Mobile Documents", "Library/CloudStorage", "Library/Photos", "Library/Safari",
        // Projects can link straight into the pnpm store, so deleting it would break them.
        "Library/pnpm", ".local/share/pnpm",
    ]

    /// Libraries that look like single files in Finder but hold years of photos, music or edits.
    private static let protectedPackages: Set<String> = [
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "aplibrary",
    ]

    public init(home: URL, applicationFolders: [URL] = [URL(filePath: "/Applications")]) {
        self.home = Self.resolve(home)
        self.applicationFolders = applicationFolders.map(Self.resolve)
    }

    public func check(_ url: URL) throws(Refusal) {
        // Resolve the parent only: if the item is a symlink, the link goes, never its target.
        let name = url.standardizedFileURL.lastPathComponent
        let parent = Self.resolve(url.standardizedFileURL.deletingLastPathComponent())
        let path = parent + "/" + name

        var info = stat()
        guard lstat(path, &info) == 0 else { throw .missing }
        let isDirectory = info.st_mode & S_IFMT == S_IFDIR

        if applicationFolders.contains(parent) {
            guard name.hasSuffix(".app") else { throw .protected }
            return
        }

        guard path.hasPrefix(home + "/") else { throw .outsideAllowedFolders }
        let relative = String(path.dropFirst(home.count + 1))
        let components = relative.lowercased().split(separator: "/").map(String.init)

        // Whole top-level folders of the home directory and of ~/Library are never removed.
        if isDirectory, components.count == 1 { throw .protected }
        if components[0] == "library", components.count == 2 { throw .protected }

        // Case-insensitive, like the default Mac file system.
        for tree in Self.protectedTrees.map({ $0.lowercased() }) {
            let joined = components.joined(separator: "/")
            if joined == tree || joined.hasPrefix(tree + "/") || tree.hasPrefix(joined + "/") { throw .protected }
        }
        for component in components {
            if Self.protectedPackages.contains((component as NSString).pathExtension) { throw .protected }
        }
    }

    private static func resolve(_ url: URL) -> String {
        guard let resolved = realpath(url.plainPath, nil) else {
            return url.standardizedFileURL.plainPath
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
