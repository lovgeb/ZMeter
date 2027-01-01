import AppKit
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class AccessibilityAuditTests: XCTestCase {
    @MainActor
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

        let root = ProviderOutageBannerCard(
            status: status,
            now: anchor,
            onOpenStatusPage: {},
            onDismiss: {}
        )
        .environment(\.colorScheme, .dark)
        .padding(8)

        let (window, hosting) = hostView(root, width: ZMetrics.popoverWidth, height: 140)
        defer { window.orderOut(nil) }
        let labels = collectAccessibilityLabels(from: hosting)
        let expectedDismiss = AccessibilityDescriptors.dismissBannerLabel(subject: status.providerName)

        XCTAssertTrue(
            labels.contains(expectedDismiss),
            "Expected hosted ProviderOutageBannerCard to expose '\(expectedDismiss)'; found: \(labels)"
        )
    }

    @MainActor
    func testSharedAccessibilityModifiersExposeAppKitMetadata() {
        let root = VStack(alignment: .leading, spacing: 8) {
            Button("Claude Code") {}
                .buttonStyle(.plain)
                .accessibleQuotaHeader(provider: "Claude Code", isExpanded: true, chinese: false)

            Button("COST") {}
                .buttonStyle(.plain)
                .accessibleSortableHeader("COST", direction: .ascending, chinese: false)

            Button("Branches") {}
                .buttonStyle(.plain)
                .accessibleSelectablePill(isSelected: true, label: "Branches")

            Toggle("", isOn: .constant(true))
                .accessibleLabeledControl("Ollama")
                .toggleStyle(ZSwitchStyle())
        }
        .padding(10)

        let (window, hosting) = hostView(root, width: 320, height: 180)
        defer { window.orderOut(nil) }
        let labels = collectAccessibilityLabels(from: hosting)

        XCTAssertTrue(labels.contains("Claude Code"), "Missing quota header label; found: \(labels)")
        XCTAssertTrue(labels.contains("COST"), "Missing sortable header label; found: \(labels)")
        XCTAssertTrue(labels.contains("Branches"), "Missing selectable pill label; found: \(labels)")
        XCTAssertTrue(labels.contains("Ollama"), "Missing labeled toggle label; found: \(labels)")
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

    @MainActor
    private func hostView<V: View>(_ rootView: V, width: CGFloat, height: CGFloat) -> (NSWindow, NSHostingView<V>) {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = frame
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    @MainActor
    private func collectAccessibilityLabels(from root: AnyObject) -> [String] {
        var visited = Set<ObjectIdentifier>()
        var queue: [AnyObject] = [root]
        var labels: [String] = []
        var visitedCount = 0

        while !queue.isEmpty, visitedCount < 500 {
            let current = queue.removeFirst()
            let identifier = ObjectIdentifier(current)
            guard visited.insert(identifier).inserted else { continue }
            visitedCount += 1

            if let view = current as? NSView {
                if let label = view.accessibilityLabel(), !label.isEmpty {
                    labels.append(label)
                }
                if let title = view.accessibilityTitle(), !title.isEmpty {
                    labels.append(title)
                }
                if let children = view.accessibilityChildren() {
                    for child in children {
                        queue.append(child as AnyObject)
                    }
                }
                for subview in view.subviews {
                    queue.append(subview)
                }
            } else if let element = current as? NSAccessibilityProtocol {
                if let label = element.accessibilityLabel?() ?? nil, !label.isEmpty {
                    labels.append(label)
                }
                if let title = element.accessibilityTitle?() ?? nil, !title.isEmpty {
                    labels.append(title)
                }
                if let children = element.accessibilityChildren?() ?? nil {
                    for child in children {
                        queue.append(child as AnyObject)
                    }
                }
            }
        }
        return labels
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
