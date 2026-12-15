import SwiftUI
import Combine
import ServiceManagement
import UserNotifications

struct SettingsView: View {
    @ObservedObject var awake: AwakeController
    @ObservedObject var helper: HelperClient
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
    private let poll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.orange) }
                Toggle("Keep the display on too", isOn: $keepDisplayOn)
                    .onChange(of: keepDisplayOn) { awake.displaySettingChanged() }
                Toggle("Show the time left in the menu bar", isOn: $showTimeLeft)
                Toggle("Notify me when Espresso turns off by itself", isOn: $notifyOnStop)
                    .onChange(of: notifyOnStop) { if notifyOnStop { Notifier.shared.requestPermissionIfNeeded() } }
                if notifyOnStop && notificationsBlocked {
                    HStack {
                        Text("Notifications are turned off for Espresso in System Settings.")
                            .font(.caption).foregroundStyle(.orange)
                        Button("Open Notifications") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                        }
                    }
                }
                Text("Click the cup in the menu bar to keep the Mac awake, and again to stop. Right-click it for durations, “until an app quits”, “until the network is quiet” and lid-closed mode.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Lid-closed mode") {
                Text("Keeps the Mac awake with the lid closed, even without a display, for example to finish an upload in a bag. It turns off system sleep, which needs a small helper that runs as administrator. You approve it once in System Settings.")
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
                Toggle("Lock the screen when the lid closes", isOn: $lockOnLidClose)
                    .disabled(!ScreenLock.isAvailable)
                Text(ScreenLock.isAvailable
                     ? "With sleep turned off, closing the lid only turns the display off, so the Mac stays unlocked. Locking does not stop uploads or other work. Not done with an external display on."
                     : "This version of macOS does not let Espresso lock the screen.")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper("Stop when the battery drops below \(batteryThreshold)%", value: $batteryThreshold, in: 5...50, step: 5)
                    .onChange(of: batteryThreshold) { awake.batteryThresholdChanged() }
                Text("Lid-closed mode also stops when the Mac gets too hot, when the timer ends, and when Espresso quits or crashes. If it stops by itself while the lid is closed, the Mac goes to sleep.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Now") {
                Text(awake.statusLine)
                if let notice = awake.notice { Text(notice).foregroundStyle(.secondary) }
                LabeledContent("System sleep") {
                    Text(sleepDisabled == true ? "Turned off (lid-closed mode)" : "Allowed")
                        .foregroundStyle(sleepDisabled == true ? .orange : .secondary)
                }
            }

            Section {
                Button("Quit Espresso") { NSApp.terminate(nil) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: refresh)
        .onReceive(poll) { _ in refresh() }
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
                Text("Turn on Espresso under “Allow in the Background”.").font(.caption).foregroundStyle(.secondary)
            }
        default:
            Button("Install Helper…") { helper.install() }
        }
    }

    private var helperText: String {
        switch helper.status {
        case .enabled: return "Installed and allowed"
        case .requiresApproval: return "Waiting for your approval in System Settings"
        case .notFound: return "Not found. Install Espresso in Applications."
        default: return "Not installed"
        }
    }

    private var helperSymbol: String {
        helper.status == .enabled ? "checkmark.circle.fill" : (helper.status == .requiresApproval ? "clock" : "circle")
    }

    private var helperColor: Color {
        helper.status == .enabled ? .green : (helper.status == .requiresApproval ? .orange : .secondary)
    }

    private func refresh() {
        helper.refresh()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        sleepDisabled = PowerState.sleepDisabled()
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let blocked = settings.authorizationStatus == .denied
            DispatchQueue.main.async { notificationsBlocked = blocked }
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let awake: AwakeController

    init(awake: AwakeController) {
        self.awake = awake
    }

    func show() {
        if window == nil {
            let view = SettingsView(awake: awake, helper: awake.helper)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Espresso Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            self.window = window
        }
        // Every time, also when it is already open on another screen: move it to the screen with the pointer.
        if let window {
            WindowPlacement.center(window)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        Log.app.notice("settings shown")
    }
}
