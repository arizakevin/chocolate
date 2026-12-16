import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

/// The first-launch setup window, following the MacUtilities pattern (Sitekeep's `SetupView`): a few short steps with
/// Back / Continue and step dots, each choice with its real state, shown once per setup version.
@MainActor
final class SetupModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case welcome, cup, lidClosed, automatic, basics, done
    }

    static let completedKey = "setup.completedVersion"
    static let currentVersion = 1
    static var isCompleted: Bool { UserDefaults.standard.integer(forKey: completedKey) >= currentVersion }

    @Published var step: Step = .welcome

    func markCompleted() {
        UserDefaults.standard.set(Self.currentVersion, forKey: Self.completedKey)
        Log.app.notice("setup completed")
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    let awake: AwakeController
    let statusItemVisible: () -> Bool
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch model.step {
                case .welcome: WelcomeStep()
                case .cup: CupStep()
                case .lidClosed: LidClosedStep(awake: awake, helper: awake.helper)
                case .automatic: AutomaticStep(awake: awake)
                case .basics: BasicsStep(statusItemVisible: statusItemVisible)
                case .done: DoneStep()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 36)
            .padding(.top, 28)
            .padding(.bottom, 16)

            Divider()
            HStack {
                if model.step != .welcome {
                    Button("Back") { move(-1) }
                }
                Spacer()
                StepDots(current: model.step)
                Spacer()
                switch model.step {
                case .welcome: Button("Get Started") { move(1) }.keyboardShortcut(.defaultAction)
                case .done:
                    Button("Finish") {
                        model.markCompleted()
                        close()
                    }
                    .keyboardShortcut(.defaultAction)
                default: Button("Continue") { move(1) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 640, height: 580)
    }

    private func move(_ delta: Int) {
        guard let next = SetupModel.Step(rawValue: model.step.rawValue + delta) else { return }
        withAnimation(.easeInOut(duration: 0.2)) { model.step = next }
    }
}

// MARK: - Pieces shared by the steps and Settings

private struct StepDots: View {
    let current: SetupModel.Step

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SetupModel.Step.allCases, id: \.self) { step in
                Circle()
                    .fill(step == current ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(current.rawValue + 1) of \(SetupModel.Step.allCases.count)")
    }
}

private struct StepHeader: View {
    let symbol: String
    let title: String
    let subtitle: String
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            Image(systemName: symbol).font(.system(size: compact ? 24 : 34)).foregroundStyle(.tint)
            Text(title).font(compact ? .title.bold() : .largeTitle.bold())
            Text(subtitle).font(compact ? .body : .title3).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, compact ? 12 : 18)
    }
}

private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 14) {
        Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 30)
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A row with its real state: a green tick when it is on, otherwise its symbol and a control.
struct StateRow<Actions: View>: View {
    let on: Bool
    let symbol: String
    let title: String
    let reason: String
    var keepsControl = false
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: on ? "checkmark.circle.fill" : symbol)
                .font(.title3)
                .foregroundStyle(on ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.semibold)
                Text(reason).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if on, !keepsControl {
                Text("On").font(.subheadline.weight(.medium)).foregroundStyle(.green)
            } else {
                actions().controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// The menu-bar cup for a state, drawn large and in the text color.
struct CupPicture: View {
    let state: AwakeState
    var size: CGFloat = 44

    var body: some View {
        Image(nsImage: CupIcon.image(for: state))
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

// MARK: - Steps

private struct WelcomeStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(symbol: "cup.and.heat.waves.fill", title: "Welcome to Chocolate",
                       subtitle: "Keeps your Mac awake while you need it, and lets it sleep again when you don't.")
            VStack(alignment: .leading, spacing: 18) {
                point("cursorarrow.click", "One click",
                      "Click the cup in the menu bar to keep the Mac awake. Click again to let it sleep.")
                point("flag.checkered", "Until something finishes",
                      "For a time, until an app quits, a process exits, or a download or backup goes quiet.")
                point("laptopcomputer", "Also with the lid closed",
                      "Optional. Stops by itself when the battery runs low or the Mac gets hot, and locks the screen.")
                point("wand.and.stars", "On by itself",
                      "While Claude Code is working, while an app is open, on power or with a display connected.")
            }
        }
    }
}

