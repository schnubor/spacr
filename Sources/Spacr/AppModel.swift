import AppKit
import SpacrKit
import SwiftUI

@MainActor @Observable
final class AppModel {
    enum Phase { case idle, scanning, done }

    struct Removal { var finished: Int; var names: [String]; var isStopping = false }

    struct Report: Identifiable {
        let id = UUID()
        var result: RemovalReport
    }

    var section: Section? = .cleanup
    private(set) var disk: DiskSpace?
    private(set) var hasFullDiskAccess = false
    private(set) var removal: Removal?
    var report: Report?

    /// What was found on this Mac. Only ever grows, so sections don't come and go.
    private var code: DeveloperCheck
    private var isLookingForCode = false
    private var alwaysShowsDeveloperSections: Bool
    /// Nil when trying Spacr on a made-up home folder, which should not affect the real one.
    private let defaults: UserDefaults?

    let cleanup: CleanupModel
    let projects: ProjectsModel
    let worktrees: WorktreesModel
    let largeFiles: LargeFilesModel
    let apps: AppsModel
    let growth: GrowthModel

    /// Both are set last in `init`, because they need the rest.
    private(set) var updates: Updates!

    private(set) var menuBar: MenuBar!

    let home: URL
    private let remover: Remover
    private var removalTask: Task<RemovalReport, Never>?

    init() {
        // Lets you try everything on a made-up home folder without touching real files.
        let override = ProcessInfo.processInfo.environment["SPACR_HOME"].map { URL(filePath: $0) }
        let home = override ?? FileManager.default.homeDirectoryForCurrentUser
        let appFolders = override == nil
            ? [URL(filePath: "/Applications"), home.appending(path: "Applications")]
            : [home.appending(path: "Applications")]
        let pathGuard = PathGuard(home: home, applicationFolders: appFolders)

        self.home = home
        let defaults = override == nil ? UserDefaults.standard : nil
        self.defaults = defaults
        code = DeveloperCheck(
            hasProjects: defaults?.bool(forKey: "hasProjects") ?? false,
            hasWorktrees: defaults?.bool(forKey: "hasWorktrees") ?? false)
        alwaysShowsDeveloperSections = defaults?.bool(forKey: "showsDeveloperSections") ?? false
        if override == nil {
            remover = Remover(pathGuard: pathGuard)
        } else {
            let trash = home.appending(path: ".Trash")
            remover = Remover(
                pathGuard: pathGuard,
                trashFile: { url in
                    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(
                        at: url, to: trash.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)"))
                },
                pruneStore: { try await Pnpm.prune($0, home: home) })
        }
        cleanup = CleanupModel(home: home, appFolders: appFolders)
        projects = ProjectsModel(home: home)
        worktrees = WorktreesModel(home: home)
        largeFiles = LargeFilesModel(home: home)
        apps = AppsModel(home: home, appFolders: appFolders)
        growth = GrowthModel(home: home, outsideFolders: override == nil ? FolderScanner.commonOutsideFolders : [])
        menuBar = MenuBar(model: self, defaults: defaults)
        updates = Updates(
            isEnabled: override == nil,
            isBusy: { [weak self] in self?.removal != nil },
            installLater: { [weak self] install in
                guard let menuBar = self?.menuBar, menuBar.isShown else { return false }
                menuBar.pendingUpdate = install
                return true
            })
        refreshStatus()
    }

    // MARK: - Sections

    /// Projects and Worktrees mean nothing to people who don't write code, so they only show up once there is some.
    var sections: [Section] {
        Section.allCases.filter { section in
            switch section {
            case .projects: code.hasProjects || alwaysShowsDeveloperSections
            case .worktrees: code.hasWorktrees || alwaysShowsDeveloperSections
            default: true
            }
        }
    }

    var foundAllDeveloperSections: Bool { code.hasProjects && code.hasWorktrees }

    var showsDeveloperSections: Bool {
        get { alwaysShowsDeveloperSections || foundAllDeveloperSections }
        set {
            withAnimation(.snappy) {
                alwaysShowsDeveloperSections = newValue
                if let section, !sections.contains(section) { self.section = .cleanup }
            }
            defaults?.set(newValue, forKey: "showsDeveloperSections")
        }
    }

