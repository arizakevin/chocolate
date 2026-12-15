import AppKit
import Sparkle

/// Automatic updates with Sparkle. The feed (SUFeedURL) is appcast.xml on the latest GitHub release; every
/// update is checked against the EdDSA public key in Info.plist before it is installed.
@MainActor
final class Updater: NSObject, SPUStandardUserDriverDelegate {
    static let shared = Updater()

    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)

    /// A build without a public key (a local build from install.sh) can't verify updates, so it doesn't check.
    var isAvailable: Bool {
        !(Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? "").isEmpty
    }

    func start() {
        guard isAvailable else { return }
        do { try controller.updater.start() } catch { Log.app.error("updater: \(error.localizedDescription, privacy: .public)") }
    }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    // A menu bar app has no window in front, so Sparkle shows a gentle reminder instead of stealing focus.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
}
