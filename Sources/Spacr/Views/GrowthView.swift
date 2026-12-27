import SpacrKit
import SwiftUI

struct GrowthView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var growth = model.growth
        Group {
            if let result = growth.result {
                list(result)
            } else if growth.isScanning {
                scanning
            } else if let saved = growth.dates.first {
                StartView(
                    symbol: "clock", title: "Spacr remembers your disk",
                    message: "Last scan: \(saved.formatted(date: .abbreviated, time: .shortened)). Scan again in a few days, or whenever your disk fills up, to see what grew.",
                    action: "Scan Again", start: scan)
            } else {
                StartView(
                    symbol: "chart.line.uptrend.xyaxis", title: "See what fills up your disk",
                    message: "Spacr notes how big your folders are. The next time you scan, it shows which ones grew. A scan can take a few minutes.",
                    action: "Scan", start: scan)
            }
        }
        .navigationTitle("What Grew")
        .toolbar {
            if growth.isScanning {
                Button("Stop", systemImage: "stop.fill") { growth.stop() }.help("Stop without saving this scan")
            } else if !growth.dates.isEmpty {
                Button("Scan Again", systemImage: "arrow.clockwise", action: scan).keyboardShortcut("r")
            }
        }
        .task { await growth.load() }
        .alert("The scan could not be saved", isPresented: $growth.failedToSave) {} message: {
            Text("Check that your disk is not completely full, and try again.")
        }
    }

    private func scan() {
        Task {
            await model.growth.scan(hasFullDiskAccess: model.hasFullDiskAccess)
            model.refreshStatus()
        }
    }

    private var scanning: some View {
        VStack(spacing: 12) {
            ScanProgressBar().frame(width: 260)
            Text("\(model.growth.filesSeen.formatted()) files so far").foregroundStyle(.secondary).monospacedDigit()
            Button("Stop") { model.growth.stop() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func list(_ result: Growth) -> some View {
        let largest = (result.grown + result.shrunk).map { abs($0.bytes) }.max() ?? 1
        return VStack(spacing: 0) {
            header(result)
            Divider()
            List {
                if !model.hasFullDiskAccess { accessHint }
                if !result.grown.isEmpty {
                    SwiftUI.Section("Grew") {
                        ForEach(result.grown) { ChangeRow(change: $0, largest: largest, home: model.home) }
                    }
                }
                if !result.shrunk.isEmpty {
                    SwiftUI.Section("Shrank") {
                        ForEach(result.shrunk) { ChangeRow(change: $0, largest: largest, home: model.home) }
                    }
                }
                if result.grown.isEmpty, result.shrunk.isEmpty {
                    Text("No folder changed by more than \(Growth.defaultMinimum.bytes).").foregroundStyle(.secondary).padding(.vertical, 8)
                }
                if abs(result.outside) >= Growth.defaultMinimum {
                    SwiftUI.Section("Everywhere else") {
                        HStack {
                            Text("macOS itself, and folders Spacr can't look into")
                            Spacer()
                            Text(result.outside.signedBytes).font(.headline).monospacedDigit()
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
            .listStyle(.inset)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.growth.isScanning {
                ActionBar(title: "\(model.growth.filesSeen.formatted()) files so far", subtitle: "The list updates once the scan is done.") {
                    ScanProgressBar().frame(width: 160)
                    Button("Stop") { model.growth.stop() }
                }
            }
        }
    }

    private func header(_ result: Growth) -> some View {
        @Bindable var growth = model.growth
        return HStack(alignment: .firstTextBaseline) {
            Text(result.disk.signedBytes).font(.system(size: 44, weight: .semibold)).monospacedDigit()
            Text("on your disk since").font(.title3).foregroundStyle(.secondary)
            Picker("Compare with", selection: $growth.baseline) {
                ForEach(growth.dates.dropFirst(), id: \.self) { date in
                    Text(date.formatted(date: .abbreviated, time: .shortened)).tag(Optional(date))
                }
            }
            .labelsHidden().fixedSize()
            Spacer()
            Text("Scanned \(result.to.ago)").foregroundStyle(.secondary)
        }
        .padding(20)
        .onChange(of: growth.baseline) { Task { await growth.compare() } }
    }

    private var accessHint: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock").foregroundStyle(.secondary)
            Text("App data, iCloud Drive and photos are missing here until you give Spacr Full Disk Access.")
            Spacer()
            Button("Open Settings…") { model.openFullDiskAccessSettings() }
        }
        .padding(.vertical, 6)
    }
}

/// Knows how far along it is once an earlier scan has counted the files.
private struct ScanProgressBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let fraction = model.growth.fraction {
            ProgressView(value: fraction)
        } else {
            ProgressView().progressViewStyle(.linear)
        }
    }
}

private struct ChangeRow: View {
    var change: Growth.Change
    var largest: Int64
    var home: URL

    var body: some View {
        let url = change.path.hasPrefix("/") ? URL(filePath: change.path) : home.appending(path: change.path)
        HStack(spacing: 12) {
            Image(nsImage: change.size > 0 ? NSWorkspace.shared.icon(forFile: url.plainPath) : NSWorkspace.shared.icon(for: .folder))
                .resizable().frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(change.path.isEmpty ? "Each too small to list" : url.deletingLastPathComponent().abbreviated(home: home))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 20)
            Capsule()
                .fill(.primary.opacity(change.bytes > 0 ? 0.75 : 0.25))
                .frame(width: max(4, 120 * CGFloat(abs(change.bytes)) / CGFloat(max(1, largest))), height: 6)
                .accessibilityHidden(true)
            VStack(alignment: .trailing, spacing: 2) {
                Text(change.bytes.signedBytes).font(.headline).monospacedDigit()
                Text(change.size > 0 ? "now \(change.size.bytes)" : "now empty or gone")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .frame(minWidth: 110, alignment: .trailing)
            Button("Show in Finder", systemImage: "magnifyingglass") { showInFinder([url]) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).tint(.secondary).help("Show in Finder")
                .disabled(change.size == 0)
        }
        .padding(.vertical, 6)
        .help(url.abbreviated(home: home))
    }

    private var title: String {
        if change.path.isEmpty { return "Many small changes" }
        let name = (change.path as NSString).lastPathComponent
        return change.isRemainder ? "Other things in \(name)" : name
    }
}

private extension Int64 {
    /// "+1.2 GB", "−300 MB"
    var signedBytes: String { (self > 0 ? "+" : self < 0 ? "−" : "") + Int64(magnitude).bytes }
}
