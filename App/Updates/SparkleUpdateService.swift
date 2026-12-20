import AppKit
import os
import Sparkle

/// Sparkle, and the only file that knows of it. It looks for updates on its
/// own schedule, checks their signatures and replaces the app; what it may
/// do by itself is set in project.yml (the SU… keys).
@MainActor
final class SparkleUpdateService: NSObject, UpdateService {
    var onEvent: (UpdateEvent) -> Void = { _ in }
    private var updater: SPUUpdater?
    fileprivate static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "MenuBarApp", category: "updates")

    /// Nil when this build has nowhere to get updates from, as every
    /// development build, or no key to check them with.
    /// `confirmInstall` is given the new version's name.
    init?(confirmInstall: @escaping (String) -> Bool) {
        let info = Bundle.main.infoDictionary ?? [:]
        guard UpdateSource.isComplete(feed: info["SUFeedURL"] as? String, publicKey: info["SUPublicEDKey"] as? String) else {
            return nil
        }
        super.init()
        let driver = ConfirmingUserDriver(hostBundle: .main, delegate: self)
        driver.confirmInstall = confirmInstall
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do {
            try updater.start()
        } catch {
            Self.log.error("updates are off: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        self.updater = updater
    }

    var checksAutomatically: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set { updater?.automaticallyChecksForUpdates = newValue }
    }

    var lastCheck: Date? { updater?.lastUpdateCheckDate }

    /// Also how a version that waits is opened: Sparkle keeps it and shows it.
    func check() {
        NSApp.activate()
        updater?.checkForUpdates()
    }
}

/// Whether a build can update itself.
enum UpdateSource {
    static func isComplete(feed: String?, publicKey: String?) -> Bool {
        guard let feed, let url = URLComponents(string: feed), let host = url.host, !host.isEmpty,
              // What an address looks like whose repository is not filled in.
              !url.path.contains("//"),
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)),
              let publicKey, Data(base64Encoded: publicKey)?.count == 32 else { return false }
        return true
    }
}

extension SparkleUpdateService: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        onEvent(.found(UpdateVersion(name: item.displayVersionString, build: item.versionString)))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) { onEvent(.nothing) }

    /// "Skip This Version" ends the waiting. "Remind Me Later" does not, nor
    /// does changing one's mind just before it is installed.
    func updater(
        _ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        if choice == .skip, state.stage != .installing { onEvent(.nothing) }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        if let error { Self.log.info("check ended: \(error.localizedDescription, privacy: .public)") }
        onEvent(.finished)
    }
}

/// A version found by a scheduled check never opens a window: an app without
/// a Dock icon would show it behind everything, or take the keyboard from
/// whoever is typing. The menu-bar icon gets a dot instead.
extension SparkleUpdateService: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool { false }
}

/// Sparkle's own windows, except for the last question before it quits the
/// app, which is asked in Wavelane's words (`InstallNotice`).
@MainActor
private final class ConfirmingUserDriver: SPUStandardUserDriver {
    var confirmInstall: (String) -> Bool = { _ in false }
    private var version = ""

    override func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        version = appcastItem.displayVersionString
        SparkleUpdateService.log.notice("found \(self.version, privacy: .public), stage \(state.stage.rawValue), asked for \(state.userInitiated)")
        super.showUpdateFound(with: appcastItem, state: state, reply: reply)
        if state.userInitiated { bringForward() }
    }

    override func showUpdateInFocus() {
        super.showUpdateInFocus()
        bringForward()
    }

    /// macOS may decline to make a menu-bar app the active one, and Sparkle's
    /// window then opens behind the app in use.
    private func bringForward() {
        NSApp.orderedWindows.first { $0.isVisible && $0.level == .normal }?.orderFrontRegardless()
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        // "Skip" here means: cancel, and install nothing when the app quits.
        let agreed = confirmInstall(version)
        SparkleUpdateService.log.notice("ready to install \(self.version, privacy: .public), the user said \(agreed ? "yes" : "no", privacy: .public)")
        reply(agreed ? .install : .skip)
    }
}
