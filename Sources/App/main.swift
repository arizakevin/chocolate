import AppKit

// One copy at a time: a second launch hands over to the running copy (which then opens Settings) and quits.
let others = NSRunningApplication.runningApplications(withBundleIdentifier: ChocolateIDs.app)
    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
if let other = others.first {
    Log.app.notice("second launch: handing over to the running copy")
    if let url = other.bundleURL {
        let sent = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
            sent.signal()
        }
        _ = sent.wait(timeout: .now() + 2)
    }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
