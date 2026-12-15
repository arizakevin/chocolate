import AppKit
import CoreGraphics

/// What can start a session by itself: chosen apps running, the power adapter, an external display.
enum AutoTriggers {
    /// Why a session should run now, for example "while Google Drive is running", or nil.
    static func currentReason() -> String? {
        let defaults = UserDefaults.standard
        let wanted = Set(defaults.stringArray(forKey: Prefs.autoApps) ?? [])
        if !wanted.isEmpty,
           let app = NSWorkspace.shared.runningApplications.first(where: {
               !$0.isTerminated && $0.bundleIdentifier.map(wanted.contains) == true
           }) {
            return "while \(app.localizedName ?? app.bundleIdentifier ?? "an app") is running"
        }
        if defaults.bool(forKey: Prefs.autoOnPower), onPowerAdapter { return "while on the power adapter" }
        if defaults.bool(forKey: Prefs.autoExternalDisplay), ScreenLock.externalDisplayConnected {
            return "while an external display is connected"
        }
        return nil
    }

    static var anyEnabled: Bool {
        let defaults = UserDefaults.standard
        return !(defaults.stringArray(forKey: Prefs.autoApps) ?? []).isEmpty
            || defaults.bool(forKey: Prefs.autoOnPower) || defaults.bool(forKey: Prefs.autoExternalDisplay)
    }

    /// A Mac without a battery is always on power.
    static var onPowerAdapter: Bool {
        guard let battery = PowerState.battery() else { return true }
        return !battery.onBattery
    }

    static func appName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

extension ScreenLock {
    static var externalDisplayConnected: Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }
}

/// One past session, for the history in Settings.
struct SessionRecord: Codable, Identifiable {
    var id: Date { start }
    let start: Date
    let end: Date
    /// How it ran: "until turned off", "for 4 h", "until rsync exits", "automatically while …".
    let how: String
    let lidClosed: Bool
    /// Why it ended: "turned off", "the timer ended", "Espresso quit", …
    let ended: String

    var duration: String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = end.timeIntervalSince(start) >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: end.timeIntervalSince(start)) ?? ""
    }
}

/// The last sessions, kept in ~/Library/Application Support/Espresso/history.json.
@MainActor
final class SessionHistory: ObservableObject {
    static let shared = SessionHistory()
    static let limit = 100

    @Published private(set) var records: [SessionRecord] = []

    private let file: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Espresso/history.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([SessionRecord].self, from: data) {
            records = saved
        }
    }

    func add(_ record: SessionRecord) {
        records.insert(record, at: 0)
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
        save()
    }

    func clear() {
        records.removeAll()
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(records).write(to: file, options: .atomic)
        } catch {
            Log.app.error("could not save the history: \(error.localizedDescription, privacy: .public)")
        }
    }
}
