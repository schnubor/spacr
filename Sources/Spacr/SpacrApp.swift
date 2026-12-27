import SpacrKit
import SwiftUI

@main
struct SpacrApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Spacr", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 540)
                .tint(.accent)
        }
        .defaultSize(width: 980, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .toolbar) {
                ForEach(Array(Section.allCases.enumerated()), id: \.element) { index, section in
                    Button(section.title) { model.section = section }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
                Divider()
            }
        }
    }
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

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Section.allCases, selection: $model.section) { section in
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
        }
    }
}
