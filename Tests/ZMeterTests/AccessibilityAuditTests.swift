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
