import SpacrKit
import SwiftUI

extension ShapeStyle where Self == Color {
    /// Spacr's one colour: it always means "space you can get back".
    static var accent: Color { Color(red: 0.93, green: 0.38, blue: 0.11) }
}

extension Int64 {
    var bytes: String { formatted(.byteCount(style: .file)) }
}

extension Int {
    /// "1 project", "3 projects"
    func counted(_ noun: String) -> String { "\(formatted()) \(noun)\(self == 1 ? "" : "s")" }
}

extension Date {
    var ago: String { formatted(.relative(presentation: .named)) }
}

/// The disk as one bar: used, what can be freed, and free space. The part that can be freed is
/// striped and sits right next to the free space it is about to become.
struct DiskBar: View {
    var disk: DiskSpace
    var reclaimable: Int64 = 0
    var height: CGFloat = 22

    var body: some View {
        let total = max(1, CGFloat(disk.total))
        GeometryReader { proxy in
            let width = proxy.size.width
            let used = width * CGFloat(disk.used) / total
            // Even a small selection stays visible on a large disk.
            let striped = reclaimable > 0 ? min(used, max(6, width * CGFloat(reclaimable) / total)) : 0
            HStack(spacing: 0) {
                Rectangle().fill(.primary.opacity(0.75)).frame(width: used - striped)
                Stripes().frame(width: striped)
                Rectangle().fill(.primary.opacity(0.08))
            }
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: height / 4))
        .animation(.snappy, value: reclaimable)
        .animation(.snappy, value: disk)
        .accessibilityElement()
        .accessibilityLabel("Disk")
        .accessibilityValue("\(disk.free.bytes) free of \(disk.total.bytes), \(reclaimable.bytes) selected to free")
    }
}

private struct Stripes: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.accent.opacity(0.35)))
            var lines = Path()
            for x in stride(from: -size.height, through: size.width, by: 7) {
                lines.move(to: CGPoint(x: x, y: size.height))
                lines.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            context.stroke(lines, with: .color(.accent), lineWidth: 3)
        }
    }
}

struct SidebarDisk: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let disk = model.disk {
            VStack(alignment: .leading, spacing: 6) {
                DiskBar(disk: disk, height: 6)
                Text("\(disk.free.bytes) free").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(16)
        }
    }
}

/// Shown before the first scan of a section.
struct StartView: View {
    var symbol: String
    var title: String
    var message: String
    var action: String
    var start: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message).frame(maxWidth: 380)
        } actions: {
            Button(action, action: start)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct BusyView: View {
    var message: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(message).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A list for results that arrive while a scan runs. `List` remembers wrong row heights when rows
/// are inserted one after another, and cuts them off.
struct StreamingList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
        }
    }
}

extension View {
    /// Spacing and separator for a row in a `StreamingList`.
    func streamingRow() -> some View {
        padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .overlay(alignment: .bottom) { Divider().padding(.leading, 28) }
    }
}

/// The bar at the bottom of a section: what is selected, and what to do with it.
struct ActionBar<Actions: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).monospacedDigit().contentTransition(.numericText())
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            actions
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct ItemIcon: View {
    var item: ReclaimableItem
    var size: CGFloat = 20

    var body: some View {
        switch item.target {
        case .simulator: symbol("iphone")
        case .simulatorRuntime: symbol("internaldrive")
        case .pnpmStore: symbol("shippingbox")
        default: Image(nsImage: image).resizable().frame(width: size, height: size)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).foregroundStyle(.secondary).frame(width: size)
    }

    private var image: NSImage {
        if let id = item.bundleID, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return NSWorkspace.shared.icon(forFile: app.plainPath)
        }
        return NSWorkspace.shared.icon(forFile: item.url?.plainPath ?? "/")
    }
}

func showInFinder(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }

struct RemovalOverlay: View {
    @Environment(AppModel.self) private var model
    var removal: AppModel.Removal

