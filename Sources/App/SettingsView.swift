import SwiftUI
import Combine
import ServiceManagement
import UserNotifications

enum SettingsTab: Int, CaseIterable {
    case general, lidClosed, automatic, history, about

    var title: String {
        switch self {
        case .general: "General"
        case .lidClosed: "Lid Closed"
        case .automatic: "Automatic"
        case .history: "History"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .lidClosed: "laptopcomputer"
        case .automatic: "wand.and.stars"
        case .history: "clock.arrow.circlepath"
        case .about: "info.circle"
        }
    }
}

/// One tab of the Settings window (toolbar tabs, like Sitekeep's), each a short grouped form.
struct SettingsView: View {
    let tab: SettingsTab
    let openSetup: () -> Void
    @ObservedObject var awake: AwakeController
    @ObservedObject var helper: HelperClient
    @ObservedObject var history = SessionHistory.shared
    @AppStorage(Prefs.autoAgents) private var autoAgents = true
    @AppStorage(Prefs.autoOnPower) private var autoOnPower = false
    @AppStorage(Prefs.autoExternalDisplay) private var autoExternalDisplay = false
    @AppStorage(Prefs.autoLidClosed) private var autoLidClosed = false
    @AppStorage(Prefs.resumeAfterRestart) private var resumeAfterRestart = false
    @State private var autoApps: [String] = UserDefaults.standard.stringArray(forKey: Prefs.autoApps) ?? []
    @AppStorage(Prefs.keepDisplayOn) private var keepDisplayOn = true
    @AppStorage(Prefs.batteryThreshold) private var batteryThreshold = 20
    @AppStorage(Prefs.lockOnLidClose) private var lockOnLidClose = true
    @AppStorage(Prefs.notifyOnStop) private var notifyOnStop = true
    @AppStorage(Prefs.showTimeLeft) private var showTimeLeft = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var sleepDisabled: Bool?
    @State private var working = false
    @State private var notificationsBlocked = false
    /// Bundle IDs of the apps open now, refreshed with the rest every 2 seconds.
    @State private var openApps: Set<String> = []
    @State private var hooks = ClaudeCodeHooks.State.noClaudeCode
    @State private var copiedHooks = false
    private let poll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            switch tab {
            case .general: generalTab
            case .lidClosed: lidClosedTab
            case .automatic: automaticTab
            case .history: historyTab
            case .about: aboutTab
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(poll) { _ in refresh() }
    }

    // MARK: General

    @ViewBuilder private var generalTab: some View {
        Section("Now") {
            Text(awake.statusLine)
            if let notice = awake.notice { Text(notice).foregroundStyle(.secondary) }
            LabeledContent("System sleep") {
                Text(sleepDisabled == true ? "Turned off (lid-closed mode)" : "Allowed")
                    .foregroundStyle(sleepDisabled == true ? .orange : .secondary)
            }
        }

        Section {
            Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
            if let loginError { Text(loginError).font(.caption).foregroundStyle(.orange) }
            Toggle("Resume after a restart", isOn: $resumeAfterRestart)
            Text(launchAtLogin
                 ? "A session running when the Mac shuts down or restarts starts again when you log in. A timer that ran out, or a session waiting for a process, is not resumed. Quitting Chocolate yourself ends it for good."
                 : "Needs “Launch at login” on, so Chocolate is running after the restart.")
                .font(.caption).foregroundStyle(launchAtLogin ? Color.secondary : Color.orange)
            Button("Run Setup Again…", action: openSetup)
        }


        Section("While awake") {
            Toggle("Keep the display on too", isOn: $keepDisplayOn)
                .onChange(of: keepDisplayOn) { awake.displaySettingChanged() }
            Toggle("Show the time left in the menu bar", isOn: $showTimeLeft)
            Toggle("Notify me when Chocolate turns off by itself", isOn: $notifyOnStop)
                .onChange(of: notifyOnStop) { if notifyOnStop { Notifier.shared.requestPermissionIfNeeded() } }
            if notifyOnStop && notificationsBlocked {
                HStack {
                    Text("Notifications are turned off for Chocolate in System Settings.")
                        .font(.caption).foregroundStyle(.orange)
                    Button("Open Notifications") { SettingsLinks.open("com.apple.Notifications-Settings.extension") }
                }
            }
        }

        Section {
            Link("Star Chocolate on GitHub", destination: URL(string: "https://github.com/arizakevin/chocolate")!)
            Link("Sponsor on GitHub", destination: URL(string: "https://github.com/sponsors/arizakevin")!)
            Link("Support my work on Ko-fi", destination: URL(string: "https://ko-fi.com/kevinariza")!)
        } header: {
            Text("Support")
        } footer: {
            Text("Chocolate is free and open source, made by Kevin Ariza.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section {
            Button("Quit Chocolate") { NSApp.terminate(nil) }
        }
    }

    // MARK: About

    @ViewBuilder private var aboutTab: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Chocolate").font(.title2.weight(.semibold))
                    Text("Version \(Self.versionText)").foregroundStyle(.secondary)
                    Text("Made by Kevin Ariza at Chelone Labs. Free and open source.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            if Updater.shared.isAvailable {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { Updater.shared.automaticallyChecks }, set: { Updater.shared.automaticallyChecks = $0 }))
                Button("Check for Updates…") { Updater.shared.checkForUpdates() }
            }
        }

