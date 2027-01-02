import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class TokenWasteDiagnosticsDrillDownTests: XCTestCase {
    @MainActor
    func testDrillDownFromDiagnosticFindingSwitchesToSessionsFilteredByCostDescending() {
        let state = SessionExplorerWindowState(
            referenceDate: Date(timeIntervalSince1970: 1_798_500_000),
            calendar: Calendar(identifier: .gregorian)
        )
        state.mode = .optimize
        state.searchText = "stale-query"
        state.selectedAgentID = "codex"
        state.selectedModelID = "gpt-5-codex"
        state.selectedProjectKey = "demo#1234"
        state.selectedProjectName = "demo"

        let finding = TokenWasteFinding(
            id: TokenWasteFindingKind.repeatedFileRereads.rawValue,
            kind: .repeatedFileRereads,
            category: .transcriptWaste,
            severity: .high,
            title: "Repeated File Re-reads",
            summary: "Same files read repeatedly.",
            impactSubtitle: "2 sessions",
            remediationSteps: ["Use offset + limit."],
            affectedSessionIDs: ["claude-aaa", "claude-bbb"],
            estimatedWastedTokens: 50000,
            estimatedSavingsUSD: 3.50
        )

        state.drillDownFromDiagnosticFinding(finding)

        XCTAssertEqual(state.mode, .sessions)
        XCTAssertEqual(state.searchText, "")
        XCTAssertNil(state.selectedAgentID)
        XCTAssertNil(state.selectedModelID)
        XCTAssertNil(state.selectedProjectKey)
        XCTAssertEqual(state.selectedSessionIDsFilter, ["claude-aaa", "claude-bbb"])
        XCTAssertEqual(state.selectedSessionIDsFilterLabel, "Repeated File Re-reads")
        XCTAssertEqual(state.sortField, .cost)
        XCTAssertFalse(state.sortAscending)
        XCTAssertTrue(state.hasNonDateFilters)

        state.clearSessionIDsFilter()
        XCTAssertNil(state.selectedSessionIDsFilter)
        XCTAssertNil(state.selectedSessionIDsFilterLabel)
        XCTAssertFalse(state.hasNonDateFilters)
    }
}
