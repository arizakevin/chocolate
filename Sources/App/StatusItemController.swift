import AppKit
import Combine

/// The menu bar cup. Click: keep awake until turned off, or turn off. Right-click (or Control-click): the menu.
@MainActor
final class StatusItemController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let awake: AwakeController
    private var subscriptions: Set<AnyCancellable> = []
    /// Moves the countdown on between the session's own changes.
    private var clock: Timer?

    init(awake: AwakeController) {
        self.awake = awake
        super.init()
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        }
        let clock = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.update() } }
            .store(in: &subscriptions)
        awake.objectWillChange
            .sink { [weak self] _ in DispatchQueue.main.async { self?.update() } }
            .store(in: &subscriptions)
        update()
    }

    /// Whether the cup is actually on screen: macOS can hide it (Menu Bar settings, or behind the notch).
    var isVisible: Bool {
        guard let window = item.button?.window, window.isVisible, window.screen != nil else { return false }
        return window.occlusionState.contains(.visible)
    }

    private func update() {
        guard let button = item.button else { return }
        button.image = CupIcon.image(for: awake.state)
        button.toolTip = awake.statusLine
        if UserDefaults.standard.string(forKey: Prefs.currentStatus) != awake.statusLine {
            UserDefaults.standard.set(awake.statusLine, forKey: Prefs.currentStatus)
        }
        let left = UserDefaults.standard.bool(forKey: Prefs.showTimeLeft) ? awake.timeLeft() : nil
        let title = left ?? ""
        if button.title != title { button.title = title }
        button.imagePosition = left == nil ? .imageOnly : .imageLeading
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
            || event?.modifierFlags.contains(.option) == true {
            showMenu()
        } else {
            awake.toggle()
        }
    }

    private func showMenu() {
        item.menu = buildMenu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(title: awake.statusLine, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if let detail = awake.conditionDetail {
            let item = NSMenuItem(title: detail, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        if let notice = awake.notice {
            let item = NSMenuItem(title: notice, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())

        if awake.isActive {
            menu.addItem(action("Turn Off") { [awake] in awake.stop() })
            menu.addItem(.separator())
        }
        let keep = NSMenuItem(title: awake.isActive ? "Change to:" : "Keep Awake:", action: nil, keyEquivalent: "")
        keep.isEnabled = false
        menu.addItem(keep)
        menu.addItem(action("Until Turned Off") { [awake] in awake.start(until: nil) })
        for hours in [1, 4, 12] {
            menu.addItem(action(hours == 1 ? "For 1 Hour" : "For \(hours) Hours") { [awake] in
                awake.start(until: Date().addingTimeInterval(TimeInterval(hours) * 3600))
            })
        }
        menu.addItem(action("Until a Time…") { [weak self] in self?.askForTime() })
        menu.addItem(appsMenu())
        menu.addItem(action("Until a Process Exits…") { [weak self] in self?.askForProcess() })
        menu.addItem(networkMenu())
        menu.addItem(.separator())

        let readiness = awake.helper.readiness
        let lid = action("Keep Awake with Lid Closed") { [awake] in awake.setLidClosedWanted(!awake.lidClosedWanted) }
        lid.state = awake.lidClosedWanted && readiness == .ready ? .on : .off
        lid.isEnabled = readiness == .ready
        lid.toolTip = "Also stay awake with the lid closed, even with no display attached. Needs Chocolate's helper."
        menu.addItem(lid)
        // Not ready: a smaller item under it says what to do.
        let fix: (String, () -> Void)? = switch readiness {
        case .ready: nil
        case .notResponding: ("Repair Lid-Closed Mode…", { [awake] in awake.showSettings?(); awake.repairHelper() })
        case .needsApproval: ("Allow Lid-Closed Mode…", { [awake] in awake.helper.openLoginItems(); awake.showSettings?() })
        case .notInstalled: ("Set Up Lid-Closed Mode…", { [awake] in awake.showSettings?() })
        }
        if let (title, handler) = fix {
            let item = action(title, handler)
            item.indentationLevel = 1
            item.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)])
            menu.addItem(item)
        }
        // Keep the next menu accurate: check in the background whether an installed helper still answers.
        if awake.helper.isEnabled { awake.helper.checkResponding() }
        menu.addItem(.separator())

        menu.addItem(action("Settings…", key: ",") { [awake] in awake.openSettings?() })
        menu.addItem(action("About Chocolate") { [awake] in awake.openAbout?() })
        if Updater.shared.isAvailable {
            menu.addItem(action("Check for Updates…", key: "") { Updater.shared.checkForUpdates() })
        }
        menu.addItem(action("Quit Chocolate", key: "q") { NSApp.terminate(nil) })
        return menu
    }

    private func appsMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Until an App Quits", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let me = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isTerminated }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
        for app in apps {
            let entry = action(app.localizedName ?? app.bundleIdentifier ?? "App") { [awake] in
                awake.start(until: nil, condition: .app(app))
            }
            if let icon = app.icon?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                entry.image = icon
            }
            submenu.addItem(entry)
        }
        if apps.isEmpty {
            let none = NSMenuItem(title: "No apps open", action: nil, keyEquivalent: "")
            none.isEnabled = false
            submenu.addItem(none)
        }
        item.submenu = submenu
        return item
    }

    private func networkMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Until the Network Is Quiet", action: nil, keyEquivalent: "")
        item.toolTip = "Ends when uploads and downloads together stay under 50 KB/s for that long, for example after a backup finishes."
        let submenu = NSMenu()
        for minutes in [5, 10, 30] {
            submenu.addItem(action("For \(minutes) Minutes") { [awake] in
                awake.start(until: nil, condition: .networkQuiet(minutes: minutes))
            })
        }
        item.submenu = submenu
        return item
    }

    private func askForProcess() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "rsync, ffmpeg or a process ID"

        let alert = NSAlert()
        alert.messageText = "Keep the Mac awake until a process exits"
        alert.informativeText = "Type the process name exactly as Activity Monitor shows it (capitals count), or its PID. If several processes have that name, Chocolate waits for all of them."
        alert.accessoryView = field
        alert.addButton(withTitle: "Start")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if let condition = EndCondition.processes(matching: text) {
            awake.start(until: nil, condition: condition)
        } else {
            let missing = NSAlert()
            missing.messageText = "No running process is called “\(text)”"
            missing.informativeText = "Check the name in Activity Monitor (Process Name column), or use its PID."
            missing.runModal()
        }
    }

    private func askForTime() {
        let picker = NSDatePicker()
        picker.datePickerElements = .hourMinute
        picker.datePickerStyle = .textFieldAndStepper
        picker.dateValue = Date().addingTimeInterval(3600)
        picker.sizeToFit()

        let alert = NSAlert()
        alert.messageText = "Keep the Mac awake until"
        alert.informativeText = "If that time has already passed today, Chocolate keeps it awake until then tomorrow."
        alert.accessoryView = picker
        alert.addButton(withTitle: "Start")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: picker.dateValue)
        if let end = AwakeController.nextOccurrence(hour: parts.hour ?? 0, minute: parts.minute ?? 0) {
            awake.start(until: end)
        }
    }

    private func action(_ title: String, key: String = "", _ handler: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, keyEquivalent: key, handler: handler)
        return item
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}
