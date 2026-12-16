import AppKit
import IOKit.pwr_mgt

enum AwakeState {
    case off, awake, lidClosed
}

/// Keeps the Mac awake: an IOPMAssertion against idle sleep, and with lid-closed mode the helper's
/// "sleep disabled" setting. Watches the timer, the battery and the temperature.
@MainActor
final class AwakeController: ObservableObject {
    static let shared = AwakeController()

    @Published private(set) var isActive = false
    @Published private(set) var endsAt: Date?
    /// Ends the session when a process exits or the network goes quiet, besides the timer.
    @Published private(set) var endCondition: EndCondition?
    /// The end condition's live state for the menu (network rate, processes left).
    @Published private(set) var conditionDetail: String?
    /// The helper confirmed that system sleep is disabled for this session.
    @Published private(set) var lidActive = false
    @Published private(set) var lidStarting = false
    /// The last thing worth telling: why a session stopped by itself, or why lid-closed mode did not start.
    @Published private(set) var notice: String?
    @Published private(set) var lidClosedWanted = UserDefaults.standard.bool(forKey: Prefs.lidClosed)
    /// Set when an automatic trigger started this session, for example "while on the power adapter".
    @Published private(set) var automaticReason: String?

    let helper = HelperClient()
    /// Opens Settings where the helper is installed (lid-closed mode wanted without it).
    var showSettings: (() -> Void)?
    /// Opens Settings from the menu.
    var openSettings: (() -> Void)?
    /// Opens Settings › About from the menu.
    var openAbout: (() -> Void)?

    private var assertions: [IOPMAssertionID] = []
    private var ticker: Timer?
    /// Watches the lid every second while a session runs, so the screen locks right after it closes.
    private var lidWatch: Timer?
    private var lastRenew = Date.distantPast
    private var lastRetry = Date()
    private var thermalObserver: NSObjectProtocol?
    private var screensObserver: NSObjectProtocol?
    private var watcher: EndConditionWatcher?
    /// The screen was locked for this lid closing; reset when the lid opens.
    private var lockedForLidClosing = false
    private var autoTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    /// A session was stopped while a trigger held: no automatic session until every trigger has ended.
    @Published private(set) var autoSuppressed = false
    /// Why an automatic session would run now (a trigger holds), whether or not one is running.
    @Published private(set) var triggerReason: String?
    // For the history.
    private var sessionStart: Date?
    private var sessionHow = ""
    private var sessionUsedLid = false
    /// Set when the Mac is shutting down, restarting or logging out: the saved session is then kept for the next launch.
    private var poweringOff = false

