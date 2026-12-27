import SpacrKit
import SwiftUI

struct CleanupView: View {
    @Environment(AppModel.self) private var model
    @State private var expanded: Set<CleanupGroup.Kind> = []
    @State private var isConfirming = false

    var body: some View {
        let cleanup = model.cleanup
        VStack(spacing: 0) {
            header
            Divider()
            switch cleanup.phase {
            case .idle:
                StartView(
                    symbol: "sparkles", title: "See what you can clear out",
                    message: "Spacr looks for caches, logs, old downloads and simulators. Nothing is removed until you say so.",
                    action: "Scan") { Task { await cleanup.scan() } }
            case .scanning:
                scanning
            case .done where cleanup.groups.isEmpty:
                ContentUnavailableView("Nothing to clean up", systemImage: "checkmark", description: Text("Try \(model.sections.contains(.projects) ? "Projects or " : "")Large Files for more space."))
                    .frame(maxHeight: .infinity)
            case .done:
                list
            }
        }
        .navigationTitle("Clean Up")
        .toolbar {
            if cleanup.phase == .done {
                Button("Scan Again", systemImage: "arrow.clockwise") { Task { await cleanup.scan() } }
                    .keyboardShortcut("r")
            }
        }
        .sheet(isPresented: $isConfirming) { ConfirmSheet(items: cleanup.selectedItems) }
    }

    @ViewBuilder private var header: some View {
        if let disk = model.disk {
            let selected = model.cleanup.selectedItems.totalReclaimable
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(disk.free.bytes).font(.system(size: 44, weight: .semibold)).monospacedDigit()
                    Text("free of \(disk.total.bytes)").font(.title3).foregroundStyle(.secondary)
                    Spacer()
                    if selected > 0 {
                        Text("\((disk.free + selected).bytes) after cleaning")
                            .font(.title3.weight(.medium)).foregroundStyle(.accent)
                            .monospacedDigit().contentTransition(.numericText())
                    }
                }
                DiskBar(disk: disk, reclaimable: selected)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
    }

    private var scanning: some View {
        let progress = model.cleanup.progress
        return VStack(spacing: 12) {
            ProgressView(value: progress?.fraction ?? 0).frame(width: 260)
            Text("\((progress?.bytesFound ?? 0).bytes) found so far").foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        @Bindable var cleanup = model.cleanup
        return List {
            if !model.hasFullDiskAccess { accessHint }
            ForEach(cleanup.groups) { group in
                GroupRow(group: group, isExpanded: expanded.contains(group.kind), selection: $cleanup.selection) {
                    withAnimation(.snappy(duration: 0.2)) { expanded.formSymmetricDifference([group.kind]) }
                }
                if expanded.contains(group.kind) {
                    ForEach(group.items) { item in
                        ItemRow(item: item, isSelected: Binding(
                            get: { cleanup.selection.contains(item.id) },
                            set: { if $0 { cleanup.selection.insert(item.id) } else { cleanup.selection.remove(item.id) } }))
                        .padding(.leading, 32)
                    }
                }
            }
        }
        .listStyle(.inset)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let items = cleanup.selectedItems
            ActionBar(
                title: items.isEmpty ? "Nothing selected" : "\(items.totalReclaimable.bytes) selected",
                subtitle: "Spacr only preselects what comes back by itself or is safe to lose."
            ) {
                Button("Clean Up…") { isConfirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(items.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var accessHint: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock").foregroundStyle(.secondary)
            Text("The Trash and iPhone backups are missing here until you give Spacr Full Disk Access.")
            Spacer()
            Button("Open Settings…") { model.openFullDiskAccessSettings() }
        }
        .padding(.vertical, 6)
    }
}

private struct GroupRow: View {
    var group: CleanupGroup
    var isExpanded: Bool
    @Binding var selection: Set<String>
    var toggle: () -> Void

    var body: some View {
        let ids = group.items.map(\.id)
        let selected = group.items.filter { selection.contains($0.id) }
        HStack(spacing: 12) {
            Button(isExpanded ? "Hide items" : "Show items", systemImage: "chevron.right", action: toggle)
                .labelStyle(.iconOnly).buttonStyle(.plain).font(.caption.bold()).foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 10)
            // A list of bindings gives the checkbox its mixed state.
            Toggle(sources: ids.map(binding), isOn: \.self) { Text(group.kind.title) }
                .labelsHidden()
            Image(systemName: group.kind.symbol).font(.title3).frame(width: 26).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.kind.title).font(.headline)
                Text(group.kind.explanation).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(group.items.totalReclaimable.bytes).font(.headline).monospacedDigit()
                if !selected.isEmpty, selected.count < group.items.count {
                    Text("\(selected.totalReclaimable.bytes) selected").font(.callout).foregroundStyle(.accent).monospacedDigit()
                }
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 8)
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { selection.contains(id) },
            set: { if $0 { selection.insert(id) } else { selection.remove(id) } })
    }
}

