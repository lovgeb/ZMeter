import AppKit

MainActor.assumeIsolated {
    setbuf(stdout, nil)
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
