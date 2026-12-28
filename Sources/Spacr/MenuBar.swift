import AppKit
import IOKit.ps
import ServiceManagement
import SpacrKit
import UserNotifications

/// Keeps an eye on the disk while Spacr sits in the menu bar. All of it is off until you turn it on.
@MainActor @Observable
final class MenuBar: NSObject {
    static let limits: [Int64] = [10, 20, 50, 100].map { $0 * 1_000_000_000 }

    var isShown: Bool {
        didSet {
            guard isShown != oldValue else { return }
            defaults?.set(isShown, forKey: "showsMenuBarItem")
            setOpensAtLogin(isShown)
            if isShown {
                askForNotifications()
                start()
            } else {
                loop?.cancel()
                // Dragged out of the menu bar with no window open: nothing would be left to see of Spacr.
                if !hasWindow { NSApp.terminate(nil) }
            }
        }
    }

    /// In bytes, 0 for no warning.
    var limit: Int64 {
        didSet {
            guard limit != oldValue else { return }
            defaults?.set(limit, forKey: "lowSpaceLimit")
            if limit > 0 { askForNotifications() }
            warnIfLow()
        }
    }

    var scansDaily: Bool { didSet { defaults?.set(scansDaily, forKey: "scansDaily") } }

    private(set) var opensAtLogin = false
    private(set) var needsLoginApproval = false
    private(set) var notificationsAreOff = false
    private(set) var wasOffered: Bool

    /// Brings up the main window. Set by the views, because only they can open one.
    @ObservationIgnored var openWindow: () -> Void = {}
    /// Installs a downloaded update and restarts Spacr.
    @ObservationIgnored var pendingUpdate: (() -> Void)?

    private unowned let model: AppModel
    /// Nil when trying Spacr on a made-up home folder, which should not affect the real one.
    private let defaults: UserDefaults?
    private var alarm: LowSpaceAlarm
    private var loop: Task<Void, Never>?
    private var lastScanAttempt: Date?
    private var isScanning = false

    init(model: AppModel, defaults: UserDefaults?) {
        self.model = model
        self.defaults = defaults
        isShown = defaults?.bool(forKey: "showsMenuBarItem") ?? false
        limit = (defaults?.object(forKey: "lowSpaceLimit") as? Int64) ?? 20_000_000_000
        scansDaily = (defaults?.object(forKey: "scansDaily") as? Bool) ?? true
        wasOffered = defaults?.bool(forKey: "offeredMenuBarItem") ?? false
        alarm = LowSpaceAlarm(hasWarned: defaults?.bool(forKey: "warnedAboutLowSpace") ?? false)
        super.init()
    }

    var isLow: Bool { limit > 0 && (model.disk.map { $0.free < limit } ?? false) }

    /// The background scan must not make macOS ask for folders out of nowhere. After a scan of your own
    /// it has already asked.
    var canScan: Bool { model.hasFullDiskAccess || !model.growth.dates.isEmpty }

    func markAsOffered() {
        wasOffered = true
        defaults?.set(true, forKey: "offeredMenuBarItem")
    }

    func open(_ section: Section? = nil) {
        if let section { model.section = section }
        NSApp.setActivationPolicy(.regular)
        openWindow()
        NSApp.activate()
    }

    // MARK: - Launch and windows

    /// True if Spacr should start with only its menu bar item: at login, and after it updated itself.
    func startsHidden() -> Bool {
        let updatedQuietly = defaults?.bool(forKey: "updatedQuietly") ?? false
        defaults?.removeObject(forKey: "updatedQuietly")
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        return isShown && (isLogin || updatedQuietly)
    }

    /// Windows such as the main one or Settings, but not the panel below the menu bar item.
    var hasWindow: Bool {
        NSApp.windows.contains { ($0.isVisible || $0.isMiniaturized) && $0.canBecomeMain }
    }

    /// Without a window, Spacr leaves the Dock as well.
    func updateDockIcon() {
        NSApp.setActivationPolicy(isShown && !hasWindow ? .accessory : .regular)
    }

    // MARK: - Checking

    func start() {
        guard isShown else { return }
        loop?.cancel()
        loop = Task { [weak self] in
            await self?.model.growth.load()
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(15))
            }
        }
    }

    private func check() {
        model.refreshStatus()
        warnIfLow()
        if isScanning, !Self.isPluggedIn { model.growth.stop() }
        if !installUpdate() { scanIfDue() }
    }

    private func scanIfDue() {
        let growth = model.growth
        guard scansDaily, canScan, Self.isPluggedIn, !NSApp.isActive, !growth.isScanning, model.removal == nil else { return }
        // A full day, so that the scan before is old enough to be compared with.
        if let last = growth.dates.first, Date.now.timeIntervalSince(last) < 86_400 { return }
        if let lastScanAttempt, Date.now.timeIntervalSince(lastScanAttempt) < 3600 { return }
        lastScanAttempt = .now
        isScanning = true
        Task {
            // Otherwise macOS slows Spacr down while none of its windows is open.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Daily scan")
            await growth.scan(hasFullDiskAccess: model.hasFullDiskAccess, inBackground: true)
            ProcessInfo.processInfo.endActivity(activity)
            isScanning = false
        }
    }

    /// Updates are usually installed when an app quits, but in the menu bar Spacr runs for weeks.
    /// Returns true if it is about to restart.
    private func installUpdate() -> Bool {
        guard let pendingUpdate, !hasWindow, !NSApp.isActive, model.removal == nil, !model.growth.isScanning else { return false }
        self.pendingUpdate = nil
        defaults?.set(true, forKey: "updatedQuietly")
        pendingUpdate()
        return true
    }

    private static var isPluggedIn: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return true }
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPMACPowerKey
    }

    // MARK: - Low space

    private func warnIfLow() {
        guard isShown, limit > 0, let disk = model.disk else { return }
        let warns = alarm.shouldWarn(free: disk.free, limit: limit)
        defaults?.set(alarm.hasWarned, forKey: "warnedAboutLowSpace")
        guard warns, let center = Self.notifications else { return }
        let content = UNMutableNotificationContent()
        content.title = "Only \(disk.free.bytes) left on your disk"
        content.body = "See what Spacr can clear out."
        center.add(UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
    }

    /// Nil when running straight from `swift run`, where asking for it would crash.
    private static var notifications: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : .current()
    }

    /// Before launch is finished, so a click on a warning reaches Spacr even if it had quit.
    func listenForNotifications() { Self.notifications?.delegate = self }

    private func askForNotifications() {
        guard isShown, limit > 0 else { return }
        Task {
            _ = try? await Self.notifications?.requestAuthorization(options: [.alert, .sound])
            await refreshPermissions()
        }
    }

    // MARK: - Permissions

    /// Both can change in System Settings at any time.
    func refreshPermissions() async {
        if defaults != nil {
            let status = SMAppService.mainApp.status
            opensAtLogin = status == .enabled
            needsLoginApproval = status == .requiresApproval
        }
        notificationsAreOff = await Self.notifications?.notificationSettings().authorizationStatus == .denied
    }

    func setOpensAtLogin(_ isOn: Bool) {
        guard defaults != nil else { return opensAtLogin = isOn }
        let service = SMAppService.mainApp
        if isOn { try? service.register() } else { try? service.unregister() }
        opensAtLogin = service.status == .enabled
        needsLoginApproval = service.status == .requiresApproval
    }
}

extension MenuBar: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { .banner }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run { open(.cleanup) }
    }
}
