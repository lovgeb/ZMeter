import AppKit
import SwiftUI

/// Reusable `NSWindow` + `NSHostingController<AnyView>` lifecycle coordinator
/// for detached macOS windows (such as Settings and Subscription Ledger).
/// Keeps the window instance alive across close/reopen (`isReleasedWhenClosed = false`)
/// and optionally detaches the SwiftUI root view on close so background updates stop.
@MainActor
final class DetachedHostingWindowController: NSObject, NSWindowDelegate {
    struct Configuration {
        let title: @MainActor () -> String
        let minSize: NSSize
        let initialSize: NSSize
        let detachesRootViewOnClose: Bool
        var usesContentMinSize: Bool = false
        var makeWindow: (@MainActor (NSRect, NSWindow.StyleMask) -> NSWindow)?
        var onBeforePresent: (@MainActor () -> Void)?
        var onDidBecomeKey: (@MainActor () -> Void)?
        var onWillClose: (@MainActor () -> Void)?
        let makeRootView: @MainActor () -> AnyView
    }

    private let configuration: Configuration
    var configureWindow: (@MainActor (NSWindow) -> Void)?
    private(set) var window: NSWindow?
    private var hostingController: NSHostingController<AnyView>?
    private(set) var isRootViewAttached = false

    init(configuration: Configuration) {
        self.configuration = configuration
        super.init()
    }

    func show() {
        let targetWindow = ensureWindow()
        attachRootViewIfNeeded()
        targetWindow.title = configuration.title()
        targetWindow.animationBehavior = ZMotion.shouldReduce(false) ? .none : .documentWindow
        if targetWindow.isMiniaturized {
            targetWindow.deminiaturize(nil)
        }
        configuration.onBeforePresent?()
        targetWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        configuration.onWillClose?()
        detachRootViewIfConfigured()
        window?.orderOut(nil)
    }

    func windowWillClose(_: Notification) {
        configuration.onWillClose?()
        detachRootViewIfConfigured()
    }

    func windowDidBecomeKey(_: Notification) {
        configuration.onDidBecomeKey?()
    }

    private func attachRootViewIfNeeded() {
        guard !isRootViewAttached else { return }
        hostingController?.rootView = configuration.makeRootView()
        isRootViewAttached = true
    }

    private func detachRootViewIfConfigured() {
        guard configuration.detachesRootViewOnClose, isRootViewAttached else { return }
        hostingController?.rootView = AnyView(EmptyView())
        hostingController?.view.layoutSubtreeIfNeeded()
        isRootViewAttached = false
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let contentRect = NSRect(origin: .zero, size: configuration.initialSize)
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let newWindow = configuration.makeWindow?(contentRect, styleMask) ?? NSWindow(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        newWindow.title = configuration.title()
        if configuration.usesContentMinSize {
            newWindow.contentMinSize = configuration.minSize
        } else {
            newWindow.minSize = configuration.minSize
        }
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self

        let hosting = NSHostingController(rootView: configuration.makeRootView())
        if configuration.usesContentMinSize {
            hosting.sizingOptions = [.minSize]
        }
        newWindow.contentViewController = hosting
        configureWindow?(newWindow)
        if configuration.usesContentMinSize {
            newWindow.contentMinSize = configuration.minSize
            newWindow.setContentSize(configuration.initialSize)
        }
        newWindow.center()

        hostingController = hosting
        isRootViewAttached = true
        window = newWindow
        return newWindow
    }
}
