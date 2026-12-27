import SpacrKit
import SwiftUI

struct AppsView: View {
    enum Order: String, CaseIterable { case size = "Size", lastOpened = "Last opened", name = "Name" }

    @Environment(AppModel.self) private var model
    @State private var order = Order.size
    @State private var search = ""
    @State private var uninstalling: InstalledApp?

    var body: some View {
        let apps = model.apps
        Group {
            switch apps.phase {
            case .idle:
                StartView(
                    symbol: "square.grid.2x2", title: "Remove apps completely",
                    message: "Spacr finds the settings, caches and other files an app leaves behind when you drag it to the Trash.",
                    action: "List Apps") { Task { await apps.scan() } }
            case .scanning:
                BusyView(message: "Looking at your apps…")
            case .done:
                List(visible) { app in
                    AppRow(app: app) { uninstalling = app }
                }
                .listStyle(.inset)
                .searchable(text: $search, prompt: "Search apps")
                .overlay { if visible.isEmpty { ContentUnavailableView.search(text: search) } }
            }
        }
        .navigationTitle("Apps")
        .toolbar {
            if apps.phase == .done {
                Picker("Sort by", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue) } }
                Button("Scan Again", systemImage: "arrow.clockwise") { Task { await apps.scan() } }.keyboardShortcut("r")
            }
        }
        .sheet(item: $uninstalling) { UninstallSheet(app: $0) }
    }

    private var visible: [InstalledApp] {
        let matches = model.apps.apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        return switch order {
        case .size: matches
        case .lastOpened: matches.sorted { ($0.lastOpened ?? .distantPast) < ($1.lastOpened ?? .distantPast) }
        case .name: matches.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

private struct AppRow: View {
    var app: InstalledApp
    var uninstall: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline)
                Text(app.lastOpened.map { "Opened \($0.ago)" } ?? "No record of it being opened")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text(app.size.allocated.bytes).monospacedDigit().foregroundStyle(.secondary)
            Button("Uninstall…", action: uninstall)
        }
        .padding(.vertical, 4)
        .contextMenu { Button("Show in Finder") { showInFinder([app.url]) } }
    }
}

private struct UninstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var app: InstalledApp
    @State private var leftovers: [ReclaimableItem]?
    @State private var selection: Set<String> = []
    @State private var isRunning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Uninstall \(app.name)?").font(.title2.bold())
                    Text("Everything goes to the Trash, so you can still change your mind.").foregroundStyle(.secondary)
                }
            }
            if isRunning {
                HStack {
                    Label("\(app.name) is open. Quit it first.", systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button("Quit \(app.name)") {
                        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).forEach { $0.terminate() }
                    }
                }
            }
            if let leftovers {
                List {
                    row(name: "\(app.name).app", detail: app.version.map { "Version \($0)" } ?? "", size: app.size.allocated)
                    ForEach(leftovers) { item in
                        ItemRow(item: item, isSelected: Binding(
                            get: { selection.contains(item.id) },
                            set: { if $0 { selection.insert(item.id) } else { selection.remove(item.id) } }))
                    }
                }
                .listStyle(.bordered)
                .frame(height: 260)
            } else {
                BusyView(message: "Looking for leftover files…").frame(height: 260)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Move to Trash") {
                    let items = [appItem] + (leftovers ?? []).filter { selection.contains($0.id) }
                    dismiss()
                    Task { await model.remove(items, mode: .trash) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(leftovers == nil || isRunning)
            }
        }
        .padding(24)
        .frame(width: 560)
        .task {
            let found = await model.apps.leftovers(of: app)
            selection = Set(found.filter { $0.advice == .safe }.map(\.id))
            leftovers = found
        }
        .task {
            while !Task.isCancelled {
                isRunning = model.apps.isRunning(app)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var appItem: ReclaimableItem {
        ReclaimableItem(target: .path(app.url), name: app.name, advice: .review, isPersonal: true, size: app.size)
    }

    private func row(name: String, detail: String, size: Int64) -> some View {
        HStack(spacing: 10) {
            Toggle(name, isOn: .constant(true)).labelsHidden().toggleStyle(.checkbox).disabled(true)
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text(size.bytes).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
