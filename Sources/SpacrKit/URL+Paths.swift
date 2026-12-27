import Foundation

extension URL {
    /// The path without a trailing slash. Foundation adds one to folders, and with it, system calls
    /// follow a symlink instead of looking at the link itself.
    public var plainPath: String {
        let path = path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Path with the home folder shortened to "~".
    public func abbreviated(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let base = home.plainPath
        guard plainPath == base || plainPath.hasPrefix(base + "/") else { return plainPath }
        return "~" + plainPath.dropFirst(base.count)
    }
}
