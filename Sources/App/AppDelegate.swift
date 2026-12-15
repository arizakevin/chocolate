import AppKit
import os

enum Log {
    static let app = Logger(subsystem: ChocolateIDs.app, category: "app")
    static let helper = Logger(subsystem: ChocolateIDs.app, category: "helper")
}

enum Prefs {
    static let lidClosed = "lidClosedMode"
    static let keepDisplayOn = "keepDisplayOn"
    static let batteryThreshold = "batteryThreshold"
    static let settingsShownOnce = "settingsShownOnce"
    static let lockOnLidClose = "lockOnLidClose"
    static let notifyOnStop = "notifyOnStop"
    static let showTimeLeft = "showTimeLeft"
    static let autoApps = "autoApps"
    static let autoAgents = "autoAgents"
    static let autoOnPower = "autoOnPower"
    static let autoExternalDisplay = "autoExternalDisplay"
    static let autoLidClosed = "autoLidClosed"
    /// The status line, for `chocolate status`.
    static let currentStatus = "currentStatus"
    static let resumeAfterRestart = "resumeAfterRestart"
    /// The running manual session, for resuming it after a restart: ["until": seconds since 1970] or ["quiet": minutes].
    static let savedSession = "savedSession"

    /// Settings from before the bundle ID changed to com.chelonelabs.chocolate are copied over once.
    static func migrateLegacyDomain() {
        let defaults = UserDefaults.standard
        let marker = "migratedFromLegacyID"
        guard !defaults.bool(forKey: marker) else { return }
        if let old = defaults.persistentDomain(forName: ChocolateIDs.legacyApp) {
            for (key, value) in old where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
            Log.app.notice("carried over \(old.count) settings from the previous bundle ID")
        }
        defaults.set(true, forKey: marker)
    }

    static func register() {
        UserDefaults.standard.register(defaults: [
            lidClosed: false, keepDisplayOn: true, batteryThreshold: 20,
            lockOnLidClose: true, notifyOnStop: true, showTimeLeft: true,
            autoOnPower: false, autoExternalDisplay: false, autoLidClosed: false, resumeAfterRestart: false, autoAgents: true,
        ])
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItemController?
    private lazy var settings = SettingsWindowController(awake: AwakeController.shared)
    private lazy var setup = SetupWindowController(awake: AwakeController.shared)

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.migrateLegacyDomain()
        Prefs.register()
        Notifier.shared.setUp()
        let awake = AwakeController.shared
        awake.showSettings = { [weak self] in self?.settings.show(tab: .lidClosed) }
        awake.openSettings = { [weak self] in self?.settings.show() }
        awake.openAbout = { [weak self] in self?.settings.show(tab: .about) }
        statusItem = StatusItemController(awake: awake)
        setup.statusItemVisible = { [weak self] in self?.statusItem?.isVisible ?? false }
        settings.openSetup = { [weak self] in self?.runSetup() }
        awake.helper.refresh()
        awake.resumeSavedSession()
        Updater.shared.start()
        Log.app.notice("launched, helper status \(awake.helper.statusName, privacy: .public)")
        // The first launch shows setup once (also a way to find the icon when it hides behind the notch).
        if !SetupModel.isCompleted { setup.show() }
    }

    /// Opening the app again (Finder, Spotlight, a second launch) shows setup until it is done, then Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !SetupModel.isCompleted || setup.isVisible { setup.show() } else { settings.show() }
        return false
    }

    /// Settings › Run Setup Again…: setup stands alone, so Settings closes first.
    private func runSetup() {
        settings.close()
        setup.show()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { URLCommand.handle(url, awake: AwakeController.shared) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AwakeController.shared.shutdown()
    }
}

/// `chocolate://` links, for Shortcuts and scripts:
///   chocolate://on                 keep awake until turned off
///   chocolate://on?for=90m         or for=4h
///   chocolate://on?until=23:30
///   chocolate://on?while=rsync     until every process with that name (or that pid) exits
///                                 (&label=make names it in the menu, for `chocolate run`)
///   chocolate://on?quiet=10        until the network is quiet for 10 minutes
///   chocolate://on?lid=1           also with the lid closed (lid=0 turns that off)
///   chocolate://agent?event=start&id=SESSION&pid=PID   a Claude Code session started working (hook)
///   chocolate://agent?event=stop&id=SESSION            it finished
///   chocolate://off
///   chocolate://toggle
enum URLCommand {
    @MainActor
    private static func confirmLidClosedFromLink() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Keep the Mac awake with the lid closed?"
        alert.informativeText = "A link or the chocolate command asked Chocolate to turn on lid-closed mode. "
            + "It stays on until you turn it off in the menu. Allow it only if you started this yourself."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor
    static func handle(_ url: URL, awake: AwakeController) {
        guard url.scheme == "chocolate" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        Log.app.notice("link: \(url.host ?? "", privacy: .public)")
        switch url.host {
        case "on":
            if let lid = value("lid") {
                let wanted = lid == "1" || lid == "true"
                // Any app or web page can open a chocolate:// link, so turning lid-closed mode on from a link needs
                // your OK once; after that it stays on until you turn it off. Turning it off never asks.
                if !wanted || awake.lidClosedWanted || confirmLidClosedFromLink() { awake.setLidClosedWanted(wanted) }
            }
            if let text = value("while") {
                if let condition = EndCondition.processes(matching: text, label: value("label")) {
                    awake.start(until: nil, condition: condition)
                } else {
                    Log.app.notice("link: no process matches \(text, privacy: .public)")
                }
            } else if let text = value("quiet"), let minutes = Int(text), minutes > 0 {
                awake.start(until: nil, condition: .networkQuiet(minutes: minutes))
            } else if let text = value("for"), let seconds = parseDuration(text) {
                awake.start(until: Date().addingTimeInterval(seconds))
            } else if let text = value("until"), let date = nextTime(text) {
                awake.start(until: date)
            } else {
                awake.start(until: nil)
            }
        case "agent":
            guard let id = value("id"), !id.isEmpty else { return }
            if value("event") == "start" {
                AgentTracker.shared.started(id: id, pid: value("pid").flatMap { pid_t($0) })
            } else {
                AgentTracker.shared.stopped(id: id)
            }
            awake.automaticSettingsChanged()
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
