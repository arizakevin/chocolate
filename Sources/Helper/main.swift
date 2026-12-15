import Foundation
import os

// ChocolateHelper: a launchd daemon (root) that the Chocolate app registers with SMAppService.daemon.
// It does one thing: set and clear the system "sleep disabled" power setting (`pmset -a disablesleep`),
// which keeps a Mac awake with its lid closed. It never leaves the setting on by itself: it clears it when
// the deadline passes, the battery runs low while unplugged, the Mac gets too hot, the app stops renewing its
// lease, the app's connection closes (quit or crash), or the helper stops. At start it clears a setting left
// behind (a crash, a power loss) unless the app asserts it again within a grace period.

let log = Logger(subsystem: ChocolateIDs.helper, category: "helper")

final class Helper: NSObject, NSXPCListenerDelegate, ChocolateHelperProtocol {
    private let queue = DispatchQueue(label: "com.chelonelabs.chocolate.helper.state")
    private let requirement = CodeSigning.requirement(forPeer: ChocolateIDs.app)

    // State, only touched on `queue`.
    private var active = false
    private var owner: ObjectIdentifier?
    private var deadline: Date?
    private var minimumBattery = 20
    private var leaseExpiry = Date.distantPast
    private var lastCutoff: String?
    /// True while the setting may still be on because of us (also after a failed clear, so it is retried).
    private var mayBeSet = false
    private var watchdog: DispatchSourceTimer?
    /// The helper binary as it was on disk at start. Reinstalling Chocolate replaces it; the running copy then no
    /// longer matches its file, and the app can no longer verify it. So the helper restarts itself.
    private let binaryAtStart = Helper.binaryStamp()

