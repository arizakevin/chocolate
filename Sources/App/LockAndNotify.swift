import AppKit
import CoreGraphics
import UserNotifications

/// Locks the screen like Control-Command-Q. With system sleep turned off, closing the lid only turns the display
/// off, so without this the session stays unlocked for whoever opens the lid.
enum ScreenLock {
    private typealias LockFunction = @convention(c) () -> Int32

    private static let lockFunction: LockFunction? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let symbol = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(symbol, to: LockFunction.self)
    }()

    static var isAvailable: Bool { lockFunction != nil }

    @discardableResult
    static func lock() -> Bool {
        guard let lockFunction else { return false }
        return lockFunction() == 0
    }

    /// True when an external display is on. With the lid closed, that means the Mac is in use at a desk, so it is
    /// not locked. The built-in display does not count: with system sleep turned off, macOS keeps reporting it as
    /// active and awake even with the lid closed.
    static var externalDisplayAwake: Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else { return true }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return true }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 && CGDisplayIsAsleep($0) == 0 }
    }

    /// Turns the displays off; the Mac itself stays awake.
    static func displaysOff() {
        DispatchQueue.global(qos: .userInitiated).async {
            PowerState.run("/usr/bin/pmset", ["displaysleepnow"])
        }
    }
}

/// Tells you when a session ends by itself (timer, a process exiting, quiet network, battery, heat).
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    func setUp() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks once, the first time a session starts, so the first real notice is not lost to the prompt.
    func requestPermissionIfNeeded() {
        guard UserDefaults.standard.bool(forKey: Prefs.notifyOnStop) else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error { Log.app.error("notifications: \(error.localizedDescription, privacy: .public)") }
            Log.app.notice("notifications allowed: \(granted)")
        }
    }

    func sessionEnded(reason: String) {
        guard UserDefaults.standard.bool(forKey: Prefs.notifyOnStop) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Chocolate turned off"
        content.body = "The Mac can sleep again: \(reason)."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "session-ended", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { Log.app.error("notification failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// Chocolate has no windows in front most of the time, but show the banner even when it does.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