        Section("Enjoying Chocolate?") {
            Text("If Chocolate kept your Mac awake through a long upload, a late build or a Claude Code marathon, you can buy me a chocolate. It keeps these little tools free and growing.")
                .font(.callout)
            Link(destination: Links.kofi) { Label("Buy Me a Chocolate on Ko-fi", systemImage: "cup.and.saucer.fill") }
            Link(destination: Links.sponsor) { Label("Sponsor on GitHub", systemImage: "heart") }
            Link(destination: Links.repo) { Label("Star Chocolate on GitHub", systemImage: "star") }
            Text("A star is free and helps other Mac users find it.").font(.caption).foregroundStyle(.secondary)
        }

        Section("Help") {
            Link(destination: Links.issues) { Label("Report a Problem or Suggest an Idea", systemImage: "exclamationmark.bubble") }
            Link(destination: Links.website) { Label("Chocolate Website", systemImage: "safari") }
            Link(destination: Links.details) { Label("Every Option Explained", systemImage: "book") }
        }

        Section("More from Chelone Labs") {
            Link(destination: Links.sitekeep) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sitekeep")
                    Text("Your bookmarks and web apps, one keystroke away. On the App Store for Mac, iPhone and iPad.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Link(destination: Links.tools) { Label("More Free Mac Tools", systemImage: "square.grid.2x2") }
        }
    }

    private enum Links {
        static let repo = URL(string: "https://github.com/arizakevin/chocolate")!
        static let issues = URL(string: "https://github.com/arizakevin/chocolate/issues/new")!
        static let details = URL(string: "https://github.com/arizakevin/chocolate/blob/main/docs/DETAILS.md")!
        static let website = URL(string: "https://www.chelonelabs.xyz/tools/chocolate")!
        static let tools = URL(string: "https://www.chelonelabs.xyz/tools")!
        static let kofi = URL(string: "https://ko-fi.com/kevinariza")!
        static let sponsor = URL(string: "https://github.com/sponsors/arizakevin")!
        static let sitekeep = URL(string: "https://sitekeepapp.com")!
    }

    private static var versionText: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    // MARK: Lid closed