    var body: some View {
        let total = removal.names.count
        ZStack {
            Rectangle().fill(.black.opacity(0.2)).ignoresSafeArea().contentShape(.rect)
            VStack(alignment: .leading, spacing: 10) {
                Text("Cleaning up…").font(.headline)
                ProgressView(value: Double(removal.finished), total: Double(max(1, total)))
                Text(removal.finished < total ? removal.names[removal.finished] : "Finishing")
                    .lineLimit(1).truncationMode(.middle)
                HStack {
                    Text("\(removal.finished) of \(total) done").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    if total > 1 {
                        Button(removal.isStopping ? "Stopping…" : "Stop") { model.stopRemoval() }
                            .disabled(removal.isStopping)
                            .help("Finishes the current item and leaves the rest")
                    }
                }
            }
            .frame(width: 300)
            .padding(24)
            .glassEffect(in: .rect(cornerRadius: 20))
        }
    }
}

/// The code folders that both Projects and Worktrees look through.
struct FoldersMenu: View {
    @Environment(AppModel.self) private var model
    @Binding var isAddingFolder: Bool

    var body: some View {
        Menu("Folders", systemImage: "folder") {
            ForEach(model.projects.folders, id: \.self) { folder in
                Menu(folder.abbreviated(home: model.home)) {
                    Button("Show in Finder") { showInFinder([folder]) }
                    Button("Stop Scanning This Folder") { model.projects.removeFolder(folder) }
                }
            }
            Divider()
            Button("Add Folder…") { isAddingFolder = true }
        }
    }
}

extension View {
    /// Asks for a code folder and runs `scan` once it is added.
    func addsCodeFolder(isPresented: Binding<Bool>, then scan: @escaping () -> Void) -> some View {
        modifier(AddFolder(isPresented: isPresented, scan: scan))
    }
}

private struct AddFolder: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool
    @State private var isOutsideHome = false
    var scan: () -> Void

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.folder]) { result in
                guard case .success(let folder) = result else { return }
                guard model.projects.add(folder) else { return isOutsideHome = true }
                scan()
                Task { await model.lookForCode() }
            }
            .alert("That folder is outside your home folder", isPresented: $isOutsideHome) {} message: {
                Text("To be safe, Spacr only removes things inside your home folder.")
            }
    }
}

struct ReportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var offersMenuBar = false
    var report: AppModel.Report

    var body: some View {
        let result = report.result
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(headline).font(.title2.bold())
                if !result.trashed.isEmpty {
                    Text("\(result.trashed.count.counted("item")) moved to the Trash (\(result.trashed.totalReclaimable.bytes)). You get that space back once you empty it.")
                        .foregroundStyle(.secondary)
                }
                if let disk = model.disk {
                    Text("\(disk.free.bytes) free now.").foregroundStyle(.secondary)
                }
            }
            if !result.failures.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(result.failures.count.counted("item")) could not be removed").font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(result.failures) { failure in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(failure.name).lineLimit(1).truncationMode(.middle)
                                    Text(failure.reason).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                    if !model.hasFullDiskAccess, result.failures.contains(where: \.isPermission) {
                        Button("Give Spacr Full Disk Access…") { model.openFullDiskAccessSettings() }.buttonStyle(.link)
                    }
                }
            }
            if offersMenuBar { MenuBarOffer() }
            HStack {
                if !result.trashed.isEmpty {
                    Button("Open Trash") { NSWorkspace.shared.open(model.home.appending(path: ".Trash")) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 420)
        .onAppear {
            guard !result.removedIDs.isEmpty, !model.menuBar.isShown, !model.menuBar.wasOffered else { return }
            offersMenuBar = true
            model.menuBar.markAsOffered()
        }
    }

    private var headline: String {
        let result = report.result
        if !result.deleted.isEmpty {
            // Worktrees can be removed before they are measured.
            let freed = result.deleted.totalReclaimable
            return freed > 0 ? "\(freed.bytes) freed" : "\(result.deleted.count.counted("item")) removed"
        }
        return result.trashed.isEmpty ? "Nothing was removed" : "Moved to the Trash"
    }
}
