import SpacrKit
import SwiftUI

@main
struct SpacrApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        @Bindable var model = delegate.model
        @Bindable var menuBar = delegate.model.menuBar
        Window("Spacr", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 540)
                .tint(.accent)
        }
        .defaultSize(width: 980, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) { UpdateCommands(updates: model.updates) }
            CommandGroup(after: .toolbar) {
                ForEach(model.sections) { section in
                    Button(section.title) { model.section = section }
                        .keyboardShortcut(KeyEquivalent(section.shortcut))
                }
                Divider()
                // Nothing to choose once both are there anyway.
                Toggle("Show Developer Sections", isOn: $model.showsDeveloperSections)
                    .disabled(model.foundAllDeveloperSections)
                Divider()
            }
        }

        MenuBarExtra(isInserted: $menuBar.isShown) {
            MenuBarPanel().environment(model).tint(.accent)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(model).tint(.accent)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationWillFinishLaunching(_ notification: Notification) {
        model.menuBar.listenForNotifications()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menuBar = model.menuBar!
        if menuBar.startsHidden() {
            for window in NSApp.windows where window.canBecomeMain { window.close() }
            menuBar.updateDockIcon()
        }
        menuBar.start()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            // It still counts as open until it has closed.
            Task { @MainActor in menuBar.updateDockIcon() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !model.menuBar.isShown }
}

enum Section: String, CaseIterable, Identifiable {
    case cleanup, projects, worktrees, largeFiles, apps, growth

    var id: Self { self }

    var title: String {
        switch self {
        case .cleanup: "Clean Up"
        case .projects: "Projects"
        case .worktrees: "Worktrees"
        case .largeFiles: "Large Files"
        case .apps: "Apps"
        case .growth: "What Grew"
        }
    }

    /// Fixed, so it stays the same when other sections are hidden.
    var shortcut: Character {
        switch self {
        case .cleanup: "1"
        case .projects: "2"
        case .worktrees: "3"
        case .largeFiles: "4"
        case .apps: "5"
        case .growth: "6"
        }
    }

    var symbol: String {
        switch self {
        case .cleanup: "sparkles"
        case .projects: "hammer"
        case .worktrees: "arrow.triangle.branch"
        case .largeFiles: "doc"
        case .apps: "square.grid.2x2"
        case .growth: "chart.line.uptrend.xyaxis"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(model.sections, selection: $model.section) { section in
                Label(section.title, systemImage: section.symbol).listItemTint(.monochrome)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) { SidebarDisk() }
        } detail: {
            switch model.section {
            case .cleanup, nil: CleanupView()
            case .projects: ProjectsView()
            case .worktrees: WorktreesView()
            case .largeFiles: LargeFilesView()
            case .apps: AppsView()
            case .growth: GrowthView()
            }
        }
        .sheet(item: $model.report) { ReportSheet(report: $0) }
        .overlay { if let removal = model.removal { RemovalOverlay(removal: removal) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshStatus()
            Task { await model.lookForCode() }
        }
        .task { await model.lookForCode() }
        .onAppear { model.menuBar.openWindow = { openWindow(id: "main") } }
    }
}
