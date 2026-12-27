import SpacrKit
import SwiftUI

struct WorktreesView: View {
    @Environment(AppModel.self) private var model
    @State private var isConfirming = false
    @State private var isAddingFolder = false

    var body: some View {
        let worktrees = model.worktrees
        Group {
            switch worktrees.phase {
            case .idle:
                StartView(
                    symbol: "arrow.triangle.branch", title: "Remove old worktrees",
                    message: model.projects.folders.isEmpty
                        ? "Add the folder where you keep your code. Spacr finds the Git worktrees of your repositories."
                        : "Coding agents leave a full checkout behind for every task. Spacr finds them and leaves alone any with work that isn't committed.",
                    action: model.projects.folders.isEmpty ? "Add Folder…" : "Scan"
                ) {
                    if model.projects.folders.isEmpty { isAddingFolder = true } else { scan() }
                }
            case .checking where worktrees.worktrees.isEmpty:
                BusyView(message: "Looking for worktrees…")
            case .done where worktrees.worktrees.isEmpty:
                ContentUnavailableView("No worktrees", systemImage: "checkmark", description: Text("The repositories in your code folders have no extra worktrees."))
            default:
                list
            }
        }
        .navigationTitle("Worktrees")
        .toolbar {
            FoldersMenu(isAddingFolder: $isAddingFolder).disabled(worktrees.phase == .checking)
            if worktrees.phase == .checking || worktrees.phase == .measuring {
                Button("Stop", systemImage: "stop.fill") { worktrees.stop() }.help("Stop and keep what was found")
            } else if worktrees.phase == .done {
                Button("Scan Again", systemImage: "arrow.clockwise", action: scan).keyboardShortcut("r")
            }
        }
        .addsCodeFolder(isPresented: $isAddingFolder, then: scan)
        .confirmationDialog(
            "Remove \(worktrees.selected.count.counted("worktree"))?", isPresented: $isConfirming
        ) {
            Button("Delete", role: .destructive) { remove(.delete) }
            Button("Move to Trash") { remove(.trash) }
        } message: {
            Text(confirmation)
        }
    }

    private var list: some View {
        @Bindable var worktrees = model.worktrees
        return StreamingList {
            ForEach(worktrees.removable) { worktree in
                WorktreeRow(
                    worktree: worktree, home: model.home, isMeasuring: worktrees.phase == .measuring,
                    isSelected: Binding(
                        get: { worktrees.selection.contains(worktree.id) },
                        set: { if $0 { worktrees.selection.insert(worktree.id) } else { worktrees.selection.remove(worktree.id) } }))
            }
            if !worktrees.kept.isEmpty {
                Text("Spacr leaves these alone").font(.headline).foregroundStyle(.secondary)
                    .padding(.top, 24).padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(worktrees.kept) { KeptRow(worktree: $0, home: model.home) }
            }
        }
        .disabled(worktrees.phase == .checking)
        .safeAreaInset(edge: .bottom, spacing: 0) { bar }
    }

