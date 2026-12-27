import Foundation
import Synchronization

public struct CleanupGroup: Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case appCaches, developer, simulators, logs, downloads, backups, trash
    }

    public var kind: Kind
    /// Largest first.
    public var items: [ReclaimableItem]
    public var id: Kind { kind }
}

public struct ScanProgress: Sendable {
    public var finished: Int
    public var total: Int
    public var bytesFound: Int64
    public var fraction: Double { total == 0 ? 0 : Double(finished) / Double(total) }
}

/// Finds caches, logs and leftovers.
public struct CleanupScanner: Sendable {
    /// Smaller items are noise in the list and make no difference to the disk.
    static let minimumSize: Int64 = 1_000_000
    static let oldDownloadAge: TimeInterval = 90 * 86_400

    private let home: URL
    private let applicationFolders: [URL]?
    private let runningApps: Set<String>
    private let appName: @Sendable (String) -> String?
    private let now: Date

    /// - Parameters:
    ///   - runningApps: Bundle identifiers of open apps. Their caches are not selected by default.
    ///   - appName: Looks up an installed app's name by bundle identifier.
    public init(
        home: URL, applicationFolders: [URL]? = nil, runningApps: Set<String> = [],
        appName: @escaping @Sendable (String) -> String? = { _ in nil }, now: Date = .now
    ) {
        self.home = home
        self.applicationFolders = applicationFolders
        self.runningApps = runningApps
        self.appName = appName
        self.now = now
    }

    @concurrent
    public func scan(onProgress: @escaping @Sendable (ScanProgress) -> Void = { _ in }) async -> [CleanupGroup] {
        async let simulators = Simulators.items(home: home)
        let candidates: [(CleanupGroup.Kind, ReclaimableItem)] =
            (developerCaches() + (await Pnpm.items(home: home))).map { (.developer, $0) }
            + appCaches().map { (.appCaches, $0) }
            + logs().map { (.logs, $0) }
            + downloads().map { (.downloads, $0) }
            + backups().map { (.backups, $0) }
            + trash().map { (.trash, $0) }

        let progress = Mutex(ScanProgress(finished: 0, total: candidates.count, bytesFound: 0))
        let sizes = await DiskMeasure.measure(candidates.map { $0.1.measuredURL!.plainPath }) { _, size in
            onProgress(progress.withLock {
                $0.finished += 1
                $0.bytesFound += size.reclaimable
                return $0
            })
        }

        var groups: [CleanupGroup.Kind: [ReclaimableItem]] = [.simulators: await simulators]
        for ((kind, item), size) in zip(candidates, sizes) {
            var item = item
            item.size = size
            groups[kind, default: []].append(item)
        }
        return CleanupGroup.Kind.allCases.compactMap { kind in
            let items = (groups[kind] ?? [])
                .filter { $0.size.reclaimable >= Self.minimumSize }
                .sorted { $0.size.reclaimable > $1.size.reclaimable }
            return items.isEmpty ? nil : CleanupGroup(kind: kind, items: items)
        }
    }

    // MARK: - Developer tools

    private struct KnownCache {
        var path: String
        var name: String
        var note: String
        var advice: ReclaimableItem.Advice = .safe
        /// List the folder's contents one by one instead of the folder itself.
        var listsChildren = false
    }

