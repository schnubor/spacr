import Sparkle
import SwiftUI

/// Keeps the app up to date through Sparkle. The feed's address and the key that updates must be
/// signed with are in Info.plist.
@MainActor @Observable
final class Updates {
    private(set) var canCheck = false
    var isAutomatic: Bool {
        didSet {
            controller?.updater.automaticallyChecksForUpdates = isAutomatic
            controller?.updater.automaticallyDownloadsUpdates = isAutomatic
        }
    }

    private let controller: SPUStandardUpdaterController?
    private let delegate: Delegate
    private var observation: NSKeyValueObservation?

    /// - Parameter isBusy: While true, an update waits before it restarts the app.
    /// - Parameter installLater: Gets what installs a downloaded update. Returns false to leave it until Spacr quits.
    init(
        isEnabled: Bool, isBusy: @escaping @MainActor () -> Bool,
        installLater: @escaping @MainActor (_ install: @escaping () -> Void) -> Bool
    ) {
        delegate = Delegate(isBusy: isBusy, installLater: installLater)
        // There is nothing to update when running straight from `swift run`.
        guard isEnabled, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else {
            controller = nil
            isAutomatic = false
            return
        }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
        self.controller = controller
        isAutomatic = controller.updater.automaticallyChecksForUpdates && controller.updater.automaticallyDownloadsUpdates
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let canCheck = change.newValue ?? false
            Task { @MainActor in self?.canCheck = canCheck }
        }
    }

    var isAvailable: Bool { controller != nil }

    func check() { controller?.checkForUpdates(nil) }

    private final class Delegate: NSObject, SPUUpdaterDelegate {
        private let isBusy: @MainActor () -> Bool
        private let installLater: @MainActor (@escaping () -> Void) -> Bool

        init(isBusy: @escaping @MainActor () -> Bool, installLater: @escaping @MainActor (@escaping () -> Void) -> Bool) {
            self.isBusy = isBusy
            self.installLater = installLater
        }

        func updater(
            _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
            immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
        ) -> Bool { installLater(immediateInstallHandler) }

        /// Restarting in the middle of a removal would leave it half done.
        func updater(
            _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
            untilInvokingBlock installHandler: @escaping () -> Void
        ) -> Bool {
            guard isBusy() else { return false }
            Task { @MainActor in
                while isBusy() { try? await Task.sleep(for: .milliseconds(300)) }
                installHandler()
            }
            return true
        }
    }
}

struct UpdateCommands: View {
    @Bindable var updates: Updates

    var body: some View {
        Button("Check for Updates…") { updates.check() }
            .disabled(!updates.canCheck)
        Toggle("Update Automatically", isOn: $updates.isAutomatic)
            .disabled(!updates.isAvailable)
    }
}