    private init() {
        helper.onConnectionLost = { [weak self] in
            guard let self, self.lidActive else { return }
            // The helper restarted (it then clears the setting): assert it again.
            self.lidActive = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.applyLidMode() }
        }
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // Closing the lid puts the displays to sleep: lock straight away instead of on the next tick.
        screensObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.lockIfLidClosed() }
        }
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.poweringOff = true
                Log.app.notice("the Mac is shutting down, restarting or logging out")
            }
        })
        // Automatic sessions: check every 5 seconds, and straight away when apps or displays change.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkAutomatic() }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoTimer = timer
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.checkAutomatic() }
            })
        }
        workspaceObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkAutomatic() }
        })
    }

    var state: AwakeState { !isActive ? .off : (lidActive ? .lidClosed : .awake) }

    var batteryThreshold: Int {
        let value = UserDefaults.standard.integer(forKey: Prefs.batteryThreshold)
        return value > 0 ? value : 20
    }

    var statusLine: String {
        guard isActive else {
            if autoSuppressed, let triggerReason { return "Off: automatic sessions paused \(triggerReason)" }
            return "Off: the Mac sleeps as usual"
        }
        let what = lidActive ? "Awake, also with the lid closed" : (lidStarting ? "Awake (starting lid-closed mode…)" : "Awake")
        if let automaticReason { return "\(what), automatically \(automaticReason)" }
        if let endCondition { return "\(what), \(endCondition.summary)" }
        guard let endsAt else { return "\(what), until turned off" }
        return "\(what), until \(Self.format(endsAt))"
    }

    /// Time left for the menu bar, as h:mm, or nil without a timer.
    func timeLeft(now: Date = Date()) -> String? {
        guard isActive, let endsAt else { return nil }
        let minutes = max(0, Int((endsAt.timeIntervalSince(now) / 60).rounded(.up)))
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    // MARK: Sessions

    func toggle() {
        if isActive { stop() } else { start(until: nil) }
    }

    func start(until end: Date?, condition: EndCondition? = nil) {
        automaticReason = nil
        begin(until: end, condition: condition)
    }

    private func begin(until end: Date?, condition: EndCondition?) {
        notice = nil
        if !isActive {
            sessionStart = Date()
            sessionUsedLid = false
        }
        lastRetry = Date()
        if !isActive { createAssertions() }
        isActive = true
        endsAt = end
        endCondition = condition
        watcher = condition.map(EndConditionWatcher.init)
        conditionDetail = nil
        startTicking()
        Notifier.shared.requestPermissionIfNeeded()
        let until = automaticReason.map { "automatically " + $0 }
            ?? condition?.summary ?? "until " + (end.map(Self.format) ?? "turned off")
        sessionHow = until
        saveSession()
        Log.app.notice("awake on, \(until, privacy: .public)")
        applyLidMode()
    }

    /// Ends the session. `reason` is set when it ended by itself (timer, battery, heat).
    /// `pauseAutomatic`: when you turn it off, or a battery or heat cut-off ends it, a trigger that still holds must not
    /// start a session again straight away. A timer or end condition running out lets a trigger take over.
    func stop(reason: String? = nil, pauseAutomatic: Bool = true) {
        guard isActive else { return }
        let triggerHolds = AutoTriggers.currentReason() != nil
        if pauseAutomatic, triggerHolds { autoSuppressed = true }
        // A rule takes over at once: then the Mac does not get to sleep, so no "turned off" notification.
        let takeOver = !pauseAutomatic && triggerHolds && !autoSuppressed
        end(reason: reason, history: reason ?? "turned off", notify: reason != nil && !takeOver)
        if takeOver { checkAutomatic() }
    }

    private func end(reason: String?, history: String, notify: Bool) {
        guard isActive else { return }
        recordSession(ended: history)
        UserDefaults.standard.removeObject(forKey: Prefs.savedSession)
        automaticReason = nil
        releaseAssertions()
        isActive = false
        endsAt = nil
        endCondition = nil
        watcher = nil
        conditionDetail = nil
        lockedForLidClosing = false
        ticker?.invalidate()
        ticker = nil
        lidWatch?.invalidate()
        lidWatch = nil
        if lidActive || lidStarting { disableLid() }
        lidStarting = false
        if let reason {
            notice = "Stopped at \(Self.format(Date())): \(reason)."
            Log.app.notice("awake off: \(reason, privacy: .public)")
            if notify { Notifier.shared.sessionEnded(reason: reason) }
        } else {
            notice = nil
            Log.app.notice("awake off")
        }
    }

    func setLidClosedWanted(_ wanted: Bool) {
        if wanted && helper.readiness != .ready {
            helper.refresh()
            switch helper.readiness {
            case .ready: break
            case .notResponding:
                notice = Self.notRespondingNotice
                showSettings?()
                return
            default:
                notice = "Lid-closed mode needs Chocolate's helper. Install it in Settings."
                showSettings?()
                return
            }
        }
        lidClosedWanted = wanted
        UserDefaults.standard.set(wanted, forKey: Prefs.lidClosed)
        if wanted { notice = nil }
        if isActive { applyLidMode() }
    }

    /// Called when the "keep the display on" setting changes.
    func displaySettingChanged() {
        guard isActive else { return }
        releaseAssertions()
        createAssertions()
    }

    func batteryThresholdChanged() {
        if lidActive { applyLidMode() }  // sends the new floor to the helper
    }

    /// Quitting: turn everything off before the process ends.
    func shutdown() {
        if isActive { recordSession(ended: poweringOff ? "the Mac shut down or restarted" : "Chocolate quit") }
        // Quitting Chocolate yourself ends the session for good; a shutdown or restart keeps it for the next launch.
        if !poweringOff { UserDefaults.standard.removeObject(forKey: Prefs.savedSession) }
        releaseAssertions()
        if lidActive || lidStarting || lidClosedWanted { helper.disableAndWait() }
    }

    // MARK: Lid-closed mode

    /// Lid-closed mode for this session: the setting, and for automatic sessions also their own setting.
    private var lidWantedNow: Bool {
        lidClosedWanted && (automaticReason == nil || UserDefaults.standard.bool(forKey: Prefs.autoLidClosed))
    }

    private func applyLidMode() {
        guard isActive else { return }
        guard lidWantedNow else {
            if lidActive || lidStarting { disableLid() }
            return
        }
        // It may have been allowed in System Settings since the last check.
        if !helper.isEnabled { helper.refresh() }
        guard helper.isEnabled else {
            notice = "Lid-closed mode needs Chocolate's helper. Install it in Settings."
            return
        }
        guard helper.readiness != .notResponding else {
            notice = Self.notRespondingNotice
            return
        }
        lidStarting = true
        // A helper that launchd can't start never answers: don't stay on "starting" forever.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, self.lidStarting else { return }
            self.helper.checkResponding(force: true) { ok in
                guard !ok, self.lidStarting else { return }
                self.lidStarting = false
                self.notice = Self.notRespondingNotice
                Log.app.notice("lid-closed mode did not start: the helper does not respond")
            }
        }
        helper.enable(deadline: endsAt, minimumBattery: batteryThreshold) { [weak self] ok, reason in
            guard let self else { return }
            self.lidStarting = false
            guard self.isActive, self.lidWantedNow else {
                // Turned off while the request was on its way.
                if ok { self.helper.disable { _ in } }
                return
            }
            self.lidActive = ok
            if ok { self.sessionUsedLid = true }
            self.lastRenew = Date()
            if !ok, self.helper.responding == false {
                self.notice = Self.notRespondingNotice
            } else if !ok {
                self.notice = "Lid-closed mode did not start: \(reason ?? "unknown reason")."
                Log.app.notice("lid-closed mode did not start: \(reason ?? "", privacy: .public)")
            } else {
                Log.app.notice("lid-closed mode on")
            }
        }
    }

    static let notRespondingNotice = "Chocolate's helper isn't responding. Repair it in Settings › Lid Closed."

    /// Removes and reinstalls the helper, then starts lid-closed mode again if it is wanted.
    func repairHelper(completion: (() -> Void)? = nil) {
        helper.repair { [weak self] in
            guard let self else { return }
            if self.helper.readiness == .ready {
                self.notice = nil
                if self.isActive { self.applyLidMode() }
            }
            completion?()
        }
    }

    private func disableLid() {
        lidActive = false
        helper.disable { ok in
            if !ok { Log.app.error("the helper did not confirm that sleep is back on") }
        }
    }

    // MARK: Watching

    private func startTicking() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        let lid = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.lockIfLidClosed() }
        }
        RunLoop.main.add(lid, forMode: .common)
        lidWatch = lid
    }

    private func tick() {
        guard isActive else { return }
        if let endsAt, Date() >= endsAt { return stop(reason: "the timer ended", pauseAutomatic: false) }
        if let watcher {
            if let reason = watcher.check() { return stop(reason: reason, pauseAutomatic: false) }
            if conditionDetail != watcher.detail { conditionDetail = watcher.detail }
        }
        guard lidActive else {
            // Wanted but not running (the helper was unreachable or restarting): try again every 30 seconds.
            if lidWantedNow, !lidStarting, helper.isEnabled, Date().timeIntervalSince(lastRetry) >= 30 {
                lastRetry = Date()
                if helper.readiness == .notResponding {
                    // Check again; it may have come back (or been repaired).
                    helper.checkResponding(force: true) { [weak self] ok in
                        if ok { self?.notice = nil; self?.applyLidMode() }
                    }
                } else {
                    applyLidMode()
                }
            }
            return
        }
        // The safety cut-offs for lid-closed mode end the whole session, so the Mac can sleep again.
        if let reason = PowerState.cutoffReason(deadline: nil, minimumBattery: batteryThreshold) {
            return stop(reason: reason)
        }
        if Date().timeIntervalSince(lastRenew) >= ChocolateIDs.renewSeconds {
            lastRenew = Date()
            helper.renew { [weak self] ok in
                guard let self, !ok, self.lidActive else { return }
                // The helper no longer holds it for us: either it cut off by itself, or it restarted.
                self.helper.status { _, _, cutoff in
                    if let cutoff {
                        self.stop(reason: cutoff, pauseAutomatic: cutoff != "the timer ended")
                    } else {
                        self.lidActive = false
                        self.applyLidMode()
                    }
                }
            }
        }
    }

    // MARK: Automatic sessions

    /// Called when an automatic setting changes, so the change applies at once.
    func automaticSettingsChanged() {
        checkAutomatic()
        if isActive { applyLidMode() }
    }

    private func checkAutomatic() {
        let reason = AutoTriggers.currentReason()
        if triggerReason != reason { triggerReason = reason }
        guard let reason else {
            autoSuppressed = false
            if isActive, let previous = automaticReason {
                Log.app.notice("automatic session over: no longer \(previous, privacy: .public)")
                end(reason: nil, history: "no longer \(previous)", notify: false)
            }
            return
        }
        if autoSuppressed { return }
        if !isActive {
            automaticReason = reason
            begin(until: nil, condition: nil)
            if notice?.hasPrefix("Stopped") == true { notice = nil }
        } else if automaticReason != nil, automaticReason != reason {
            automaticReason = reason
            sessionHow = "automatically " + reason
        }
    }

    // MARK: Resume after restart

    /// Saves a manual session that can be resumed: until turned off, until a time, or until the network is quiet.
    /// Sessions that wait for a process are not saved, since the process is gone after a restart.
    private func saveSession() {
        var saved: [String: Any]?
        if automaticReason != nil {
            saved = nil
        } else if let endCondition {
            if case .networkQuiet(let minutes) = endCondition { saved = ["quiet": minutes] }
        } else if let endsAt {
            saved = ["until": endsAt.timeIntervalSince1970]
        } else {
            saved = [:]
        }
        if let saved {
            UserDefaults.standard.set(saved, forKey: Prefs.savedSession)
        } else {
            UserDefaults.standard.removeObject(forKey: Prefs.savedSession)
        }
    }

    /// At launch: resume the session that was running when the Mac shut down or restarted, if that setting is on.
    func resumeSavedSession() {
        let defaults = UserDefaults.standard
        guard let saved = defaults.dictionary(forKey: Prefs.savedSession) else { return }
        guard defaults.bool(forKey: Prefs.resumeAfterRestart), !isActive else {
            defaults.removeObject(forKey: Prefs.savedSession)
            return
        }
        if let minutes = saved["quiet"] as? Int {
            start(until: nil, condition: .networkQuiet(minutes: minutes))
        } else if let until = saved["until"] as? Double {
            let end = Date(timeIntervalSince1970: until)
            guard end > Date() else {
                defaults.removeObject(forKey: Prefs.savedSession)
                Log.app.notice("not resumed: its timer ended at \(Self.format(end), privacy: .public)")
                return
            }
            start(until: end)
        } else {
            start(until: nil)
        }
        notice = "Resumed after a restart."
        Log.app.notice("resumed the session from before the restart")
    }

    // MARK: History

    private func recordSession(ended: String) {
        guard let sessionStart else { return }
        SessionHistory.shared.add(SessionRecord(start: sessionStart, end: Date(), how: sessionHow,
                                                lidClosed: sessionUsedLid || lidActive, ended: ended))
        self.sessionStart = nil
    }

    // MARK: Screen lock

    /// In lid-closed mode, lock the screen and turn the display off once each time the lid closes, unless an
    /// external display is in use.
    private func lockIfLidClosed() {
        guard PowerState.lidClosed else {
            lockedForLidClosing = false
            return
        }
        guard lidActive, !lockedForLidClosing, UserDefaults.standard.bool(forKey: Prefs.lockOnLidClose),
              !ScreenLock.externalDisplayAwake else { return }
        lockedForLidClosing = true
        let locked = ScreenLock.lock()
        ScreenLock.displaysOff()
        Log.app.notice("lid closed: screen \(locked ? "locked" : "could not be locked", privacy: .public)")
    }

    // MARK: Assertions

    private func createAssertions() {
        var types = ["PreventUserIdleSystemSleep"]
        if UserDefaults.standard.bool(forKey: Prefs.keepDisplayOn) { types.append("PreventUserIdleDisplaySleep") }
        for type in types {
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     "Chocolate keeps the Mac awake" as CFString, &id)
            if result == kIOReturnSuccess {
                assertions.append(id)
            } else {
                Log.app.error("could not create \(type, privacy: .public): \(result)")
            }
        }
    }

    private func releaseAssertions() {
        for id in assertions { IOPMAssertionRelease(id) }
        assertions.removeAll()
    }

    // MARK: Time

    nonisolated static func format(_ date: Date) -> String {
        let sameDay = Calendar.current.isDateInToday(date)
        return date.formatted(sameDay ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated).hour().minute())
    }

    /// The next time the clock shows hour:minute (today, or tomorrow if it has passed).
    nonisolated static func nextOccurrence(hour: Int, minute: Int, after now: Date = Date()) -> Date? {
        var components = DateComponents()
        components.hour = hour
        components.minute = minute
        return Calendar.current.nextDate(after: now, matching: components, matchingPolicy: .nextTime)
    }
}
