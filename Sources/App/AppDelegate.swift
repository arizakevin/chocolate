import AppKit
import os

enum Log {
    static let app = Logger(subsystem: EspressoIDs.app, category: "app")
    static let helper = Logger(subsystem: EspressoIDs.app, category: "helper")
}

enum Prefs {
    static let lidClosed = "lidClosedMode"
    static let keepDisplayOn = "keepDisplayOn"
    static let batteryThreshold = "batteryThreshold"
    static let settingsShownOnce = "settingsShownOnce"

    static func register() {
        UserDefaults.standard.register(defaults: [lidClosed: false, keepDisplayOn: true, batteryThreshold: 20])
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItemController?
    private lazy var settings = SettingsWindowController(awake: AwakeController.shared)

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.register()
        let awake = AwakeController.shared
        awake.showSettings = { [weak self] in self?.settings.show() }
        statusItem = StatusItemController(awake: awake)
        awake.helper.refresh()
        Log.app.notice("launched, helper status \(awake.helper.statusName, privacy: .public)")
        // The first launch opens Settings once, so the icon is easy to find even behind the notch.
        if !UserDefaults.standard.bool(forKey: Prefs.settingsShownOnce) {
            UserDefaults.standard.set(true, forKey: Prefs.settingsShownOnce)
            settings.show()
        }
    }

    /// Opening the app again (Finder, Spotlight, a second launch) shows Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings.show()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { URLCommand.handle(url, awake: AwakeController.shared) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AwakeController.shared.shutdown()
    }
}

/// `espresso://` links, for Shortcuts and scripts:
///   espresso://on                 keep awake until turned off
///   espresso://on?for=90m         or for=4h
///   espresso://on?until=23:30
///   espresso://on?lid=1           also with the lid closed (lid=0 turns that off)
///   espresso://off
///   espresso://toggle
enum URLCommand {
    @MainActor
    static func handle(_ url: URL, awake: AwakeController) {
        guard url.scheme == "espresso" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        Log.app.notice("link: \(url.host ?? "", privacy: .public)")
        switch url.host {
        case "on":
            if let lid = value("lid") { awake.setLidClosedWanted(lid == "1" || lid == "true") }
            if let text = value("for"), let seconds = parseDuration(text) {
                awake.start(until: Date().addingTimeInterval(seconds))
            } else if let text = value("until"), let date = nextTime(text) {
                awake.start(until: date)
            } else {
                awake.start(until: nil)
            }
        case "off":
            awake.stop()
        case "toggle":
            awake.toggle()
        default:
            break
        }
    }

    static func parseDuration(_ text: String) -> TimeInterval? {
        let t = text.lowercased()
        if t.hasSuffix("h"), let n = Double(t.dropLast()) { return n * 3600 }
        if t.hasSuffix("m"), let n = Double(t.dropLast()) { return n * 60 }
        if t.hasSuffix("s"), let n = Double(t.dropLast()) { return n }
        if let n = Double(t) { return n * 60 }
        return nil
    }

    /// "23:30" as the next time it comes round.
    static func nextTime(_ text: String) -> Date? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return AwakeController.nextOccurrence(hour: parts[0], minute: parts[1])
    }
}
