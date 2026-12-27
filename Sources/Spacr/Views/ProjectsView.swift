import SpacrKit
import SwiftUI

struct ProjectsView: View {
    @Environment(AppModel.self) private var model
    @State private var isConfirming = false
    @State private var isAddingFolder = false
    private static let inactiveDays = 30

    var body: some View {
        @Bindable var projects = model.projects
        Group {
            switch projects.phase {
            case .idle:
                StartView(
                    symbol: "hammer", title: "Clear out old projects",
                    message: projects.folders.isEmpty
                        ? "Add the folder where you keep your code. Spacr finds dependencies and build output you can generate again."
                        : "Spacr finds dependencies and build output you can generate again, like node_modules. Your code is never touched.",
                    action: projects.folders.isEmpty ? "Add Folder…" : "Scan"
                ) {
                    if projects.folders.isEmpty { isAddingFolder = true } else { Task { await projects.scan() } }
                }
            case .scanning where projects.projects.isEmpty:
                BusyView(message: "Looking through your projects…")
            case .done where projects.projects.isEmpty:
                ContentUnavailableView("Nothing to clear out", systemImage: "checkmark", description: Text("No dependencies or build output found in your project folders."))
            default:
                list
            }
        }
        .navigationTitle("Projects")
        .toolbar {
            FoldersMenu(isAddingFolder: $isAddingFolder)
            .disabled(projects.phase == .scanning)
            if projects.phase == .scanning {
                Button("Stop", systemImage: "stop.fill") { projects.stop() }.help("Stop and keep what was found")
            } else if projects.phase == .done {
                Button("Scan Again", systemImage: "arrow.clockwise") { Task { await projects.scan() } }.keyboardShortcut("r")
            }
        }
        .addsCodeFolder(isPresented: $isAddingFolder) { Task { await projects.scan() } }
        .confirmationDialog(
            "Delete \(projects.selectedItems.totalReclaimable.bytes) of dependencies and build output?", isPresented: $isConfirming
        ) {
            Button("Delete", role: .destructive) { run(.delete) }
            Button("Move to Trash") { run(.trash) }
        } message: {
            Text("Your code stays. You'll need to install or build again before you can run \(projects.selection.count == 1 ? "this project" : "these \(projects.selection.count) projects").")
        }
    }

    private var list: some View {
        @Bindable var projects = model.projects
        let isScanning = projects.phase == .scanning
        return StreamingList {
            ForEach(projects.projects) { project in
                ProjectRow(project: project, home: model.home, isSelected: Binding(
                    get: { projects.selection.contains(project.id) },
                    set: { if $0 { projects.selection.insert(project.id) } else { projects.selection.remove(project.id) } }))
            }
        }
        .disabled(isScanning)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let found = projects.projects.reduce(0) { $0 + $1.reclaimable }
            let inactive = projects.inactive(days: Self.inactiveDays)
            if isScanning {
                ActionBar(
                    title: "\(found.bytes) found so far",
                    subtitle: "\(projects.projects.count.counted("project")). You can stop any time and keep these."
                ) {
                    ProgressView().controlSize(.small)
                    Button("Stop") { projects.stop() }
                }
            } else {
                ActionBar(
                    title: projects.selection.isEmpty
                        ? "\(found.bytes) in \(projects.projects.count.counted("project"))"
                        : "\(projects.selectedItems.totalReclaimable.bytes) selected",
                    subtitle: "Sizes leave out data that is shared with other copies."
                ) {
                    if projects.selection.isEmpty {
                        Button("Select Inactive (\(inactive.count))") { projects.selection = Set(inactive.map(\.id)) }
                            .disabled(inactive.isEmpty)
                            .help("Projects without changes in the last \(Self.inactiveDays) days")
                    } else {
                        Button("Deselect All") { projects.selection = [] }
                    }
                    Button("Clean Up…") { isConfirming = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(projects.selection.isEmpty)
                }
            }
        }
    }

    private func run(_ mode: Remover.Mode) {
        let items = model.projects.selectedItems
        Task { await model.remove(items, mode: mode) }
    }
}

private struct ProjectRow: View {
    var project: Project
    var home: URL
    @Binding var isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Toggle(project.name, isOn: $isSelected).labelsHidden().toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(project.url.deletingLastPathComponent().abbreviated(home: home))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 20)
            VStack(alignment: .trailing, spacing: 2) {
                Text(project.reclaimable.bytes).font(.headline).monospacedDigit()
                Text(details).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .streamingRow()
        .contextMenu { Button("Show in Finder") { showInFinder([project.url]) } }
    }

    private var details: String {
        ([project.artifactKinds.joined(separator: ", ")] + (project.lastWorkedOn.map { ["edited \($0.ago)"] } ?? []))
            .joined(separator: " · ")
    }
}
