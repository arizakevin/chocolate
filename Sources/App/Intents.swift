import AppIntents

/// Shortcuts actions. They run inside Chocolate, which Shortcuts starts in the background if needed.
struct KeepAwakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Keep Mac Awake"
    static let description = IntentDescription("Keeps the Mac awake with Chocolate, until turned off or for a number of minutes.")

    @Parameter(title: "Minutes", description: "Leave empty to keep the Mac awake until turned off.")
    var minutes: Int?

    @Parameter(title: "Lid closed", description: "On: also stay awake with the lid closed. Off: not. Empty: keep the current setting.")
    var lidClosed: Bool?

    static var parameterSummary: some ParameterSummary {
        Summary("Keep Mac awake for \(\.$minutes) minutes") {
            \.$lidClosed
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let (minutes, lidClosed) = (self.minutes, self.lidClosed)
        let line = await MainActor.run { () -> String in
            let awake = AwakeController.shared
            if let lidClosed { awake.setLidClosedWanted(lidClosed) }
            let end = minutes.flatMap { $0 > 0 ? Date().addingTimeInterval(Double($0) * 60) : nil }
            awake.start(until: end)
            return awake.statusLine
        }
        return .result(value: line, dialog: "\(line)")
    }
}

struct TurnOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off Chocolate"
    static let description = IntentDescription("Lets the Mac sleep as usual again.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run { AwakeController.shared.stop() }
        return .result(dialog: "The Mac sleeps as usual again.")
    }
}

struct IsAwakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Is Chocolate On"
    static let description = IntentDescription("Whether Chocolate is keeping the Mac awake now.")

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let (on, line) = await MainActor.run { (AwakeController.shared.isActive, AwakeController.shared.statusLine) }
        return .result(value: on, dialog: "\(line)")
    }
}

struct ChocolateShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: KeepAwakeIntent(), phrases: ["Keep my Mac awake with \(.applicationName)",
                                                        "Start \(.applicationName)"],
                    shortTitle: "Keep Mac Awake", systemImageName: "cup.and.heat.waves.fill")
        AppShortcut(intent: TurnOffIntent(), phrases: ["Turn off \(.applicationName)", "Stop \(.applicationName)"],
                    shortTitle: "Turn Off", systemImageName: "cup.and.saucer")
        AppShortcut(intent: IsAwakeIntent(), phrases: ["Is \(.applicationName) on"],
                    shortTitle: "Is Chocolate On", systemImageName: "questionmark.circle")
    }
}
