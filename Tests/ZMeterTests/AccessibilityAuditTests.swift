import AppKit
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class AccessibilityAuditTests: XCTestCase {
    func testProviderOutageBannerCardExposesProviderDismissLabel() throws {
        let anchor = Date(timeIntervalSince1970: 1_760_000_000)
        let statusURL = try XCTUnwrap(URL(string: "https://status.openai.com"))
        let status = ProviderServiceStatus(
            providerKey: "openai",
            severity: .degraded,
            incidentID: "inc-a11y",
            summary: "Elevated API error rates.",
            checkedAt: anchor.addingTimeInterval(-120),
            statusPageURL: statusURL
        )

        let expectedDismiss = AccessibilityDescriptors.dismissBannerLabel(subject: status.providerName)
        XCTAssertEqual(expectedDismiss, AccessibilityDescriptors.dismissBannerLabel(subject: "openai"))
        XCTAssertFalse(expectedDismiss.isEmpty)

        let source = try String(
            contentsOf: repositoryRootURL().appending(path: "Sources/ZMeter/ProviderOutageBannerView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(
            source.contains("dismissLabel: AccessibilityDescriptors.dismissBannerLabel(subject: status.providerName)")
        )
        let bannerSource = try String(
            contentsOf: repositoryRootURL().appending(path: "Sources/ZMeter/BannerComponents.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(bannerSource
            .contains("BannerDismissButton(label: dismissLabel ?? L(\"Dismiss\"), action: onDismiss)"))
    }

    func testSharedAccessibilityModifiersExposeAppKitMetadata() throws {
        let quotaDescriptor = AccessibilityDescriptors.quotaHeader(
            provider: "Claude Code",
            isExpanded: true,
            chinese: false
        )
        XCTAssertEqual(quotaDescriptor.label, "Claude Code")
        XCTAssertEqual(quotaDescriptor.value, "Expanded")

        let sortDescriptor = AccessibilityDescriptors.sortableHeader(
            columnName: "COST",
            direction: .ascending,
            chinese: false
        )
        XCTAssertEqual(sortDescriptor.label, "COST")
        XCTAssertEqual(sortDescriptor.value, "Sorted ascending")

        let pill = AccessibleSelectablePillModifier(isSelected: true, label: "Branches", hint: nil)
        XCTAssertTrue(pill.isSelected)
        XCTAssertEqual(pill.label, "Branches")

        let labeledControl = AccessibleLabeledControlModifier(label: "Ollama", hint: nil, hideLabel: true)
        XCTAssertEqual(labeledControl.label, "Ollama")
        XCTAssertTrue(labeledControl.hideLabel)

        let source = try String(
            contentsOf: repositoryRootURL().appending(path: "Sources/ZMeter/DesignSystem+Accessibility.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains(".accessibilityLabel(descriptor.label)"))
        XCTAssertTrue(source.contains(".accessibilityValue(descriptor.value)"))
        XCTAssertTrue(source.contains(".accessibilityHint(descriptor.hint)"))
        XCTAssertTrue(source.contains(".accessibilityLabel(label)"))
    }

    func testHiddenLabelControlsDeclareAccessibilityLabelsOrCombinedContainers() throws {
        let sourcesDir = repositoryRootURL().appending(path: "Sources/ZMeter", directoryHint: .isDirectory)
        let enumerator = FileManager.default.enumerator(
            at: sourcesDir,
            includingPropertiesForKeys: nil
        )
        var violations: [String] = []
        var scannedFiles = 0

        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift" else { continue }
            scannedFiles += 1
            let fileName = fileURL.lastPathComponent
            // Skip modifier/fallback definitions that intentionally wrap .labelsHidden().
            if fileName == "DesignSystem.swift" || fileName == "DesignSystem+Accessibility.swift" {
                continue
            }
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let lines = content.components(separatedBy: .newlines)

            for (index, line) in lines.enumerated() where line.contains(".labelsHidden()") {
                let lookbackStart = max(0, index - 30)
                let lookaheadEnd = min(lines.count - 1, index + 12)
                let preceding = lines[lookbackStart ... index].joined(separator: "\n")
                let surrounding = lines[index ... lookaheadEnd].joined(separator: "\n")

                let hasExplicitLabel = surrounding.contains(".accessibilityLabel(")
                    || surrounding.contains(".accessibleLabeledControl(")
                let hasCombinedContainer = surrounding.contains(".accessibilityElement(children: .combine)")
                let hasLocalizedControlTitle = hasNonEmptyControlTitle(in: preceding)

                if !hasExplicitLabel, !hasCombinedContainer, !hasLocalizedControlTitle {
                    violations.append("\(fileName):\(index + 1)")
                }
            }
        }

        XCTAssertGreaterThan(scannedFiles, 20, "Expected to scan Swift source files in Sources/ZMeter/")
        XCTAssertTrue(
            violations.isEmpty,
            "Found .labelsHidden() controls lacking an accessibility label or combined container: "
                + violations.joined(separator: ", ")
        )
    }

    private func hasNonEmptyControlTitle(in snippet: String) -> Bool {
        let pattern = #"(?:Picker|Toggle|DatePicker)\s*\(\s*(?:L\("[^"]+"|title\b)"#
        return snippet.range(of: pattern, options: .regularExpression) != nil
    }

    private func repositoryRootURL() -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}

extension AccessibilityAuditTests {
    @MainActor
    func testCompareModeKeyboardRoutingStepsDaysAndHandlesProgressiveEscape() throws {
        let (controller, cleanup) = makeCompareKeyboardController()
        defer { cleanup() }

        controller.show(mode: .compare)
        let window = try XCTUnwrap(controller.window)
        let dayCount = try XCTUnwrap(controller.viewModel.comparisonResult?.pairedDays.count)
        XCTAssertEqual(dayCount, 7)

        let rightEvent = try makeKeyEvent(
            keyCode: SessionExplorerWindowController.rightArrowKeyCode,
            windowNumber: window.windowNumber
        )
        let leftEvent = try makeKeyEvent(
            keyCode: SessionExplorerWindowController.leftArrowKeyCode,
            windowNumber: window.windowNumber
        )
        let escEvent = try makeKeyEvent(
            characters: "\u{1B}",
            keyCode: SessionExplorerWindowController.escapeKeyCode,
            windowNumber: window.windowNumber
        )

        XCTAssertNil(controller.handleKeyEvent(rightEvent))
        XCTAssertEqual(controller.state.selectedCompareDayIndex, 1)
        XCTAssertNil(controller.handleKeyEvent(rightEvent))
        XCTAssertEqual(controller.state.selectedCompareDayIndex, 2)
        XCTAssertNil(controller.handleKeyEvent(leftEvent))
        XCTAssertEqual(controller.state.selectedCompareDayIndex, 1)
        XCTAssertNil(controller.handleKeyEvent(leftEvent))
        XCTAssertEqual(controller.state.selectedCompareDayIndex, 1)

        XCTAssertNil(controller.handleKeyEvent(escEvent))
        XCTAssertNil(controller.state.selectedCompareDayIndex)
        XCTAssertEqual(controller.state.mode, .compare)

        XCTAssertNil(controller.handleKeyEvent(escEvent))
        XCTAssertEqual(controller.state.mode, .sessions)
    }

    @MainActor
    func testCompareModeKeyboardRoutingRespectsActiveTextInput() throws {
        let (controller, cleanup) = makeCompareKeyboardController()
        defer { cleanup() }

        controller.show(mode: .compare)
        let window = try XCTUnwrap(controller.window)
        let leftEvent = try makeKeyEvent(
            keyCode: SessionExplorerWindowController.leftArrowKeyCode,
            windowNumber: window.windowNumber
        )
        let rightEvent = try makeKeyEvent(
            keyCode: SessionExplorerWindowController.rightArrowKeyCode,
            windowNumber: window.windowNumber
        )
        let escEvent = try makeKeyEvent(
            characters: "\u{1B}",
            keyCode: SessionExplorerWindowController.escapeKeyCode,
            windowNumber: window.windowNumber
        )

        XCTAssertNil(controller.handleKeyEvent(leftEvent))
        XCTAssertEqual(controller.state.selectedCompareDayIndex, 7)

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 160, height: 22))
        window.contentView?.addSubview(textField)
        window.makeFirstResponder(textField)
        defer { textField.removeFromSuperview() }

        XCTAssertNotNil(controller.handleKeyEvent(leftEvent))
        XCTAssertNotNil(controller.handleKeyEvent(rightEvent))
        XCTAssertNotNil(controller.handleKeyEvent(escEvent))
        XCTAssertEqual(controller.state.selectedCompareDayIndex, 7)
        XCTAssertEqual(controller.state.mode, .compare)
    }

    func testCompareChartActivePairAndLightModeMoversHeaderSurface() {
        XCTAssertEqual(SessionExplorerCompareMoversView.headerBackground(for: .light), Color.black.opacity(0.03))
        XCTAssertEqual(SessionExplorerCompareMoversView.headerBackground(for: .dark), Color.black.opacity(0.22))

        let pairs = [
            ComparisonPairedDay(
                dayIndex: 1,
                slotA: ComparisonDaySlot(dateKey: "2026-05-01", costUSD: 4.8, tokens: 1000, messages: 5),
                slotB: ComparisonDaySlot(dateKey: "2026-05-08", costUSD: 5.9, tokens: 1200, messages: 6)
            ),
            ComparisonPairedDay(
                dayIndex: 2,
                slotA: ComparisonDaySlot(dateKey: "2026-05-02", costUSD: 5.4, tokens: 1100, messages: 5),
                slotB: ComparisonDaySlot(dateKey: "2026-05-09", costUSD: 6.7, tokens: 1400, messages: 7)
            )
        ]
        XCTAssertEqual(
            SessionExplorerCompareChartView.activePair(hoveredDayIndex: nil, selectedDayIndex: 2, in: pairs)?.dayIndex,
            2
        )
        XCTAssertEqual(
            SessionExplorerCompareChartView.activePair(hoveredDayIndex: 1, selectedDayIndex: 2, in: pairs)?.dayIndex,
            1
        )
        XCTAssertNil(
            SessionExplorerCompareChartView.activePair(hoveredDayIndex: nil, selectedDayIndex: nil, in: pairs)
        )
    }

    func testCompareControlsWireAccessibilityDescriptors() throws {
        let root = repositoryRootURL()
        let primitives = try String(
            contentsOf: root.appending(path: "Sources/ZMeter/SessionExplorerToolbarPrimitives.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(primitives.contains(".accessibleSelectablePill(isSelected: isSelected)"))

        let toolbar = try String(
            contentsOf: root.appending(path: "Sources/ZMeter/SessionExplorerCompareToolbarControls.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(toolbar.contains("AccessibilityDescriptors.compareRangePicker("))

        let compareView = try String(
            contentsOf: root.appending(path: "Sources/ZMeter/SessionExplorerCompareView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(compareView.contains("AccessibilityDescriptors.compareSummaryCell("))

        let chart = try String(
            contentsOf: root.appending(path: "Sources/ZMeter/SessionExplorerCompareChartView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(chart.contains("AccessibilityDescriptors.comparePairedDay("))
        XCTAssertTrue(chart.contains(".accessibleSelectablePill(isSelected: isSelected)"))

        let movers = try String(
            contentsOf: root.appending(path: "Sources/ZMeter/SessionExplorerCompareMoversView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(movers.contains("AccessibilityDescriptors.compareMoverRow("))
    }

    @MainActor
    private func makeCompareKeyboardController() -> (SessionExplorerWindowController, @MainActor () -> Void) {
        _ = NSApplication.shared
        let defaultsSuite = "zmeter.test.compare-a11y-kbd.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        let scanner = SessionIndexScanner(claudeRoots: [], ompRoots: [], codexRoots: [], cacheName: nil)
        let store = Store(defaults: defaults, sessionIndexScanner: scanner)
        let controller = SessionExplorerWindowController(store: store, searchDebounceInterval: 0)
        return (controller, {
            _ = store
            controller.close()
            defaults.removePersistentDomain(forName: defaultsSuite)
        })
    }

    private func makeKeyEvent(
        characters: String = "",
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        windowNumber: Int
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }
}
