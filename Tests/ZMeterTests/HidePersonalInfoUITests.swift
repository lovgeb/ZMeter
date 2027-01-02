import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class HidePersonalInfoUITests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_770_000_000)

    private func makeSampleQuotas() -> [ProviderQuota] {
        [
            HidePersonalInfoTests.makeQuota(
                provider: "Claude", canonicalKey: "claude", accountKey: "claude", accountLabel: "Work", plan: "Max 20x"
            ),
            HidePersonalInfoTests.makeQuota(
                provider: "Claude",
                canonicalKey: "claude",
                accountKey: "claude::personal",
                accountLabel: "Personal",
                plan: "Pro"
            )
        ]
    }

    func testDashboardOtherQuotaTooltipRedaction() {
        let allQuotas = makeSampleQuotas()
        let claudeWork = allQuotas[0]

        let unredacted = DashboardView.otherQuotaTooltip(
            claudeWork, allQuotas: allQuotas, hidePersonalInfo: false, now: fixedNow, chinese: false
        )
        XCTAssertTrue(unredacted.contains("Claude (Work) · Max 20x"))

        let redacted = DashboardView.otherQuotaTooltip(
            claudeWork, allQuotas: allQuotas, hidePersonalInfo: true, now: fixedNow, chinese: false
        )
        XCTAssertTrue(redacted.contains("Claude #1"))
        XCTAssertFalse(redacted.contains("Work"))
        XCTAssertFalse(redacted.contains("Max 20x"))
    }

    func testStatusBarAccessibilityRedaction() {
        let allQuotas = makeSampleQuotas()
        let claudeWork = allQuotas[0]
        let limiting = LimitingQuotaSelection(
            providerKey: claudeWork.accountKey,
            providerName: claudeWork.displayTitle,
            window: .session,
            tier: .remainingPercent,
            remainingPercent: 72,
            resetsAt: nil,
            projectedDepletionDate: nil,
            projectedDepletionInterval: nil,
            assessment: nil
        )
        let redactedVoiceOver = StatusBarView.accessibilityText(
            tokens: "12K",
            quotas: allQuotas,
            allQuotas: allQuotas,
            hidePersonalInfo: true,
            limitingSelection: limiting,
            now: fixedNow,
            chinese: false
        )
        XCTAssertTrue(redactedVoiceOver.contains("limiting Claude #1 5h"))
        XCTAssertTrue(redactedVoiceOver.contains("Claude #1"))
        XCTAssertTrue(redactedVoiceOver.contains("Claude #2"))
        XCTAssertFalse(redactedVoiceOver.contains("Work"))
        XCTAssertFalse(redactedVoiceOver.contains("Personal"))
        XCTAssertFalse(redactedVoiceOver.contains("Max 20x"))
    }

    @MainActor
    func testAppDelegateStatusTooltipRedaction() {
        let allQuotas = makeSampleQuotas()
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 48200), contributions: [])
        )

        let tooltipOff = AppDelegate.statusTooltip(
            snapshot: snapshot, installedInventory: nil, statusBarQuotas: allQuotas, activeQuotas: allQuotas,
            statusBarStyle: .rings, allQuotas: allQuotas, hidePersonalInfo: false, chinese: false, now: fixedNow
        )
        XCTAssertTrue(tooltipOff.contains("Claude (Work) · Max 20x"))
        XCTAssertTrue(tooltipOff.contains("Claude (Personal) · Pro"))

        let tooltipOn = AppDelegate.statusTooltip(
            snapshot: snapshot, installedInventory: nil, statusBarQuotas: allQuotas, activeQuotas: allQuotas,
            statusBarStyle: .rings, allQuotas: allQuotas, hidePersonalInfo: true, chinese: false, now: fixedNow
        )
        XCTAssertTrue(tooltipOn.contains("Claude #1"))
        XCTAssertTrue(tooltipOn.contains("Claude #2"))
        XCTAssertFalse(tooltipOn.contains("Work"))
        XCTAssertFalse(tooltipOn.contains("Personal"))
        XCTAssertFalse(tooltipOn.contains("Max 20x"))
        XCTAssertFalse(tooltipOn.contains("Pro"))
    }

    @MainActor
    func testHidePersonalInfoContextMenuItemStates() {
        let offItem = AppDelegate.makeHidePersonalInfoMenuItem(isHidden: false, chinese: false)
        XCTAssertEqual(offItem.title, "Hide personal info")
        XCTAssertEqual(offItem.state, .off)
        XCTAssertTrue(offItem.isEnabled)

        let onItem = AppDelegate.makeHidePersonalInfoMenuItem(isHidden: true, chinese: true)
        XCTAssertEqual(onItem.title, "隐藏个人信息")
        XCTAssertEqual(onItem.state, .on)
        XCTAssertTrue(onItem.isEnabled)
    }

    func testSessionExplorerToolbarRedaction() {
        XCTAssertEqual(
            SessionExplorerToolbarView.projectFilterPillLabel(
                projectKey: "repo-secret",
                selectedProjectName: "acme-internal",
                hidePersonalInfo: false,
                chinese: false
            ),
            "acme-internal"
        )
        XCTAssertEqual(
            SessionExplorerToolbarView.projectFilterPillLabel(
                projectKey: "repo-secret",
                selectedProjectName: "acme-internal",
                hidePersonalInfo: true,
                chinese: false
            ),
            "Project 1"
        )
        XCTAssertEqual(
            SessionExplorerToolbarView.projectFilterPillLabel(
                projectKey: ProjectPeriodUsage.unattributedID,
                selectedProjectName: "Unattributed",
                hidePersonalInfo: true,
                chinese: false
            ),
            "Unattributed"
        )
    }

    func testSessionExplorerInspectorRedaction() {
        let session = IndexedSession(
            id: "sess-1",
            agentID: "claude",
            dayKey: "2026-01-01",
            startedAt: fixedNow,
            endedAt: fixedNow.addingTimeInterval(600),
            primaryModel: "claude-sonnet-4",
            modelsUsed: ["claude-sonnet-4"],
            projectKey: "repo-secret",
            projectName: "acme-internal",
            gitBranch: "feat/private-billing"
        )
        XCTAssertEqual(
            SessionExplorerInspectorView.displayedProjectName(for: session, hidePersonalInfo: false, chinese: false),
            "acme-internal"
        )
        XCTAssertEqual(
            SessionExplorerInspectorView.displayedGitBranch(for: session, hidePersonalInfo: false, chinese: false),
            "feat/private-billing"
        )
        XCTAssertEqual(
            SessionExplorerInspectorView.displayedProjectName(for: session, hidePersonalInfo: true, chinese: false),
            "Project 1"
        )
        XCTAssertEqual(
            SessionExplorerInspectorView.displayedGitBranch(for: session, hidePersonalInfo: true, chinese: false),
            "Branch 1"
        )
        XCTAssertEqual(
            SessionExplorerInspectorView.displayedGitBranch(for: session, hidePersonalInfo: true, chinese: true),
            "分支 1"
        )
    }

    func testSessionExplorerCompareMoverRedaction() {
        let mover = ComparisonMover(
            id: "repo-secret",
            displayName: "acme-internal",
            costA: 1.0,
            costB: 2.5,
            tokensA: 1000,
            tokensB: 2500
        )
        let unattributedMover = ComparisonMover(
            id: ProjectPeriodUsage.unattributedID,
            displayName: "Unattributed",
            costA: 0.5,
            costB: 0.8,
            tokensA: 500,
            tokensB: 800
        )
        XCTAssertEqual(
            SessionExplorerCompareMoversView.displayedProjectMoverName(
                mover,
                position: 2,
                hidePersonalInfo: false,
                chinese: false
            ),
            "acme-internal"
        )
        XCTAssertEqual(
            SessionExplorerCompareMoversView.displayedProjectMoverName(
                mover,
                position: 2,
                hidePersonalInfo: true,
                chinese: false
            ),
            "Project 2"
        )
        XCTAssertEqual(
            SessionExplorerCompareMoversView.displayedProjectMoverName(
                unattributedMover,
                position: 1,
                hidePersonalInfo: true,
                chinese: false
            ),
            "Unattributed"
        )
    }

    @MainActor
    func testSessionExplorerViewModelSubscribesToHidePersonalInfo() {
        let suiteName = "com.zmeter.tests.session-explorer-privacy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let scanner = SessionIndexScanner(claudeRoots: [], ompRoots: [], codexRoots: [], cacheName: nil)
        let store = Store(defaults: defaults, sessionIndexScanner: scanner)
        let state = SessionExplorerWindowState()
        let viewModel = SessionExplorerViewModel(state: state)
        viewModel.bind(to: store)
        defer { viewModel.unbind() }

        XCTAssertFalse(viewModel.hidePersonalInfo)

        store.setHidePersonalInfo(true)
        XCTAssertTrue(viewModel.hidePersonalInfo)

        store.setHidePersonalInfo(false)
        XCTAssertFalse(viewModel.hidePersonalInfo)
    }
}
