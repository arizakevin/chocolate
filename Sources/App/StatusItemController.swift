import AppKit
import Combine

/// The menu bar cup. Click: keep awake until turned off, or turn off. Right-click (or Control-click): the menu.
@MainActor
final class StatusItemController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let awake: AwakeController
    private var subscriptions: Set<AnyCancellable> = []

    init(awake: AwakeController) {
        self.awake = awake
        super.init()
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        awake.objectWillChange
            .sink { [weak self] _ in DispatchQueue.main.async { self?.update() } }
            .store(in: &subscriptions)
        update()
    }

    private func update() {
        item.button?.image = CupIcon.image(for: awake.state)
        item.button?.toolTip = awake.statusLine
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
        menu.addItem(.separator())

        let lid = action("Keep Awake with Lid Closed") { [awake] in awake.setLidClosedWanted(!awake.lidClosedWanted) }
        lid.state = awake.lidClosedWanted ? .on : .off
        lid.toolTip = "Also stay awake with the lid closed, even with no display attached. Needs Espresso's helper."
        menu.addItem(lid)
        menu.addItem(.separator())

        menu.addItem(action("Settings…", key: ",") { [awake] in awake.showSettings?() })
        menu.addItem(action("Quit Espresso", key: "q") { NSApp.terminate(nil) })
        return menu
    }

    private func askForTime() {
        let picker = NSDatePicker()
        picker.datePickerElements = .hourMinute
        picker.datePickerStyle = .textFieldAndStepper
        picker.dateValue = Date().addingTimeInterval(3600)
        picker.sizeToFit()

        let alert = NSAlert()
        alert.messageText = "Keep the Mac awake until"
        alert.informativeText = "If that time has already passed today, Espresso keeps it awake until then tomorrow."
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