    @ViewBuilder private var bar: some View {
        @Bindable var worktrees = model.worktrees
        if worktrees.phase == .checking {
            ActionBar(
                title: "\(worktrees.worktrees.count) of \(worktrees.total) checked",
                subtitle: "Looking for work that isn't committed."
            ) {
                ProgressView().controlSize(.small)
                Button("Stop") { worktrees.stop() }
            }
        } else {
            let shown = worktrees.selection.isEmpty ? worktrees.removable : worktrees.selected
            ActionBar(title: title(for: shown), subtitle: "Branches and commits stay in the repository.") {
                if worktrees.selection.isEmpty {
                    Menu("Select Unused") {
                        ForEach([14, 30, 60], id: \.self) { days in
                            let unused = worktrees.unused(days: days)
                            Button("For \(days) Days or More (\(unused.count))") { worktrees.selection = Set(unused.map(\.id)) }
                                .disabled(unused.isEmpty)
                        }
                    }
                    .fixedSize()
                } else {
                    Button("Deselect All") { worktrees.selection = [] }
                }
                Button("Remove…") { isConfirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(worktrees.selection.isEmpty)
            }
        }
    }

    private func title(for shown: [Worktree]) -> String {
        let count = shown.count.counted("worktree") + (model.worktrees.selection.isEmpty ? "" : " selected")
        let measured = shown.compactMap(\.size)
        guard !measured.isEmpty else { return count }
        let bytes = measured.reduce(0) { $0 + $1.reclaimable }.bytes
        return "\(count), \(measured.count < shown.count ? "at least " : "")\(bytes)"
    }

    private var confirmation: String {
        let selected = model.worktrees.selected
        let withFiles = selected.filter { !$0.ignoredFiles.isEmpty }
        var text = "Branches and commits stay in the repository."
        if !withFiles.isEmpty {
            let example = withFiles[0].ignoredFiles[0]
            let who = selected.count == 1 ? "This one has" : withFiles.count == 1 ? "1 of them has" : "\(withFiles.count) of them have"
            text += "\n\n\(who) files Git ignores, such as \(example), that differ from your main checkout. Delete removes them for good."
        }
        return text + "\n\nMove to Trash keeps everything until you empty it, but frees no space until then."
    }

    private func scan() { Task { await model.worktrees.scan(model.projects.folders) } }

    private func remove(_ mode: Remover.Mode) {
        let items = model.worktrees.selected.map(\.item)
        Task {
            await model.worktrees.stopMeasuring()
            await model.remove(items, mode: mode)
            await model.worktrees.measureMissing()
        }
    }
}

private struct WorktreeRow: View {
    var worktree: Worktree
    var home: URL
    var isMeasuring: Bool
    @Binding var isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Toggle(worktree.name, isOn: $isSelected).labelsHidden().toggleStyle(.checkbox)
            WorktreeLabel(worktree: worktree, home: home, note: ignoredFiles)
            Spacer(minLength: 20)
            VStack(alignment: .trailing, spacing: 2) {
                if let size = worktree.size {
                    Text(size.reclaimable.bytes).font(.headline).monospacedDigit()
                } else {
                    Text(isMeasuring ? "Measuring…" : "Not measured").foregroundStyle(.secondary)
                }
                Text(worktree.lastUsed.map { "used \($0.ago)" } ?? "").font(.callout).foregroundStyle(.secondary)
            }
        }
        .streamingRow()
        .help(worktree.ignoredFiles.isEmpty ? "" : "Not in Git:\n" + worktree.ignoredFiles.prefix(20).joined(separator: "\n"))
        .contextMenu { Button("Show in Finder") { showInFinder([worktree.url]) } }
    }

    private var ignoredFiles: String? {
        let files = worktree.ignoredFiles
        guard !files.isEmpty else { return nil }
        let more = files.count - 2
        return "Not in Git: " + files.prefix(2).joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }
}

private struct KeptRow: View {
    var worktree: Worktree
    var home: URL

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 16)
            WorktreeLabel(worktree: worktree, home: home, note: worktree.blocker?.errorDescription)
            Spacer(minLength: 20)
            Text(worktree.lastUsed.map { "used \($0.ago)" } ?? "").font(.callout).foregroundStyle(.secondary)
        }
        .streamingRow()
        .contextMenu { Button("Show in Finder") { showInFinder([worktree.url]) } }
    }
}

private struct WorktreeLabel: View {
    var worktree: Worktree
    var home: URL
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(worktree.name).font(.headline).lineLimit(1).truncationMode(.middle)
            Text(place).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if let note { Text(note).font(.callout).lineLimit(1).truncationMode(.middle) }
        }
    }

    private var place: String {
        let folder = worktree.url.deletingLastPathComponent().abbreviated(home: home)
        guard let branch = worktree.branch, branch != worktree.name else { return folder }
        return "\(branch) · \(folder)"
    }
}