    /// Only looks in code folders. Searching Documents or the Desktop would make macOS ask for permission.
    func lookForCode() async {
        guard !isLookingForCode, !foundAllDeveloperSections else { return }
        isLookingForCode = true
        defer { isLookingForCode = false }
        let found = await DeveloperCheck.look(in: projects.folders)
        withAnimation(.snappy) {
            code.hasProjects = code.hasProjects || found.hasProjects
            code.hasWorktrees = code.hasWorktrees || found.hasWorktrees
        }
        defaults?.set(code.hasProjects, forKey: "hasProjects")
        defaults?.set(code.hasWorktrees, forKey: "hasWorktrees")
    }

    // MARK: - Disk and removal

    func refreshStatus() {
        disk = DiskSpace.current(for: home)
        // Only readable with Full Disk Access, and looking at it never triggers a prompt.
        let probe = open(home.appending(path: "Library/Application Support/com.apple.TCC/TCC.db").plainPath, O_RDONLY)
        hasFullDiskAccess = probe >= 0
        if probe >= 0 { close(probe) }
    }

    func remove(_ items: [ReclaimableItem], mode: Remover.Mode) async {
        guard removal == nil, !items.isEmpty else { return }
        removal = Removal(finished: 0, names: items.map(\.name))
        let remover = remover
        let task = Task {
            await remover.remove(items, mode: mode) { finished in
                Task { @MainActor in self.removal?.finished = finished }
            }
        }
        removalTask = task
        let result = await task.value
        removalTask = nil
        removal = nil

        let gone = result.removedIDs
        withAnimation(.snappy) {
            cleanup.forget(gone)
            projects.forget(gone)
            worktrees.forget(gone)
            largeFiles.forget(gone)
            apps.forget(gone)
            refreshStatus()
        }
        report = Report(result: result)
    }

    /// Finishes the current item and leaves the rest alone.
    func stopRemoval() {
        removal?.isStopping = true
        removalTask?.cancel()
    }

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}

@MainActor @Observable
final class CleanupModel {
    private(set) var phase = AppModel.Phase.idle
    private(set) var groups: [CleanupGroup] = []
    private(set) var progress: ScanProgress?
    var selection: Set<String> = []

    private let home: URL
    private let appFolders: [URL]

    init(home: URL, appFolders: [URL]) {
        self.home = home
        self.appFolders = appFolders
    }

    var selectedItems: [ReclaimableItem] { groups.flatMap(\.items).filter { selection.contains($0.id) } }

    func scan() async {
        guard phase != .scanning else { return }
        phase = .scanning
        progress = nil
        let scanner = CleanupScanner(
            home: home, applicationFolders: appFolders,
            runningApps: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)),
            appName: { id in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent
            })
        let result = await scanner.scan { progress in
            Task { @MainActor in
                // Updates can arrive out of order.
                if progress.finished > self.progress?.finished ?? -1 { self.progress = progress }
            }
        }
        withAnimation(.snappy) {
            groups = result
            selection = Set(result.flatMap(\.items).filter { $0.advice == .safe }.map(\.id))
            phase = .done
        }
    }

    func forget(_ ids: Set<String>) {
        selection.subtract(ids)
        groups = groups.compactMap { group in
            var group = group
            group.items.removeAll { ids.contains($0.id) }
            return group.items.isEmpty ? nil : group
        }
    }
}

@MainActor @Observable
final class ProjectsModel {
    private(set) var phase = AppModel.Phase.idle
    private(set) var projects: [Project] = []
    private(set) var folders: [URL]
    var selection: Set<String> = []

    private let home: URL
    private var task: Task<[Project], Never>?
    private static let storageKey = "projectFolders"

    init(home: URL) {
        self.home = home
        let saved = UserDefaults.standard.stringArray(forKey: Self.storageKey)?.map { URL(filePath: $0) }
        let inHome = saved?.filter { $0.plainPath.hasPrefix(home.plainPath + "/") }
        folders = inHome.flatMap { $0.isEmpty ? nil : $0 } ?? ProjectScanner.defaultRoots(home: home)
    }

    var selectedItems: [ReclaimableItem] { projects.filter { selection.contains($0.id) }.flatMap(\.artifacts) }

