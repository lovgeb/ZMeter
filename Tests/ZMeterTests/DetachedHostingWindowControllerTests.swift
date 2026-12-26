import AppKit
import SwiftUI
import XCTest
@testable import ZMeter

private final class TestCustomDetachedWindow: NSWindow {}

@MainActor
final class DetachedHostingWindowControllerTests: XCTestCase {
    func testDetachedHostingWindowReusesWindowAndKeepsRootViewWhenDetachDisabled() throws {
        _ = NSApplication.shared
        var currentTitle = "Initial Title"
        var rootViewBuildCount = 0

        let controller = DetachedHostingWindowController(
            configuration: DetachedHostingWindowController.Configuration(
                title: { currentTitle },
                minSize: NSSize(width: 420, height: 320),
                initialSize: NSSize(width: 500, height: 400),
                detachesRootViewOnClose: false,
                makeRootView: {
                    rootViewBuildCount += 1
                    return AnyView(Text("Retained"))
                }
            )
        )

        XCTAssertNil(controller.window)
        XCTAssertFalse(controller.isRootViewAttached)
        controller.close()
        XCTAssertNil(controller.window)

        controller.show()
        let firstWindow = try XCTUnwrap(controller.window)
        XCTAssertEqual(firstWindow.title, "Initial Title")
        XCTAssertFalse(firstWindow.isReleasedWhenClosed)
        XCTAssertTrue(firstWindow.styleMask.contains(.titled))
        XCTAssertTrue(firstWindow.styleMask.contains(.closable))
        XCTAssertTrue(firstWindow.styleMask.contains(.miniaturizable))
        XCTAssertTrue(firstWindow.styleMask.contains(.resizable))
        XCTAssertEqual(firstWindow.minSize, NSSize(width: 420, height: 320))
        XCTAssertTrue(firstWindow.delegate === controller)
        XCTAssertTrue(controller.isRootViewAttached)
        XCTAssertEqual(rootViewBuildCount, 1)

        controller.close()
        XCTAssertTrue(controller.isRootViewAttached)

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: firstWindow))
        XCTAssertTrue(controller.isRootViewAttached)

        currentTitle = "Updated Title"
        controller.show()
        XCTAssertTrue(controller.window === firstWindow)
        XCTAssertEqual(firstWindow.title, "Updated Title")
        XCTAssertEqual(rootViewBuildCount, 1)

        controller.close()
    }

    func testDetachedHostingWindowDetachesAndReattachesRootViewWhenDetachEnabled() throws {
        _ = NSApplication.shared
        var rootViewBuildCount = 0

        let controller = DetachedHostingWindowController(
            configuration: DetachedHostingWindowController.Configuration(
                title: { "Detachable" },
                minSize: NSSize(width: 480, height: 360),
                initialSize: NSSize(width: 600, height: 480),
                detachesRootViewOnClose: true,
                makeRootView: {
                    rootViewBuildCount += 1
                    return AnyView(Text("Detachable \(rootViewBuildCount)"))
                }
            )
        )

        controller.show()
        let firstWindow = try XCTUnwrap(controller.window)
        XCTAssertTrue(controller.isRootViewAttached)
        XCTAssertEqual(rootViewBuildCount, 1)

        controller.close()
        XCTAssertFalse(controller.isRootViewAttached)
        controller.close()
        XCTAssertFalse(controller.isRootViewAttached)

        controller.show()
        XCTAssertTrue(controller.window === firstWindow)
        XCTAssertTrue(controller.isRootViewAttached)
        XCTAssertEqual(rootViewBuildCount, 2)

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: firstWindow))
        XCTAssertFalse(controller.isRootViewAttached)

        controller.show()
        XCTAssertTrue(controller.window === firstWindow)
        XCTAssertTrue(controller.isRootViewAttached)
        XCTAssertEqual(rootViewBuildCount, 3)

        controller.close()
    }

    func testDetachedHostingWindowUsesCustomWindowFactoryAndLifecycleHooks() throws {
        _ = NSApplication.shared
        var beforePresentCount = 0
        var didBecomeKeyCount = 0

        let controller = DetachedHostingWindowController(
            configuration: DetachedHostingWindowController.Configuration(
                title: { "Custom" },
                minSize: NSSize(width: 360, height: 280),
                initialSize: NSSize(width: 440, height: 340),
                detachesRootViewOnClose: true,
                makeWindow: { contentRect, styleMask in
                    TestCustomDetachedWindow(
                        contentRect: contentRect,
                        styleMask: styleMask,
                        backing: .buffered,
                        defer: false
                    )
                },
                onBeforePresent: {
                    beforePresentCount += 1
                },
                onDidBecomeKey: {
                    didBecomeKeyCount += 1
                },
                makeRootView: {
                    AnyView(Text("Custom"))
                }
            )
        )

        controller.show()
        let createdWindow = try XCTUnwrap(controller.window)
        XCTAssertTrue(createdWindow is TestCustomDetachedWindow)
        XCTAssertEqual(beforePresentCount, 1)

        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: createdWindow))
        XCTAssertEqual(didBecomeKeyCount, 1)

        controller.show()
        XCTAssertEqual(beforePresentCount, 2)

        controller.close()
    }
}
