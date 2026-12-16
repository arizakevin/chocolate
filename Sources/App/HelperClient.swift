import AppKit
import ServiceManagement

/// Installs the privileged helper (SMAppService.daemon) and talks to it over XPC.
@MainActor
final class HelperClient: ObservableObject {
    private let service = SMAppService.daemon(plistName: ChocolateIDs.helperPlist)
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var lastError: String?
    /// Called when the connection to a running helper breaks (the helper crashed or restarted).
    var onConnectionLost: (() -> Void)?

    private var connection: NSXPCConnection?
    private var versionChecked = false
    private var refreshes = 0

    /// Whether the installed helper answered the last check: nil until checked (or when not installed).
    /// macOS can report the helper as installed while launchd cannot start it, for example after Chocolate was
    /// replaced on disk, so "installed" alone does not mean lid-closed mode can work.
    @Published private(set) var responding: Bool?
    private var checkGeneration = 0
    private var checking = false
    private var lastCheck = Date.distantPast

    var isEnabled: Bool { status == .enabled }

    enum Readiness { case notInstalled, needsApproval, notResponding, ready }

    /// What lid-closed mode can do now. An installed helper that hasn't been checked yet counts as ready: starting
    /// lid-closed mode checks it anyway.
    var readiness: Readiness {
        switch status {
        case .enabled: return responding == false ? .notResponding : .ready
        case .requiresApproval: return .needsApproval
        default: return .notInstalled
        }
    }