private struct CupStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(symbol: "menubar.rectangle", title: "Your cup in the menu bar",
                       subtitle: "It shows at a glance whether the Mac can sleep.", compact: true)
            HStack(alignment: .top, spacing: 0) {
                state(.off, "Empty", "The Mac sleeps as usual.")
                state(.awake, "Full, with steam", "Kept awake. Closing the lid still sleeps it.")
                state(.lidClosed, "With a dot", "Kept awake, also with the lid closed.")
            }
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 14) {
                point("cursorarrow.click", "Click", "Keep awake until you click again, or stop.")
                point("contextualmenu.and.cursorarrow", "Right-click (or Control-click)",
                      "Choose how long: 1, 4 or 12 hours, until a time, until an app quits, until a process exits or until the network is quiet. Settings is there too.")
                point("timer", "Time left", "With a timer, the time left shows next to the cup.")
            }
            .padding(.top, 20)
        }
    }

    private func state(_ state: AwakeState, _ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            CupPicture(state: state)
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
    }
}

private struct LidClosedStep: View {
    @ObservedObject var awake: AwakeController
    @ObservedObject var helper: HelperClient
    @AppStorage(Prefs.lockOnLidClose) private var lockOnLidClose = true
    @AppStorage(Prefs.batteryThreshold) private var batteryThreshold = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(symbol: "laptopcomputer", title: "Lid-closed mode",
                       subtitle: "Optional. For long jobs that must go on in a bag, like a photo backup. Skip it if you always keep the lid open.",
                       compact: true)
            VStack(spacing: 6) {
                StateRow(on: helper.isEnabled, symbol: "lock.shield", title: "Chocolate's helper",
                         reason: helperReason) {
                    switch helper.status {
                    case .requiresApproval: Button("Open Login Items") { helper.openLoginItems() }
                    default: Button("Install Helper…") { helper.install() }
                    }
                }
                StateRow(on: awake.lidClosedWanted && helper.isEnabled, symbol: "laptopcomputer",
                         title: "Keep awake with the lid closed",
                         reason: "Applies whenever Chocolate keeps the Mac awake. Change it any time in the cup's menu.",
                         keepsControl: true) {
                    Toggle("", isOn: Binding(get: { awake.lidClosedWanted }, set: { awake.setLidClosedWanted($0) }))
                        .toggleStyle(.switch).labelsHidden().disabled(!helper.isEnabled)
                }
                StateRow(on: lockOnLidClose && ScreenLock.isAvailable, symbol: "lock",
                         title: "Lock the screen when the lid closes",
                         reason: "With sleep off, macOS does not lock it by itself. Work goes on behind the lock screen.",
                         keepsControl: true) {
                    Toggle("", isOn: $lockOnLidClose).toggleStyle(.switch).labelsHidden().disabled(!ScreenLock.isAvailable)
                }
                StateRow(on: true, symbol: "battery.25", title: "Stop when the battery drops below \(batteryThreshold)%",
                         reason: "It also stops when the Mac gets too hot, and then lets it sleep.", keepsControl: true) {
                    Stepper("", value: $batteryThreshold, in: 5...50, step: 5).labelsHidden()
                        .onChange(of: batteryThreshold) { awake.batteryThresholdChanged() }
                }
            }
            if let error = helper.lastError {
                Text(error).font(.caption).foregroundStyle(.orange).padding(.top, 6)
            }
        }
        .task {
            while !Task.isCancelled {
                helper.refresh()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private var helperReason: String {
        switch helper.status {
        case .enabled: return "Installed and allowed. It only turns system sleep off and on for Chocolate."
        case .requiresApproval: return "Turn on Chocolate under Allow in the Background in System Settings."
        default: return "Turning off system sleep needs administrator rights, so a small helper does it. You allow it once."
        }
    }
}

private struct AutomaticStep: View {
    @ObservedObject var awake: AwakeController
    @AppStorage(Prefs.autoAgents) private var autoAgents = true
    @AppStorage(Prefs.autoOnPower) private var autoOnPower = false
    @AppStorage(Prefs.autoExternalDisplay) private var autoExternalDisplay = false
    @State private var hooks = ClaudeCodeHooks.state()
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(symbol: "wand.and.stars", title: "Turn on by itself",
                       subtitle: "Optional rules. Chocolate keeps the Mac awake while one holds and stops when none does. A session you start yourself always comes first.",
                       compact: true)
            VStack(spacing: 6) {
                StateRow(on: autoAgents, symbol: "terminal", title: "While Claude Code is working",
                         reason: "From your prompt until Claude Code finishes, not while it waits for you.", keepsControl: true) {
                    Toggle("", isOn: $autoAgents).toggleStyle(.switch).labelsHidden()
                        .onChange(of: autoAgents) { awake.automaticSettingsChanged() }
                }
                if autoAgents && hooks != .noClaudeCode {
                    StateRow(on: hooks == .installed, symbol: "link", title: "Claude Code hooks",
                             reason: hooks == .installed
                                ? "Found in ~/.claude/settings.json."
                                : "Claude Code tells Chocolate when it starts and stops through four hooks. Copy them, then paste them under \"hooks\" in ~/.claude/settings.json.") {
                        Button(copied ? "Copied" : "Copy Hooks") {
                            ClaudeCodeHooks.copyToPasteboard()
                            copied = true
                        }
                    }
                }
                StateRow(on: autoOnPower, symbol: "powerplug", title: "While on the power adapter",
                         reason: "A Mac at a desk never sleeps on its own while plugged in.", keepsControl: true) {
                    Toggle("", isOn: $autoOnPower).toggleStyle(.switch).labelsHidden()
                        .onChange(of: autoOnPower) { awake.automaticSettingsChanged() }
                }
                StateRow(on: autoExternalDisplay, symbol: "display", title: "While an external display is connected",
                         reason: "Useful for presenting or a desk setup.", keepsControl: true) {
                    Toggle("", isOn: $autoExternalDisplay).toggleStyle(.switch).labelsHidden()
                        .onChange(of: autoExternalDisplay) { awake.automaticSettingsChanged() }
                }
            }
            Text("Add apps that should keep the Mac awake while they are open in Settings › Automatic.")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 12)
        }
        .task {
            while !Task.isCancelled {
                hooks = ClaudeCodeHooks.state()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

private struct BasicsStep: View {
    let statusItemVisible: () -> Bool
    @AppStorage(Prefs.resumeAfterRestart) private var resumeAfterRestart = false
    @AppStorage(Prefs.notifyOnStop) private var notifyOnStop = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var notifications: UNAuthorizationStatus = .notDetermined
    @State private var iconVisible = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(symbol: "checklist", title: "A few settings",
                       subtitle: "Chocolate checks each one and ticks it when it is on.", compact: true)
            VStack(spacing: 6) {
                StateRow(on: launchAtLogin, symbol: "power", title: "Launch at login",
                         reason: "Keeps the cup in the menu bar after a restart, so automatic rules keep working.",
                         keepsControl: true) {
                    Toggle("", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin)).toggleStyle(.switch).labelsHidden()
                }
                StateRow(on: resumeAfterRestart && launchAtLogin, symbol: "arrow.clockwise", title: "Resume after a restart",
                         reason: "A session running when the Mac restarts starts again when you log in. Needs Launch at login.",
                         keepsControl: true) {
                    Toggle("", isOn: $resumeAfterRestart).toggleStyle(.switch).labelsHidden()
                }
                StateRow(on: notifyOnStop && notifications == .authorized, symbol: "bell", title: "Notifications",
                         reason: "Tells you when Chocolate turns off by itself, and why: timer, battery, heat or a job done.") {
                    switch notifications {
                    case .denied:
                        Button("Open Settings") { SettingsLinks.open("com.apple.Notifications-Settings.extension") }
                    default:
                        Button("Allow") {
                            notifyOnStop = true
                            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
                        }
                    }
                }
                StateRow(on: iconVisible, symbol: "menubar.rectangle", title: "Menu bar icon",
                         reason: "The cup. If macOS hid it, or it sits behind the notch, allow Chocolate in Menu Bar settings.") {
                    Button("Open Settings") { SettingsLinks.open("com.apple.ControlCenter-Settings.extension") }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private func refresh() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
        iconVisible = statusItemVisible()
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { notifications = status }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.app.error("launch at login: \(error.localizedDescription, privacy: .public)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}

private struct DoneStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(symbol: "checkmark.seal", title: "You’re set",
                       subtitle: "Ways to keep the Mac awake:")
            VStack(alignment: .leading, spacing: 18) {
                point("cursorarrow.click", "Click the cup", "On until you click again. Right-click for how long.")
                point("terminal", "From the terminal",
                      "chocolate on 2h, chocolate run make release (awake while the command runs), chocolate off.")
                point("square.on.square", "From Shortcuts and Siri",
                      "Keep Mac Awake, Turn Off Chocolate and Is Chocolate On, for your own shortcuts.")
            }
            Text("Change any of this in Settings, where you can also run this setup again.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.top, 24)
        }
    }
}

// MARK: - Helpers

enum SettingsLinks {
    static func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
}

/// Whether Chocolate's Claude Code hooks are in ~/.claude/settings.json. Chocolate only reads that file; it never
/// writes to it, so your other settings and its formatting stay as they are.
enum ClaudeCodeHooks {
    enum State { case installed, missing, noClaudeCode }

    private static var settingsFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    static func state() -> State {
        let claudeFolder = settingsFile.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: claudeFolder.path) else { return .noClaudeCode }
        guard let text = try? String(contentsOf: settingsFile, encoding: .utf8) else { return .missing }
        let needed = ["chocolate agent start", "chocolate agent stop", "chocolate agent idle"]
        return needed.allSatisfy(text.contains) ? .installed : .missing
    }

    static let snippet = """
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "/Applications/Chocolate.app/Contents/Resources/chocolate agent start", "timeout": 5 }] }],
    "Stop": [{ "hooks": [{ "type": "command", "command": "/Applications/Chocolate.app/Contents/Resources/chocolate agent stop", "timeout": 5 }] }],
    "SessionEnd": [{ "hooks": [{ "type": "command", "command": "/Applications/Chocolate.app/Contents/Resources/chocolate agent stop", "timeout": 5 }] }],
    "Notification": [{ "hooks": [{ "type": "command", "command": "/Applications/Chocolate.app/Contents/Resources/chocolate agent idle", "timeout": 5 }] }]
    """

    static func copyToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
    }
}

// MARK: - Window

@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let awake: AwakeController
    /// Whether the menu-bar icon is on screen (set by the app delegate).
    var statusItemVisible: () -> Bool = { true }

    init(awake: AwakeController) {
        self.awake = awake
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        if window == nil {
            let model = SetupModel()
            let view = SetupView(model: model, awake: awake, statusItemVisible: statusItemVisible,
                                 close: { [weak self] in self?.window?.close() })
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Set Up Chocolate"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            self.window = window
        }
        // Size first (SwiftUI sizes the window lazily), then center on the screen with the pointer.
        window?.setContentSize(NSSize(width: 640, height: 580))
        if let window { WindowPlacement.center(window) }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        Log.app.notice("setup shown")
    }

    func windowWillClose(_ notification: Notification) {
        window?.discardContentAfterClose()
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}