    func scan() async {
        guard phase != .scanning else { return }
        phase = .scanning
        projects = []
        selection = []
        let folders = folders
        let task = Task {
            await ProjectScanner().scan(folders) { found in
                Task { @MainActor in if self.phase == .scanning { self.projects = found } }
            }
        }
        self.task = task
        let result = await task.value
        phase = .done
        withAnimation(.snappy) { projects = result }
    }

    /// Keeps what was found so far.
    func stop() { task?.cancel() }

    func inactive(days: Int) -> [Project] {
        let limit = Date.now.addingTimeInterval(-Double(days) * 86_400)
        return projects.filter { $0.lastWorkedOn.map { $0 < limit } ?? false }
    }

    /// Returns false if the folder is outside the home folder, where Spacr never removes anything.
    func add(_ folder: URL) -> Bool {
        guard folder.plainPath.hasPrefix(home.plainPath + "/") else { return false }
        if !folders.contains(where: { $0.plainPath == folder.plainPath }) { folders.append(folder) }
        save()
        return true
    }

    func removeFolder(_ folder: URL) {
        folders.removeAll { $0 == folder }
        save()
    }

    private func save() { UserDefaults.standard.set(folders.map(\.plainPath), forKey: Self.storageKey) }

    func forget(_ ids: Set<String>) {
        projects = projects.compactMap { project in
            // A project can be a worktree that is gone as a whole.
            if ids.contains(project.id) { return nil }
            var project = project
            project.artifacts.removeAll { ids.contains($0.id) }
            return project.artifacts.isEmpty ? nil : project
        }
        selection.formIntersection(projects.map(\.id))
    }
}

@MainActor @Observable
final class WorktreesModel {
    enum Phase { case idle, checking, measuring, done }

    private(set) var phase = Phase.idle
    /// Oldest first.
    private(set) var worktrees: [Worktree] = []
    private(set) var total = 0
    var selection: Set<String> = []

    private let scanner: WorktreeScanner
    private var scanTask: Task<[Worktree], Never>?
    private var measureTask: Task<Void, Never>?

    init(home: URL) { scanner = WorktreeScanner(home: home) }

    var removable: [Worktree] { worktrees.filter { $0.blocker == nil } }
    var kept: [Worktree] { worktrees.filter { $0.blocker != nil } }
    var selected: [Worktree] { worktrees.filter { selection.contains($0.id) } }

    func unused(days: Int) -> [Worktree] {
        let limit = Date.now.addingTimeInterval(-Double(days) * 86_400)
        return removable.filter { $0.lastUsed.map { $0 < limit } ?? false }
    }

    func scan(_ folders: [URL]) async {
        guard phase != .checking else { return }
        await stopMeasuring()
        phase = .checking
        worktrees = []
        total = 0
        selection = []
        let scanner = scanner
        let task = Task {
            await scanner.scan(folders) { checked, total in
                Task { @MainActor in
                    // Updates can arrive out of order.
                    guard self.phase == .checking, checked.count >= self.worktrees.count else { return }
                    self.worktrees = checked
                    self.total = total
                }
            }
        }
        scanTask = task
        let result = await task.value
        worktrees = result
        phase = .done
        await measureMissing()
    }

    /// Keeps what was found so far.
    func stop() {
        scanTask?.cancel()
        measureTask?.cancel()
    }

    /// Sizes take much longer than the checks, so they fill in while the list is already usable.
    func measureMissing() async {
        let missing = removable.filter { $0.size == nil }
        guard phase == .done, !missing.isEmpty else { return }
        phase = .measuring
        let scanner = scanner
        let task = Task {
            await scanner.measure(missing) { id, size in
                Task { @MainActor in
                    guard let index = self.worktrees.firstIndex(where: { $0.id == id }) else { return }
                    self.worktrees[index].size = size
                }
            }
        }
        measureTask = task
        await task.value
        if phase == .measuring { phase = .done }
    }

    func stopMeasuring() async {
        measureTask?.cancel()
        await measureTask?.value
        measureTask = nil
        if phase == .measuring { phase = .done }
    }

    func forget(_ ids: Set<String>) {
        selection.subtract(ids)
        worktrees.removeAll { ids.contains($0.id) }
    }
}

@MainActor @Observable
final class LargeFilesModel {
    private(set) var phase = AppModel.Phase.idle
    private(set) var files: [ReclaimableItem] = []
    var selection: Set<String> = []

