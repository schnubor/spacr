import Foundation
import Synchronization

/// Finds big files in your own folders. Leaves out ~/Library, hidden folders, and anything
/// that looks like one file in Finder (apps, photo libraries), because taking single files
/// out of those breaks them.
public struct LargeFileScanner: Sendable {
    public static let defaultThreshold: Int64 = 100_000_000

    private static let skippedFolders: Set<String> = ["node_modules", "Pods"]
    private static let packageExtensions: Set<String> = [
        "app", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "aplibrary", "bundle",
        "framework", "xcframework", "xcodeproj", "xcworkspace", "xcarchive", "playground", "logicx", "band",
        "sparsebundle", "pvm", "utm", "vmwarevm", "rtfd", "pages", "numbers", "key", "plugin", "kext", "cxbottle",
    ]

    private let home: URL
    private let threshold: Int64

    public init(home: URL, threshold: Int64 = defaultThreshold) {
        self.home = home
        self.threshold = threshold
    }

    @concurrent
    public func scan() async -> [ReclaimableItem] {
        let root = home.standardizedFileURL.plainPath
        let threshold = threshold
        let found = Mutex<[ReclaimableItem]>([])

        await FileWalker<Bool>().walk([.init(path: root, context: true)]) { node, result in
            guard case .success(let entries) = result else { return [] }
            var children: [FileWalker<Bool>.Node] = []
            for entry in entries where !entry.name.hasPrefix(".") {
                switch entry.kind {
                case .directory:
                    let isLibrary = node.context && entry.name == "Library"
                    let ext = (entry.name as NSString).pathExtension.lowercased()
                    if isLibrary || entry.isMountPoint || Self.skippedFolders.contains(entry.name)
                        || Self.packageExtensions.contains(ext) { continue }
                    children.append(.init(path: node.path + "/" + entry.name, context: false))
                case .file where entry.allocated >= threshold:
                    let url = URL(filePath: node.path + "/" + entry.name)
                    let isShared = entry.hardLinks > 1 || entry.cloneCount > 1
                    let item = ReclaimableItem(
                        target: .path(url), name: entry.name,
                        detail: url.deletingLastPathComponent().abbreviated(home: URL(filePath: root)),
                        note: isShared ? "Has a copy that shares its data, so deleting only this one frees nothing" : nil,
                        advice: .review, isPersonal: true, date: Date(timeIntervalSince1970: entry.modified),
                        size: Measurement(allocated: entry.allocated, reclaimable: isShared ? 0 : entry.allocated))
                    found.withLock { $0.append(item) }
                default: break
                }
            }
            return children
        }
        return found.withLock { $0 }.sorted { $0.size.allocated > $1.size.allocated }
    }
}