struct ItemRow: View {
    var item: ReclaimableItem
    @Binding var isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle(item.name, isOn: $isSelected).labelsHidden().toggleStyle(.checkbox)
            ItemIcon(item: item)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(item.size.reclaimable.bytes).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .help(item.url?.abbreviated() ?? item.name)
        .contextMenu {
            if let url = item.url { Button("Show in Finder") { showInFinder([url]) } }
        }
    }

    private var subtitle: String {
        [item.detail, item.note, item.date.map { "\($0.ago)" }].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The last stop before anything is removed.
private struct ConfirmSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var items: [ReclaimableItem]

    var body: some View {
        let personal = items.filter(\.isPersonal)
        let deletable = items.filter { !$0.isPersonal }
        let onlyDelete = items.filter { !$0.canBeTrashed }
        let targets = items.map(\.target)
        VStack(alignment: .leading, spacing: 18) {
            Text("Clean up \(items.totalReclaimable.bytes)?").font(.title2.bold())
            VStack(alignment: .leading, spacing: 10) {
                if !deletable.isEmpty {
                    Label("\(deletable.count.counted("item")), \(deletable.totalReclaimable.bytes), will be deleted for good.", systemImage: "xmark.bin")
                }
                if !personal.isEmpty {
                    Label("\(personal.count.counted("personal file")), \(personal.totalReclaimable.bytes), will go to the Trash.", systemImage: "trash")
                }
                if targets.contains(where: { if case .simulator = $0 { true } else { false } }) {
                    Label("This includes simulators with their apps and data.", systemImage: "iphone")
                }
                if targets.contains(where: { if case .simulatorRuntime = $0 { true } else { false } }) {
                    Label("Simulators won't start without their system version. You can download it again in Xcode.", systemImage: "arrow.down.circle")
                }
                if targets.contains(where: { if case .pnpmStore = $0 { true } else { false } }) {
                    Label("pnpm cleans its own store. Let running installs finish first.", systemImage: "shippingbox")
                }
                if targets.contains(where: { if case .trash = $0 { true } else { false } }) {
                    Label("This empties your Trash.", systemImage: "exclamationmark.triangle")
                }
            }
            if deletable.count > onlyDelete.count {
                Text(onlyDelete.isEmpty
                    ? "Not sure? Move everything to the Trash instead, and empty it once your apps have run fine for a few days."
                    : "Not sure? Move things to the Trash instead. What can only be deleted is left alone then.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if deletable.count > onlyDelete.count {
                    Button("Move to Trash") { run(items.filter(\.canBeTrashed), .trash) }
                }
                if deletable.isEmpty {
                    Button("Move to Trash") { run(items, .trash) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    // No Return key here: deleting for good should take a deliberate click.
                    Button("Delete", role: .destructive) { run(items, .delete) }.buttonStyle(.borderedProminent)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 460)
    }

    private func run(_ items: [ReclaimableItem], _ mode: Remover.Mode) {
        dismiss()
        Task { await model.remove(items, mode: mode) }
    }
}

extension CleanupGroup.Kind {
    var title: String {
        switch self {
        case .appCaches: "App caches"
        case .developer: "Developer tools"
        case .simulators: "Simulators"
        case .logs: "Logs"
        case .downloads: "Downloads"
        case .backups: "iPhone and iPad backups"
        case .trash: "Trash"
        }
    }

    var explanation: String {
        switch self {
        case .appCaches: "Apps create these again when they need them"
        case .developer: "Package downloads and build data"
        case .simulators: "Simulators with their data, and the system versions they run"
        case .logs: "Records apps keep for troubleshooting"
        case .downloads: "Installers, and files older than 90 days"
        case .backups: "Local device backups"
        case .trash: "Files you already threw away"
        }
    }

    var symbol: String {
        switch self {
        case .appCaches: "square.stack.3d.up"
        case .developer: "hammer"
        case .simulators: "iphone"
        case .logs: "text.alignleft"
        case .downloads: "arrow.down.circle"
        case .backups: "externaldrive"
        case .trash: "trash"
        }
    }
}
