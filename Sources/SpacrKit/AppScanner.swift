import CoreServices
import Foundation

public struct InstalledApp: Identifiable, Sendable, Hashable {
    public var url: URL
    public var name: String
    public var bundleID: String
    public var version: String?
    public var lastOpened: Date?
    public var size: Measurement
    public var id: String { url.plainPath }
}

/// Lists installed apps and the files they leave around in ~/Library.
public struct AppScanner: Sendable {
    private let home: URL
    private let applicationFolders: [URL]

    public init(home: URL, applicationFolders: [URL]? = nil) {
        self.home = home
        self.applicationFolders = applicationFolders ?? [URL(filePath: "/Applications"), home.appending(path: "Applications")]
    }

    /// Apple's own apps are left out: macOS protects them or brings them back.
    /// Sizes are still zero here.
    func installedApps() -> [InstalledApp] {
        applicationFolders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "app" && !Self.isSymlink($0) }
                .compactMap(Self.describe)
        }.filter { !$0.bundleID.lowercased().hasPrefix("com.apple.") }
    }

    @concurrent
    public func scan() async -> [InstalledApp] {
        let apps = installedApps()

        let sizes = await DiskMeasure.measure(apps.map(\.id))
        return zip(apps, sizes).map { app, size in
            var app = app
            app.size = size
            return app
        }.sorted { $0.size.allocated > $1.size.allocated }
    }

    private static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
    }

    private static func describe(_ url: URL) -> InstalledApp? {
        guard
            let info = NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist")),
            let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty
        else { return nil }
        let path = url.plainPath
        let lastOpened = MDItemCreate(nil, path as CFString)
            .flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) } as? Date
        return InstalledApp(
            url: url, name: url.deletingPathExtension().lastPathComponent, bundleID: bundleID,
            version: info["CFBundleShortVersionString"] as? String, lastOpened: lastOpened, size: Measurement())
    }

    /// Files belonging to an app. Matches on the bundle identifier are certain; matches on the
    /// name are only suggestions, because two apps can share one.
    @concurrent
    public func leftovers(of app: InstalledApp) async -> [ReclaimableItem] {
        let id = app.bundleID
        // An identifier such as "app" would match far too much.
        guard id.split(separator: ".").count >= 2 else { return [] }

        let exact = [
            "Application Support/\(id)", "Caches/\(id)", "Caches/\(id).ShipIt", "Containers/\(id)",
            "Application Scripts/\(id)", "HTTPStorages/\(id)", "HTTPStorages/\(id).binarycookies", "WebKit/\(id)",
            "Preferences/\(id).plist", "Saved Application State/\(id).savedState", "LaunchAgents/\(id).plist",
            "Logs/\(id)", "Cookies/\(id).binarycookies",
        ]
        let byName = ["Application Support/\(app.name)", "Caches/\(app.name)", "Logs/\(app.name)"]

        var seen: Set<String> = []
        var items: [ReclaimableItem] = []
        for (paths, advice) in [(exact, ReclaimableItem.Advice.safe), (byName, .review)] {
            for path in paths {
                let url = home.appending(path: "Library/" + path)
                guard FileManager.default.fileExists(atPath: url.plainPath),
                      seen.insert(path.lowercased()).inserted else { continue }
                items.append(ReclaimableItem(
                    target: .path(url), name: url.lastPathComponent, detail: url.abbreviated(home: home),
                    note: advice == .review ? "Matched by name only" : nil, advice: advice, isPersonal: true))
            }
        }
        let sizes = await DiskMeasure.measure(items.map(\.id))
        return zip(items, sizes).map { item, size in
            var item = item
            item.size = size
            return item
        }.sorted { $0.size.reclaimable > $1.size.reclaimable }
    }
}
