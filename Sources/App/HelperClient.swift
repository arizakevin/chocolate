import AppKit
import ServiceManagement

/// Installs the privileged helper (SMAppService.daemon) and talks to it over XPC.
@MainActor
final class HelperClient: ObservableObject {
    private let service = SMAppService.daemon(plistName: EspressoIDs.helperPlist)
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var lastError: String?
    /// Called when the connection to a running helper breaks (the helper crashed or restarted).
    var onConnectionLost: (() -> Void)?

    private var connection: NSXPCConnection?
    private var versionChecked = false

    var isEnabled: Bool { status == .enabled }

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
        let new = service.status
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
        disable { [weak self] _ in
            self?.dropConnection()
            self?.service.unregister { error in
                Task { @MainActor in
                    if let error { self?.lastError = error.localizedDescription }
                    Log.helper.notice("unregistered the helper: \(error?.localizedDescription ?? "ok", privacy: .public)")
                    self?.refresh()
                    completion()
                }
            }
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
                    Task { @MainActor in completion(ok, reason) }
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
        let proxy = connect().remoteObjectProxyWithErrorHandler { _ in done.signal() } as? EspressoHelperProtocol
        guard let proxy else { return }
        proxy.disableLidClosedMode { _ in done.signal() }  // replies arrive on an XPC queue, not the main thread
        _ = done.wait(timeout: .now() + 2)
    }

    // MARK: Connection

    private func connect() -> NSXPCConnection {
        if let connection { return connection }
        let c = NSXPCConnection(machServiceName: EspressoIDs.machService, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: EspressoHelperProtocol.self)
        // Only talk to a helper signed by the same team as this app.
        if let requirement = CodeSigning.requirement(forPeer: EspressoIDs.helper) {
            c.setCodeSigningRequirement(requirement)
        }
        c.invalidationHandler = { [weak self, weak c] in Task { @MainActor in self?.lost(c) } }
        c.interruptionHandler = { [weak self, weak c] in Task { @MainActor in self?.lost(c) } }
        c.resume()
        connection = c
        return c
    }

    private func lost(_ c: NSXPCConnection?) {
        guard let c, c === connection else { return }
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

    private func call(_ failure: @escaping () -> Void, _ body: (EspressoHelperProtocol) -> Void) {
        guard CodeSigning.ownTeamID() != nil else {
            lastError = "This copy of Espresso is not signed with a developer certificate, so the helper refuses it."
            return failure()
        }
        let proxy = connect().remoteObjectProxyWithErrorHandler { error in
            Log.helper.error("XPC error: \(error.localizedDescription, privacy: .public)")
            Task { @MainActor in failure() }
        } as? EspressoHelperProtocol
        guard let proxy else { return failure() }
        body(proxy)
    }

    /// After Espresso is updated, the helper that launchd still runs is the old binary. Ask it to restart.
    private func ensureCurrentHelper(_ then: @escaping () -> Void) {
        if versionChecked { return then() }
        let expected = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        call(then) { helper in
            helper.helperVersion { version in
                Task { @MainActor in
                    self.versionChecked = true
                    guard version != expected else { return then() }
                    Log.helper.notice("helper is version \(version, privacy: .public), app is \(expected, privacy: .public): restarting it")
                    helper.restartForUpdate()
                    self.dropConnection()
                    try? await Task.sleep(for: .seconds(3))
                    self.versionChecked = true
                    then()
                }
            }
        }
    }
}