    private let home: URL
    init(home: URL) { self.home = home }

    var selectedItems: [ReclaimableItem] { files.filter { selection.contains($0.id) } }

    func scan() async {
        guard phase != .scanning else { return }
        phase = .scanning
        selection = []
        let result = await LargeFileScanner(home: home).scan()
        withAnimation(.snappy) { files = result; phase = .done }
    }

    func forget(_ ids: Set<String>) {
        selection.subtract(ids)
        files.removeAll { ids.contains($0.id) }
    }
}

@MainActor @Observable
final class AppsModel {
    private(set) var phase = AppModel.Phase.idle
    private(set) var apps: [InstalledApp] = []

    private let scanner: AppScanner
    init(home: URL, appFolders: [URL]) { scanner = AppScanner(home: home, applicationFolders: appFolders) }

    func scan() async {
        guard phase != .scanning else { return }
        phase = .scanning
        // Removing Spacr with Spacr would pull the rug out from under the running app.
        let result = await scanner.scan().filter { $0.bundleID != Bundle.main.bundleIdentifier }
        withAnimation(.snappy) { apps = result; phase = .done }
    }

    func leftovers(of app: InstalledApp) async -> [ReclaimableItem] { await scanner.leftovers(of: app) }

    func isRunning(_ app: InstalledApp) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty
    }

    func forget(_ ids: Set<String>) { apps.removeAll { ids.contains($0.id) } }
}

@MainActor @Observable
final class GrowthModel {
    private(set) var isScanning = false
    private(set) var filesSeen = 0
    /// When snapshots were taken, newest first.
    private(set) var dates: [Date] = []
    private(set) var result: Growth?
    /// The snapshot the newest one is compared with.
    var baseline: Date?
    var failedToSave = false

    private let home: URL
    private let outsideFolders: [String]
    private let store: SnapshotStore
    private var task: Task<FolderSnapshot?, Never>?
    /// From the newest snapshot, to estimate how long a scan takes.
    private var expectedFiles: Int?

    init(home: URL, outsideFolders: [String]) {
        self.home = home
        self.outsideFolders = outsideFolders
        store = SnapshotStore(folder: home.appending(path: "Library/Application Support/Spacr/Snapshots"))
    }

    var fraction: Double? { expectedFiles.map { min(1, Double(filesSeen) / Double(max(1, $0))) } }

    func load() async {
        guard dates.isEmpty else { return }
        dates = store.dates()
        baseline = dates.first.flatMap { Growth.defaultBaseline(for: $0, in: dates) }
        await compare()
    }

    /// - Parameter inBackground: Takes longer, but leaves the Mac alone, and fails without a message.
    func scan(hasFullDiskAccess: Bool, inBackground: Bool = false) async {
        guard !isScanning else { return }
        isScanning = true
        filesSeen = 0
        defer { isScanning = false }
        let scanner = FolderScanner(home: home, outsideFolders: outsideFolders, hasFullDiskAccess: hasFullDiskAccess,
            inBackground: inBackground)
        let task = Task {
            await scanner.scan { files in
                // Updates can arrive out of order.
                Task { @MainActor in self.filesSeen = max(self.filesSeen, files) }
            }
        }
        self.task = task
        guard let snapshot = await task.value else { return }
        do { try store.save(snapshot) } catch {
            failedToSave = !inBackground
            return
        }
        dates = store.dates()
        baseline = Growth.defaultBaseline(for: snapshot.date, in: dates)
        await compare()
    }

    /// Nothing is saved, because half a scan can't be compared with anything.
    func stop() { task?.cancel() }

    func compare() async {
        guard let latest = dates.first else { return }
        let store = store, baseline = baseline
        let (files, growth) = await Task.detached { () -> (Int?, Growth?) in
            guard let new = try? store.load(latest) else { return (nil, nil) }
            guard let baseline, let old = try? store.load(baseline) else { return (new.fileCount, nil) }
            return (new.fileCount, Growth(from: old, to: new))
        }.value
        // The choice may have changed while this was loading.
        guard baseline == self.baseline, latest == dates.first else { return }
        expectedFiles = files
        withAnimation(.snappy) { result = growth }
    }
}
