import ServiceManagement
import SpacrKit
import SwiftUI

/// A disk that fills up. Turns orange and says how much is left once space is low.
struct MenuBarLabel: View {
    @Environment(\.openWindow) private var openWindow
    var model: AppModel

    var body: some View {
        let isLow = model.menuBar.isLow
        HStack {
            Image(nsImage: Self.icon(used: model.disk.map { Double($0.used) / Double(max(1, $0.total)) } ?? 0, isLow: isLow))
                .accessibilityLabel("Spacr")
            if isLow, let disk = model.disk {
                // Whole gigabytes, so it doesn't change all the time.
                Text((disk.free < 1_000_000_000 ? disk.free : disk.free / 1_000_000_000 * 1_000_000_000).bytes)
            }
        }
        // Here as well as in the main window, which may never have been open.
        .onAppear { model.menuBar.openWindow = { openWindow(id: "main") } }
    }

    private static func icon(used: Double, isLow: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            let color = isLow ? NSColor(Color.accent) : .black
            color.set()
            let outline = NSBezierPath(roundedRect: NSRect(x: 1.75, y: 1.75, width: 12.5, height: 12.5), xRadius: 3.5, yRadius: 3.5)
            outline.lineWidth = 1.5
            outline.stroke()
            NSBezierPath(roundedRect: NSRect(x: 4, y: 4, width: 8, height: 8), xRadius: 1.5, yRadius: 1.5).addClip()
            NSRect(x: 4, y: 4, width: 8, height: 8 * min(1, used)).fill()
            return true
        }
        image.isTemplate = !isLow
        return image
    }
}

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let disk = model.disk {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(disk.free.bytes).font(.title2.weight(.semibold))
                            .foregroundStyle(model.menuBar.isLow ? AnyShapeStyle(.accent) : AnyShapeStyle(.primary))
                        Text("free of \(disk.total.bytes)").foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    DiskBar(disk: disk, height: 8)
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
            }
            separator
            growth
            separator
            Button("Clean Up…") { model.menuBar.open(.cleanup) }
            Button("Open Spacr") { model.menuBar.open() }
            Button("Settings…") {
                NSApp.setActivationPolicy(.regular)
                openSettings()
                NSApp.activate()
            }
            separator
            Button("Quit Spacr") { NSApp.terminate(nil) }
        }
        .buttonStyle(PanelRow())
        .padding(6)
        .frame(width: 290)
        .onAppear { model.refreshStatus() }
    }

    @ViewBuilder private var growth: some View {
        if let result = model.growth.result {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(period(result)).fontWeight(.semibold)
                    Spacer()
                    Text(result.disk.signedBytes).fontWeight(.semibold)
                }
                ForEach(result.grown.prefix(3)) { change in
                    HStack {
                        Text(change.title).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(change.bytes.signedBytes)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
        }
        Button(model.growth.isScanning ? "Scanning What Grew…" : "See What Grew…") { model.menuBar.open(.growth) }
    }

    private var separator: some View { Divider().padding(.horizontal, 10).padding(.vertical, 6) }

    /// Says when both scans were, unless the last one is from today or yesterday.
    private func period(_ result: Growth) -> String {
        let calendar = Calendar.current
        let day = Date.FormatStyle.dateTime.day().month()
        guard calendar.isDateInToday(result.to) || calendar.isDateInYesterday(result.to) else {
            return "\(result.from.formatted(day)) to \(result.to.formatted(day))"
        }
        if calendar.isDateInToday(result.from) { return "Since \(result.from.formatted(date: .omitted, time: .shortened))" }
        return calendar.isDateInYesterday(result.from) ? "Since yesterday" : "Since \(result.from.formatted(day))"
    }
}

/// Looks like an item in a menu.
private struct PanelRow: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(isHovered ? 0.1 : 0), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var menuBar = model.menuBar
        Form {
            SwiftUI.Section {
                Toggle(isOn: $menuBar.isShown) {
                    Text("Show Spacr in the menu bar")
                    Text("Spacr then keeps running when you close its window.")
                }
            }
            SwiftUI.Section {
                Toggle("Open at login", isOn: Binding(get: { menuBar.opensAtLogin }, set: menuBar.setOpensAtLogin))
                if menuBar.isShown, menuBar.needsLoginApproval {
                    hint("Login items are off for Spacr in System Settings.") { SMAppService.openSystemSettingsLoginItems() }
                }
                Picker("Warn me when there is less than", selection: $menuBar.limit) {
                    ForEach(MenuBar.limits, id: \.self) { Text($0.bytes).tag($0) }
                    Divider()
                    Text("Never").tag(Int64(0))
                }
                if menuBar.isShown, menuBar.limit > 0, menuBar.notificationsAreOff {
                    hint("Notifications are off for Spacr in System Settings.") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
                Toggle(isOn: $menuBar.scansDaily) {
                    Text("Scan for What Grew once a day")
                    Text(menuBar.canScan
                        ? "In the background, while your Mac is plugged in."
                        : "Starts after your first scan in What Grew.")
                }
            }
            .disabled(!menuBar.isShown)
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            await model.growth.load()
            await menuBar.refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await menuBar.refreshPermissions() }
        }
    }

    private func hint(_ text: String, open: @escaping () -> Void) -> some View {
        HStack {
            Text(text).font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Open Settings…", action: open)
        }
    }
}

/// Shown once, after the first removal.
struct MenuBarOffer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Keep an eye on your disk").font(.headline)
                Text("Spacr can stay in the menu bar, open at login and warn you when space runs low.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if model.menuBar.isShown {
                Label("On", systemImage: "checkmark").foregroundStyle(.secondary)
            } else {
                Button("Turn On") { model.menuBar.isShown = true }
            }
        }
        .padding(12)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
    }
}
