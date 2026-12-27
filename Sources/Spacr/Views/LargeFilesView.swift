import QuickLook
import SpacrKit
import SwiftUI

struct LargeFilesView: View {
    @Environment(AppModel.self) private var model
    @State private var sortOrder = [KeyPathComparator(\ReclaimableItem.size.allocated, order: .reverse)]
    @State private var preview: URL?

    var body: some View {
        let files = model.largeFiles
        Group {
            switch files.phase {
            case .idle:
                StartView(
                    symbol: "doc", title: "Find your biggest files",
                    message: "Spacr lists files over 100 MB in your own folders. Photo libraries and other app data are left out.",
                    action: "Scan") { Task { await files.scan() } }
            case .scanning:
                BusyView(message: "Looking for large files…")
            case .done where files.files.isEmpty:
                ContentUnavailableView("No large files", systemImage: "checkmark", description: Text("Nothing over 100 MB in your folders."))
            case .done:
                table
            }
        }
        .navigationTitle("Large Files")
        .toolbar {
            if files.phase == .done {
                Button("Scan Again", systemImage: "arrow.clockwise") { Task { await files.scan() } }.keyboardShortcut("r")
            }
        }
        .quickLookPreview($preview)
    }

    private var table: some View {
        @Bindable var files = model.largeFiles
        return Table(files.files.sorted(using: sortOrder), selection: $files.selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { item in
                HStack(spacing: 8) {
                    ItemIcon(item: item, size: 18)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    if let note = item.note {
                        Image(systemName: "link").foregroundStyle(.secondary).help(note).accessibilityLabel(note)
                    }
                }
            }
            .width(min: 180, ideal: 300)
            TableColumn("Folder", value: \.detail) { Text($0.detail).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                .width(min: 120, ideal: 220)
            TableColumn("Changed", value: \.dateOrPast) { Text($0.date?.ago ?? "").foregroundStyle(.secondary) }
                .width(min: 90, ideal: 110)
            TableColumn("Size", value: \.size.allocated) { Text($0.size.allocated.bytes).monospacedDigit() }
                .width(min: 70, ideal: 80)
                .alignment(.trailing)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            let urls = files.files.filter { ids.contains($0.id) }.compactMap(\.url)
            if !urls.isEmpty {
                Button("Show in Finder") { showInFinder(urls) }
                Button("Quick Look") { preview = urls.first }
            }
        } primaryAction: { ids in
            preview = files.files.first { ids.contains($0.id) }?.url
        }
        .onKeyPress(.space) {
            preview = files.selectedItems.first?.url
            return .handled
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let items = files.selectedItems
            ActionBar(
                title: items.isEmpty
                    ? "\(files.files.totalReclaimable.bytes) in \(files.files.count.counted("file"))"
                    : "\(items.totalReclaimable.bytes) selected",
                subtitle: "Press Space to look inside a file."
            ) {
                Button("Show in Finder") { showInFinder(items.compactMap(\.url)) }.disabled(items.isEmpty)
                Button("Move to Trash") { Task { await model.remove(items, mode: .trash) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(items.isEmpty)
            }
        }
    }
}

extension ReclaimableItem {
    fileprivate var dateOrPast: Date { date ?? .distantPast }
}
