import Foundation
import IOKit
import IOKit.ps
import Security

/// Names shared by the app and the helper.
enum ChocolateIDs {
    static let app = "com.chelonelabs.chocolate"
    static let helper = "com.chelonelabs.chocolate.helper"
    static let machService = "com.chelonelabs.chocolate.helper"
    static let helperPlist = "com.chelonelabs.chocolate.helper.plist"
    /// The IDs before the public release (2026-12), when this was a private build. Read once to carry settings over.
    static let legacyApp = "local.chocolate.app"
    /// How long the helper keeps sleep disabled without hearing from the app.
    static let leaseSeconds: TimeInterval = 90
    /// How often the app renews it.
    static let renewSeconds: TimeInterval = 20
}

/// What the helper offers over XPC. Only a caller signed as the Chocolate app, by the same team as the helper,
/// can connect.
@objc protocol ChocolateHelperProtocol {
    /// The helper's build number (CFBundleVersion). The app restarts an older helper after an update.
    func helperVersion(reply: @escaping (String) -> Void)

    /// Turns system sleep off (`pmset -a disablesleep 1`) for the calling app. The helper turns it back on by
    /// itself when the deadline passes (0 means no deadline), the battery drops below `minimumBattery` percent
    /// while unplugged, the Mac gets too hot, the app stops renewing its lease, or the connection closes.
    /// Calling it again updates the deadline and threshold. Replies (started, reason it did not start).
    func enableLidClosedMode(deadline: Double, minimumBattery: Int, reply: @escaping (Bool, String?) -> Void)

    /// Keeps lid-closed mode going for another lease. Replies false when it is no longer on for this caller.
    func renewLease(reply: @escaping (Bool) -> Void)

    /// Turns system sleep back on. Replies whether the setting is now cleared.
    func disableLidClosedMode(reply: @escaping (Bool) -> Void)

    /// Replies (system sleep disabled now, on for this caller, why the helper last turned it off by itself).
    func status(reply: @escaping (Bool, Bool, String?) -> Void)

    /// Clears the setting and exits; launchd starts the current helper binary again.
    func restartForUpdate()
}

enum CodeSigning {
    /// The team identifier this process is signed with, or nil when it is ad-hoc signed.
    static func ownTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess, let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// The extra clauses that only a Developer ID certificate satisfies (Apple's documented marker fields).
    private static let developerIDClauses =
        "certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    /// Whether this process is signed with a Developer ID certificate (a public release), not a development one.
    static func isDeveloperIDSigned() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic and \(developerIDClauses)" as CFString, [],
                                             &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// A code-signing requirement for the peer: the given identifier, an Apple-issued certificate, and the same
    /// team as this process. A Developer ID build (a public release) also requires a Developer ID peer, so a
    /// debuggable development build can't stand in for it. Nil when this process has no team (ad-hoc build):
    /// then nothing is trusted.
    static func requirement(forPeer identifier: String) -> String? {
        guard let team = ownTeamID(), !team.isEmpty else { return nil }
        var text = "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        if isDeveloperIDSigned() { text += " and \(developerIDClauses)" }
        return text
    }
}

struct BatteryReading {
    let percent: Int
    let onBattery: Bool
}

enum PowerState {
    /// The internal battery, or nil on a Mac without one.
    static func battery() -> BatteryReading? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let providing = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return BatteryReading(percent: current * 100 / max, onBattery: providing == kIOPSBatteryPowerValue)
        }
        return nil
    }

    static var tooHot: Bool {
        let state = ProcessInfo.processInfo.thermalState
        return state == .serious || state == .critical
    }

    static var lidClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? Bool) ?? false
    }

    /// The "SleepDisabled" setting from the kernel's power root, where `pmset -g` gets it. Starts no process, so it is
    /// cheap enough to check again and again.
    static var systemSleepDisabled: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? Bool) ?? false
    }

    /// The system "SleepDisabled" setting, as `pmset -g` shows it. Nil if pmset could not run.
    static func sleepDisabled() -> Bool? {
        guard let output = run("/usr/bin/pmset", ["-g"]).output else { return nil }
        for line in output.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.first == "SleepDisabled" { return parts.last == "1" }
        }
        return false
    }

    /// Why lid-closed mode must stop now, or nil when it may go on.
    static func cutoffReason(deadline: Date?, minimumBattery: Int, now: Date = Date()) -> String? {
        if let deadline, now >= deadline { return "the timer ended" }
        if let b = battery(), b.onBattery, b.percent < minimumBattery {
            return "the battery dropped below \(minimumBattery)% (\(b.percent)%)"
        }
        if tooHot { return "the Mac got too hot" }
        return nil
    }

    @discardableResult
    static func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, nil) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8))
    }
}