    private static let knownCaches: [KnownCache] = [
        .init(path: "Library/Developer/Xcode/DerivedData", name: "Xcode build data", note: "Rebuilt on the next build", listsChildren: true),
        .init(path: "Library/Developer/Xcode/iOS DeviceSupport", name: "iOS device support", note: "Copied again when you connect the device", listsChildren: true),
        .init(path: "Library/Developer/Xcode/watchOS DeviceSupport", name: "watchOS device support", note: "Copied again when you connect the device", listsChildren: true),
        .init(path: "Library/Developer/Xcode/Archives", name: "Xcode archives", note: "Needed to read crash reports of builds you shipped", advice: .review, listsChildren: true),
        .init(path: "Library/Developer/Xcode/UserData/Previews", name: "SwiftUI previews", note: "Rebuilt when you open a preview"),
        .init(path: "Library/Caches/com.apple.dt.Xcode", name: "Xcode cache", note: "Rebuilt by Xcode"),
        .init(path: "Library/Caches/org.swift.swiftpm", name: "Swift packages", note: "Downloaded again when needed"),
        .init(path: ".npm/_cacache", name: "npm cache", note: "Downloaded again when needed"),
        .init(path: ".npm/_npx", name: "npx packages", note: "Downloaded again when needed"),
        .init(path: ".npm/_logs", name: "npm logs", note: "Old install logs"),
        .init(path: "Library/Caches/pnpm", name: "pnpm metadata", note: "Downloaded again when needed"),
        .init(path: "Library/Caches/Yarn", name: "Yarn cache", note: "Downloaded again when needed"),
        .init(path: ".yarn/berry/cache", name: "Yarn cache (berry)", note: "Downloaded again when needed"),
        .init(path: ".bun/install/cache", name: "Bun cache", note: "Downloaded again when needed"),
        .init(path: "Library/Caches/deno", name: "Deno cache", note: "Downloaded again when needed"),
        .init(path: "Library/Caches/node-gyp", name: "node-gyp headers", note: "Downloaded again when needed"),
        .init(path: "Library/Caches/typescript", name: "TypeScript types", note: "Downloaded again by your editor"),
        .init(path: "Library/Caches/Homebrew", name: "Homebrew downloads", note: "Downloaded again when needed"),
        .init(path: "Library/Caches/CocoaPods", name: "CocoaPods cache", note: "Downloaded again when needed"),
        .init(path: "Library/Caches/pip", name: "pip cache", note: "Downloaded again when needed"),
        .init(path: ".cache/uv", name: "uv cache", note: "Downloaded again when needed"),
        .init(path: "Library/Caches/go-build", name: "Go build cache", note: "Rebuilt on the next build"),
        .init(path: ".cargo/registry/cache", name: "Cargo downloads", note: "Downloaded again when needed"),
        .init(path: ".cargo/registry/src", name: "Cargo sources", note: "Unpacked again when needed"),
        .init(path: ".gradle/caches", name: "Gradle cache", note: "Downloaded again when needed"),
        .init(path: "Library/Caches/ms-playwright", name: "Playwright browsers", note: "Tests fail until you run playwright install", advice: .review),
        .init(path: "Library/Caches/Cypress", name: "Cypress", note: "Tests fail until you run cypress install", advice: .review),
        .init(path: ".cache/puppeteer", name: "Puppeteer browsers", note: "Scripts fail until you reinstall them", advice: .review),
        .init(path: ".cache/huggingface", name: "Hugging Face models", note: "Large downloads if you still use them", advice: .review),
    ]

    private func developerCaches() -> [ReclaimableItem] {
        var items = Self.knownCaches.flatMap { cache -> [ReclaimableItem] in
            let folder = home.appending(path: cache.path)
            if cache.listsChildren {
                return children(of: folder).map { child in
                    ReclaimableItem(
                        target: .path(child), name: Self.withoutHash(child.lastPathComponent), detail: cache.name,
                        note: cache.note, advice: cache.advice, isPersonal: cache.advice == .review)
                }
            }
            guard exists(folder) else { return [] }
            return [ReclaimableItem(target: .path(folder), name: cache.name, detail: display(folder), note: cache.note, advice: cache.advice)]
        }
        // Tools put all sorts of things in ~/.cache, so anything unknown needs a look.
        let known = Set(Self.knownCaches.map(\.path))
        items += children(of: home.appending(path: ".cache"))
            .filter { !known.contains(".cache/" + $0.lastPathComponent) }
            .map {
                ReclaimableItem(
                    target: .path($0), name: $0.lastPathComponent, detail: display($0),
                    note: "Unknown to Spacr, so check what uses it", advice: .review)
            }
        return items
    }

    /// "MyApp-gkzqhdwpfoyzslbdmhpcyjwkqyfw" → "MyApp"
    private static func withoutHash(_ name: String) -> String {
        guard let dash = name.lastIndex(of: "-") else { return name }
        let suffix = name[name.index(after: dash)...]
        return suffix.count == 28 && suffix.allSatisfy(\.isLowercase) ? String(name[..<dash]) : name
    }

    // MARK: - App caches

    /// Vendors that share one cache folder between their apps, with the start of their identifiers.
    private static let vendors = [
        "google": "com.google.", "jetbrains": "com.jetbrains.", "mozilla": "org.mozilla.", "firefox": "org.mozilla.",
        "steam": "com.valvesoftware.",
    ]