    private static func binaryStamp() -> String? {
        guard let path = Bundle.main.executablePath,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return "\(attributes[.systemFileNumber] ?? 0)-\((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }

    func start() {
        log.notice("helper started, version \(Self.version, privacy: .public), caller check \(self.requirement == nil ? "unavailable (unsigned helper)" : "on", privacy: .public)")
        queue.async { [self] in
            if PowerState.sleepDisabled() == true {
                // Left on from before this helper started. Give a running app a moment to take it over.
                log.notice("sleep is disabled at start; clearing it in 30 s unless the app asserts it")
                mayBeSet = true
                queue.asyncAfter(deadline: .now() + 30) { [self] in
                    if !active { clear(reason: "a setting was left on from before", automatic: true) }
                }
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 5, repeating: 5)
            timer.setEventHandler { [weak self] in self?.check() }
            timer.resume()
            watchdog = timer
        }
    }

    /// Called when launchd stops the helper (unregistered, shutdown).
    func shutdown() {
        queue.sync { if active || mayBeSet { clear(reason: "the helper stopped", automatic: false) } }
    }

    // MARK: Connections

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let requirement else {
            log.error("refused a connection: the helper is not signed with a team, so it cannot check callers")
            return false
        }
        // XPC checks the caller's code signature on every message and drops the connection if it does not match.
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: ChocolateHelperProtocol.self)
        connection.exportedObject = self
        let id = ObjectIdentifier(connection)
        connection.invalidationHandler = { [weak self] in self?.connectionEnded(id) }
        connection.interruptionHandler = { [weak self] in self?.connectionEnded(id) }
        connection.resume()
        log.notice("accepted a connection from pid \(connection.processIdentifier)")
        return true
    }

    private func connectionEnded(_ id: ObjectIdentifier) {
        queue.async { [self] in
            if active && owner == id { clear(reason: "Chocolate quit or stopped responding", automatic: true) }
        }
    }

    // MARK: ChocolateHelperProtocol

    func helperVersion(reply: @escaping (String) -> Void) {
        reply(Self.version)
    }

    func enableLidClosedMode(deadline: Double, minimumBattery: Int, reply: @escaping (Bool, String?) -> Void) {
        let caller = NSXPCConnection.current().map(ObjectIdentifier.init)
        queue.async { [self] in
            guard let caller else { return reply(false, "no caller") }
            let end = deadline > 0 ? Date(timeIntervalSince1970: deadline) : nil
            let threshold = max(1, min(minimumBattery, 100))
            if let reason = PowerState.cutoffReason(deadline: end, minimumBattery: threshold) {
                log.notice("refused lid-closed mode: \(reason, privacy: .public)")
                return reply(false, reason)
            }
            guard setSleepDisabled(true) else { return reply(false, "pmset could not disable sleep") }
            active = true
            owner = caller
            self.deadline = end
            self.minimumBattery = threshold
            leaseExpiry = Date().addingTimeInterval(ChocolateIDs.leaseSeconds)
            lastCutoff = nil
            log.notice("lid-closed mode on, until \(end?.description ?? "turned off", privacy: .public), battery floor \(threshold)%")
            reply(true, nil)
        }
    }

    func renewLease(reply: @escaping (Bool) -> Void) {
        let caller = NSXPCConnection.current().map(ObjectIdentifier.init)
        queue.async { [self] in
            guard active, caller == owner else { return reply(false) }
            leaseExpiry = Date().addingTimeInterval(ChocolateIDs.leaseSeconds)
            reply(true)
        }
    }

    func disableLidClosedMode(reply: @escaping (Bool) -> Void) {
        queue.async { [self] in
            if active || mayBeSet || PowerState.sleepDisabled() == true {
                clear(reason: nil, automatic: false)
            }
            reply(PowerState.sleepDisabled() == false)
        }
    }

    func status(reply: @escaping (Bool, Bool, String?) -> Void) {
        let caller = NSXPCConnection.current().map(ObjectIdentifier.init)
        queue.async { [self] in
            reply(PowerState.sleepDisabled() == true, active && caller == owner, lastCutoff)
        }
    }

    func restartForUpdate() {
        queue.async { [self] in
            log.notice("restarting for an update")
            if active || mayBeSet { clear(reason: nil, automatic: false) }
            exit(0)  // launchd (KeepAlive) starts the new binary
        }
    }

    // MARK: Safety

    private func check() {
        if let start = binaryAtStart, Helper.binaryStamp() != start {
            log.notice("the helper binary changed on disk (Chocolate was updated): restarting")
            if active || mayBeSet { clear(reason: nil, automatic: false) }
            exit(0)  // launchd (KeepAlive) starts the new binary; the app asserts lid-closed mode again
        }
        if active {
            if let reason = PowerState.cutoffReason(deadline: deadline, minimumBattery: minimumBattery) {
                clear(reason: reason, automatic: true)
            } else if Date() > leaseExpiry {
                clear(reason: "Chocolate stopped responding", automatic: true)
            } else if PowerState.sleepDisabled() == false {
                // Someone turned sleep back on (for example `sudo pmset -a disablesleep 0`). Respect that.
                log.notice("sleep was turned back on outside Chocolate")
                active = false
                owner = nil
                mayBeSet = false
                lastCutoff = "sleep was turned back on outside Chocolate"
            }
        } else if mayBeSet {
            clear(reason: nil, automatic: false)  // an earlier clear failed: try again
        }
    }

    /// Turns sleep back on. `automatic` means the helper decided it, not the user: then a Mac whose lid is
    /// closed is put to sleep right away, so it is never left running in a bag.
    private func clear(reason: String?, automatic: Bool) {
        let ok = setSleepDisabled(false)
        let wasActive = active
        active = false
        owner = nil
        deadline = nil
        mayBeSet = !ok
        if automatic, let reason { lastCutoff = reason }
        log.notice("lid-closed mode off (\(reason ?? "turned off", privacy: .public)), cleared: \(ok)")
        if ok && automatic && (wasActive || reason != nil) && PowerState.lidClosed {
            log.notice("lid is closed: putting the Mac to sleep")
            PowerState.run("/usr/bin/pmset", ["sleepnow"])
        }
    }

    private func setSleepDisabled(_ disabled: Bool) -> Bool {
        let result = PowerState.run("/usr/bin/pmset", ["-a", "disablesleep", disabled ? "1" : "0"])
        let now = PowerState.sleepDisabled()
        if result.status != 0 || now != disabled {
            log.error("pmset disablesleep \(disabled ? 1 : 0) failed: status \(result.status), output \(result.output ?? "", privacy: .public)")
            return false
        }
        if disabled { mayBeSet = true }
        return true
    }

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
}

let helper = Helper()
let listener = NSXPCListener(machServiceName: ChocolateIDs.machService)
listener.delegate = helper
listener.resume()
helper.start()

signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler {
    helper.shutdown()
    exit(0)
}
termination.resume()

dispatchMain()