    @ViewBuilder private var lidClosedTab: some View {
        Section {
            Text("Keeps the Mac awake with the lid closed, even without a display, for example to finish an upload in a bag. It turns off system sleep, which needs a small helper that runs as administrator. You allow it once in System Settings.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Helper") {
                HStack(spacing: 6) {
                    Image(systemName: helperSymbol).foregroundStyle(helperColor)
                    Text(helperText)
                }
            }
            helperButtons
            if let error = helper.lastError { Text(error).font(.caption).foregroundStyle(.orange) }
            Toggle("Keep awake with lid closed", isOn: Binding(
                get: { awake.lidClosedWanted }, set: { awake.setLidClosedWanted($0) }))
                .disabled(!helper.isEnabled)
        }

        Section("Safety") {
            Toggle("Lock the screen when the lid closes", isOn: $lockOnLidClose)
                .disabled(!ScreenLock.isAvailable)
            Text(ScreenLock.isAvailable
                 ? "With sleep turned off, closing the lid only turns the display off, so the Mac stays unlocked. Locking does not stop uploads or other work. Not done with an external display on."
                 : "This version of macOS does not let Chocolate lock the screen.")
                .font(.caption).foregroundStyle(.secondary)
            Stepper("Stop when the battery drops below \(batteryThreshold)%", value: $batteryThreshold, in: 5...50, step: 5)
                .onChange(of: batteryThreshold) { awake.batteryThresholdChanged() }
            Text("Lid-closed mode also stops when the Mac gets too hot, when the timer ends, and when Chocolate quits or crashes. If it stops by itself while the lid is closed, the Mac goes to sleep.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var helperButtons: some View {
        switch helper.status {
        case .enabled:
            Button("Remove Helper") {
                working = true
                helper.uninstall { working = false }
            }.disabled(working)
        case .requiresApproval:
            HStack {
                Button("Open Login Items") { helper.openLoginItems() }
                Text("Turn on Chocolate under “Allow in the Background”.").font(.caption).foregroundStyle(.secondary)
            }
        default:
            Button("Install Helper…") { helper.install() }
        }
    }

    private var helperText: String {
        switch helper.status {
        case .enabled: return "Installed and allowed"
        case .requiresApproval: return "Waiting for your approval in System Settings"
        case .notFound: return "Not found. Install Chocolate in Applications."
        default: return "Not installed"
        }
    }

    private var helperSymbol: String {
        helper.status == .enabled ? "checkmark.circle.fill" : (helper.status == .requiresApproval ? "clock" : "circle")
    }

    private var helperColor: Color {
        helper.status == .enabled ? .green : (helper.status == .requiresApproval ? .orange : .secondary)
    }

    // MARK: Automatic

    @ViewBuilder private var automaticTab: some View {
        Section {
            Text("Standing rules: Chocolate keeps the Mac awake by itself whenever one of these holds, now and later, and stops when none does. A session you start yourself always comes first. If you turn Chocolate off while a rule holds, rules pause until it ends. For a one-time session, use Until an App Quits in the menu.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section("Claude Code") {
            Toggle("While Claude Code is working", isOn: $autoAgents)
                .onChange(of: autoAgents) { awake.automaticSettingsChanged() }
            Text("From a prompt until Claude Code finishes its turn, not while it waits for you.")
                .font(.caption).foregroundStyle(.secondary)
            if autoAgents {
                switch hooks {
                case .installed:
                    LabeledContent("Hooks") {
                        Label("Found in ~/.claude/settings.json", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                case .missing:
                    LabeledContent("Hooks") {
                        Button(copiedHooks ? "Copied" : "Copy Hooks") {
                            ClaudeCodeHooks.copyToPasteboard()
                            copiedHooks = true
                        }
                    }
                    Text("Paste them under \"hooks\" in ~/.claude/settings.json. Chocolate does not edit that file itself.")
                        .font(.caption).foregroundStyle(.orange)
                case .noClaudeCode:
                    Text("Claude Code is not set up on this Mac (no ~/.claude folder).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        Section("While these apps are open") {
            ForEach(autoApps, id: \.self) { bundleID in
                HStack(spacing: 8) {
                    Image(nsImage: appIcon(bundleID))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(AutoTriggers.appName(for: bundleID))
                        Text(appState(bundleID).text).font(.caption).foregroundStyle(appState(bundleID).color)
                    }
                    Spacer()
                    Button("Remove") { setAutoApps(autoApps.filter { $0 != bundleID }) }
                        .buttonStyle(.borderless)
                }
            }
            Button("Add App…", action: addAutoApp)
        }

        Section("More rules") {
            Toggle("While on the power adapter", isOn: $autoOnPower)
                .onChange(of: autoOnPower) { awake.automaticSettingsChanged() }
            Toggle("While an external display is connected", isOn: $autoExternalDisplay)
                .onChange(of: autoExternalDisplay) { awake.automaticSettingsChanged() }
            Toggle("Automatic sessions also keep awake with the lid closed", isOn: $autoLidClosed)
                .onChange(of: autoLidClosed) { awake.automaticSettingsChanged() }
                .disabled(!awake.lidClosedWanted)
            Text(awake.lidClosedWanted
                 ? "Off: automatic sessions only stop idle sleep, and closing the lid sleeps the Mac."
                 : "Needs “Keep awake with lid closed” on.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: History

    @ViewBuilder private var historyTab: some View {
        Section {
            if history.records.isEmpty {
                Text("No sessions yet.").foregroundStyle(.secondary)
            }
            ForEach(history.records.prefix(30)) { record in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(AwakeController.format(record.start)) · \(record.duration)\(record.lidClosed ? " · lid closed" : "")")
                    Text("\(record.how.prefix(1).uppercased() + record.how.dropFirst()); ended: \(record.ended)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("The last \(SessionHistory.limit) sessions are kept on this Mac only.")
        }
        if !history.records.isEmpty {
            Section {
                Button("Clear History…") { confirmClearHistory() }
            }
        }
    }

    private func confirmClearHistory() {
        let alert = NSAlert()
        alert.messageText = "Clear the session history?"
        alert.informativeText = "This deletes all \(history.records.count) sessions. It can't be undone."
        alert.addButton(withTitle: "Clear History").hasDestructiveAction = true
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        alert.buttons.first?.keyEquivalent = ""
        if alert.runModal() == .alertFirstButtonReturn { history.clear() }
    }

    // MARK: State

    private func refresh() {
        helper.refresh()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        sleepDisabled = PowerState.sleepDisabled()
        openApps = Set(NSWorkspace.shared.runningApplications.compactMap { $0.isTerminated ? nil : $0.bundleIdentifier })
        hooks = ClaudeCodeHooks.state()
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let blocked = settings.authorizationStatus == .denied
            DispatchQueue.main.async { notificationsBlocked = blocked }
        }
    }

    private func appIcon(_ bundleID: String) -> NSImage {
        let icon: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            icon = NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
        }
        icon.size = NSSize(width: 20, height: 20)
        return icon
    }

    private func appState(_ bundleID: String) -> (text: String, color: Color) {
        guard openApps.contains(bundleID) else { return ("Not open", .secondary) }
        if awake.automaticReason != nil { return ("Open: keeping the Mac awake", .green) }
        if awake.isActive { return ("Open: takes over when the current session ends", .secondary) }
        if awake.autoSuppressed { return ("Open, paused: you turned Chocolate off. Resumes after it quits and opens again.", .orange) }
        return ("Open: starting…", .secondary)
    }

    private func addAutoApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        setAutoApps(autoApps + ids.filter { !autoApps.contains($0) })
    }

    private func setAutoApps(_ ids: [String]) {
        autoApps = ids
        UserDefaults.standard.set(ids, forKey: Prefs.autoApps)
        awake.automaticSettingsChanged()
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private static let contentSize = NSSize(width: 520, height: 560)
    private var window: NSWindow?
    private var tabs: NSTabViewController?
    private let awake: AwakeController
    var openSetup: () -> Void = {}

    init(awake: AwakeController) {
        self.awake = awake
    }

    func close() {
        window?.close()
    }

    /// Opens Settings, on `tab` if given.
    func show(tab: SettingsTab? = nil) {
        if window == nil {
            // Toolbar tabs, like Sitekeep's Settings: each tab a short form instead of one long scrolling page.
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            // No crossfade: during it AppKit can leave a blurred toolbar-high band over the incoming tab's first rows.
            tabs.transitionOptions = [.allowUserInteraction]
            for tab in SettingsTab.allCases {
                let view = SettingsView(tab: tab, openSetup: { [weak self] in self?.openSetup() },
                                        awake: awake, helper: awake.helper)
                let hosting = NSHostingController(rootView: view)
                hosting.sizingOptions = []
                hosting.preferredContentSize = Self.contentSize
                hosting.title = tab.title
                let item = NSTabViewItem(viewController: hosting)
                item.label = tab.title
                item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
                tabs.addTabViewItem(item)
            }
            self.tabs = tabs
            let window = NSWindow(contentViewController: tabs)
            window.title = "Chocolate Settings"
            window.styleMask = [.titled, .closable]
            window.toolbarStyle = .preference
            window.isReleasedWhenClosed = false
            window.delegate = self
            self.window = window
        }
        if let tab { tabs?.selectedTabViewItemIndex = tab.rawValue }
        // Every time, also when it is already open on another screen: move it to the screen with the pointer.
        if let window {
            WindowPlacement.center(window)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        Log.app.notice("settings shown")
    }
}