    private func appCaches() -> [ReclaimableItem] {
        let known = Set(Self.knownCaches.map(\.path))
        let installed = Dictionary(
            AppScanner(home: home, applicationFolders: applicationFolders).installedApps()
                .map { ($0.name.lowercased(), $0.bundleID) },
            uniquingKeysWith: { first, _ in first })

        return children(of: home.appending(path: "Library/Caches")).compactMap { url in
            let folder = url.lastPathComponent
            // macOS looks after its own caches, and many of them are locked anyway.
            if folder.hasPrefix("com.apple.") || known.contains("Library/Caches/" + folder) { return nil }

            for suffix in [".ShipIt", "-updater"] where folder.hasSuffix(suffix) {
                let base = String(folder.dropLast(suffix.count))
                return ReclaimableItem(
                    target: .path(url), name: "\(appName(base) ?? base) updates", detail: display(url),
                    note: "Update files that were already downloaded", advice: .safe, bundleID: base)
            }

            var name = folder
            var bundleID: String?
            var isRunning = false
            if Self.looksLikeBundleID(folder) {
                bundleID = folder
                name = appName(folder) ?? folder
                isRunning = runningApps.contains(folder)
            } else if let match = installed[folder.lowercased()] {
                bundleID = match
                isRunning = runningApps.contains(match)
            } else if let prefix = Self.vendors[folder.lowercased()] {
                isRunning = runningApps.contains { $0.hasPrefix(prefix) }
            } else {
                return ReclaimableItem(
                    target: .path(url), name: folder, detail: display(url),
                    note: "No matching app found, so check what uses it", advice: .review)
            }
            return ReclaimableItem(
                target: .path(url), name: name, detail: display(url),
                note: isRunning ? "Open right now, so quit it first" : nil,
                advice: isRunning ? .review : .safe, bundleID: bundleID)
        }
    }

    /// Reverse-DNS names such as "com.spotify.client".
    static func looksLikeBundleID(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 3 && parts.allSatisfy { !$0.isEmpty } && !name.contains(" ")
            && (2...6).contains(parts[0].count) && parts[0].allSatisfy(\.isLetter)
    }

    // MARK: - Logs, downloads, backups, trash

    private func logs() -> [ReclaimableItem] {
        children(of: home.appending(path: "Library/Logs")).map {
            ReclaimableItem(target: .path($0), name: $0.lastPathComponent, detail: display($0), advice: .safe)
        }
    }

    private func downloads() -> [ReclaimableItem] {
        children(of: home.appending(path: "Downloads")).compactMap { url in
            let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey])
            let added = values?.addedToDirectoryDate ?? values?.contentModificationDate
            let isInstaller = ["dmg", "pkg", "xip", "iso"].contains(url.pathExtension.lowercased())
            let isOld = added.map { now.timeIntervalSince($0) > Self.oldDownloadAge } ?? false
            guard isInstaller || isOld else { return nil }
            return ReclaimableItem(
                target: .path(url), name: url.lastPathComponent, detail: isInstaller ? "Installer" : "Old download",
                advice: .review, isPersonal: true, date: added)
        }
    }

    private func backups() -> [ReclaimableItem] {
        children(of: home.appending(path: "Library/Application Support/MobileSync/Backup")).map { url in
            let info = NSDictionary(contentsOf: url.appending(path: "Info.plist"))
            return ReclaimableItem(
                target: .path(url), name: info?["Device Name"] as? String ?? "Device backup",
                detail: "iPhone or iPad backup", note: "Can't be recreated once the device is gone",
                advice: .review, isPersonal: true, date: info?["Last Backup Date"] as? Date)
        }
    }

    private func trash() -> [ReclaimableItem] {
        let url = home.appending(path: ".Trash")
        guard !children(of: url).isEmpty else { return [] }
        return [ReclaimableItem(
            target: .trash(url), name: "Trash", detail: "Everything in your Trash",
            note: "Can't be undone", advice: .review)]
    }

    // MARK: - Helpers

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.plainPath) }

    private func children(of url: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
            .filter { ![".DS_Store", ".localized"].contains($0.lastPathComponent) }
    }

    private func display(_ url: URL) -> String { url.abbreviated(home: home) }
}