    /// Asks the helper for its version and waits up to `timeout` seconds. Sets `responding`. A check already
    /// running, or one in the last 10 seconds, is reused unless `force`.
    func checkResponding(timeout: Double = 3, force: Bool = false, completion: ((Bool) -> Void)? = nil) {
        refresh()
        guard status == .enabled else {
            responding = nil
            completion?(false)
            return
        }
        if !force, checking || Date().timeIntervalSince(lastCheck) < 10 {
            completion?(responding ?? true)
            return
        }
        checking = true
        checkGeneration += 1
        let generation = checkGeneration
        var answered = false
        let finish: (Bool) -> Void = { [weak self] ok in
            guard let self, !answered, generation == self.checkGeneration else { return }
            answered = true
            self.checking = false
            self.lastCheck = Date()
            if !ok { self.dropConnection() }  // a connection to a helper that never started stays stuck
            if self.responding != ok {
                self.responding = ok
                Log.helper.notice("helper \(ok ? "responds" : "does not respond", privacy: .public)")
            }
            completion?(ok)
        }
        call({ finish(false) }) { helper in
            helper.helperVersion { _ in Task { @MainActor in finish(true) } }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(timeout))
            finish(false)
        }
    }

    /// Removes the helper and installs it again, which points launchd at the current copy of Chocolate.
    /// macOS may ask for approval again in System Settings.
    func repair(completion: @escaping () -> Void) {
        Log.helper.notice("repairing the helper")
        uninstall { [weak self] in
            guard let self else { return completion() }
            self.install()
            guard self.status == .enabled else { return completion() }
            // launchd needs a moment to start the new registration.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                self.checkResponding(timeout: 5, force: true) { _ in completion() }
            }
        }
    }

    var statusName: String {
        switch status {
        case .notRegistered: return "not installed"
        case .enabled: return "installed"
        case .requiresApproval: return "waiting for approval"
        case .notFound: return "not found"
        @unknown default: return "unknown"
        }
    }

    func refresh() {
        refreshes += 1
        let new = service.status
        if new != status { status = new }
    }

    /// Like `refresh()`, for checking again and again: macOS takes a moment to answer, so wait off the main thread.
    func refreshInBackground() async {
        let before = refreshes
        let service = service
        let new = await Task.detached { service.status }.value
        // A refresh in the meantime (install, remove) knows better.
        guard before == refreshes, !Task.isCancelled else { return }
        if new != status { status = new }
    }

    /// Registers the helper. The first time, macOS asks for approval in System Settings → Login Items.
    func install() {
        do {
            try service.register()
            lastError = nil
            Log.helper.notice("registered the helper")
        } catch {
            // Before approval, register() reports "Operation not permitted" and the status is requiresApproval.
            Log.helper.notice("register: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
        refresh()
        if status == .requiresApproval {
            lastError = nil
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    func uninstall(completion: @escaping () -> Void) {
        // Ask the helper to turn sleep back on first, but don't wait for it forever: a helper launchd can't start
        // (for example after Chocolate was replaced on disk) never answers, and removing it is the way out.
        var started = false
        let removeOnce: (Bool) -> Void = { [weak self] _ in
            guard !started else { return }
            started = true
            self?.dropConnection()
            self?.service.unregister { error in
                Task { @MainActor in
                    if let error { self?.lastError = error.localizedDescription }
                    Log.helper.notice("unregistered the helper: \(error?.localizedDescription ?? "ok", privacy: .public)")
                    self?.responding = nil
                    self?.refresh()
                    completion()
                }
            }
        }
        disable { ok in removeOnce(ok) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if !started { Log.helper.notice("the helper did not answer: removing it anyway") }
            removeOnce(false)
        }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: Calls

    func enable(deadline: Date?, minimumBattery: Int, completion: @escaping (Bool, String?) -> Void) {
        ensureCurrentHelper { [weak self] in
            self?.call({ completion(false, "the helper is not reachable") }) { helper in
                helper.enableLidClosedMode(deadline: deadline?.timeIntervalSince1970 ?? 0,
                                           minimumBattery: minimumBattery) { ok, reason in
                    Task { @MainActor in
                        self?.responding = true  // it answered
                        completion(ok, reason)
                    }
                }
            }
        }
    }

    func renew(completion: @escaping (Bool) -> Void) {
        call({ completion(false) }) { helper in
            helper.renewLease { ok in Task { @MainActor in completion(ok) } }
        }
    }

    func disable(completion: @escaping (Bool) -> Void) {
        guard status == .enabled else { return completion(true) }
        call({ completion(false) }) { helper in
            helper.disableLidClosedMode { ok in Task { @MainActor in completion(ok) } }
        }
    }

    func status(completion: @escaping (_ sleepDisabled: Bool, _ mine: Bool, _ cutoff: String?) -> Void) {
        call({ completion(false, false, nil) }) { helper in
            helper.status { disabled, mine, cutoff in Task { @MainActor in completion(disabled, mine, cutoff) } }
        }
    }

    /// For quitting: turns sleep back on and waits up to two seconds for the answer.
    func disableAndWait() {
        guard status == .enabled else { return }
        let done = DispatchSemaphore(value: 0)
        let proxy = connect().remoteObjectProxyWithErrorHandler { _ in done.signal() } as? ChocolateHelperProtocol
        guard let proxy else { return }
        proxy.disableLidClosedMode { _ in done.signal() }  // replies arrive on an XPC queue, not the main thread
        _ = done.wait(timeout: .now() + 2)
    }

    // MARK: Connection

    private func connect() -> NSXPCConnection {
        if let connection { return connection }
        let c = NSXPCConnection(machServiceName: ChocolateIDs.machService, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: ChocolateHelperProtocol.self)
        // Only talk to a helper signed by the same team as this app.
        if let requirement = CodeSigning.requirement(forPeer: ChocolateIDs.helper) {
            c.setCodeSigningRequirement(requirement)
        }
        let id = ObjectIdentifier(c)
        c.invalidationHandler = { [weak self] in Task { @MainActor in self?.lost(id) } }
        c.interruptionHandler = { [weak self] in Task { @MainActor in self?.lost(id) } }
        c.resume()
        connection = c
        return c
    }

    private func lost(_ id: ObjectIdentifier) {
        guard let c = connection, ObjectIdentifier(c) == id else { return }
        connection = nil
        c.invalidate()
        versionChecked = false
        Log.helper.notice("lost the connection to the helper")
        onConnectionLost?()
    }

    private func dropConnection() {
        let c = connection
        connection = nil
        c?.invalidate()
    }

    private func call(_ failure: @escaping () -> Void, _ body: (ChocolateHelperProtocol) -> Void) {
        guard CodeSigning.ownTeamID() != nil else {
            lastError = "This copy of Chocolate is not signed with a developer certificate, so the helper refuses it."
            return failure()
        }
        let proxy = connect().remoteObjectProxyWithErrorHandler { error in
            Log.helper.error("XPC error: \(error.localizedDescription, privacy: .public)")
            Task { @MainActor in failure() }
        } as? ChocolateHelperProtocol
        guard let proxy else { return failure() }
        body(proxy)
    }

    /// After Chocolate is updated, the helper that launchd still runs may be the old binary. It restarts itself when
    /// its file changes; this is the second line: ask an older helper to restart. `then` runs exactly once.
    private func ensureCurrentHelper(_ then: @escaping () -> Void) {
        if versionChecked { return then() }
        var finished = false
        let finish = { if !finished { finished = true; then() } }
        let expected = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        // No usable answer (for example an old helper whose file was replaced, so this app cannot verify its
        // replies): messages still reach it, so ask it to restart anyway. Restarting clears nothing that matters.
        let restartUnanswered = {
            Log.helper.notice("no answer to the version check: asking the helper to restart")
            self.versionChecked = true
            self.call({}) { $0.restartForUpdate() }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                self.dropConnection()
                finish()
            }
        }
        call(restartUnanswered) { helper in
            helper.helperVersion { version in
                Task { @MainActor in
                    self.versionChecked = true
                    guard version != expected else { return finish() }
                    Log.helper.notice("helper is version \(version, privacy: .public), app is \(expected, privacy: .public): restarting it")
                    helper.restartForUpdate()
                    try? await Task.sleep(for: .seconds(3))
                    self.dropConnection()
                    finish()
                }
            }
        }
    }
}
