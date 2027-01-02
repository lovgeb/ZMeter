import Foundation
import ZMeterCore

@MainActor
extension SessionExplorerWindowState {
    func configureForOptimize() {
        performBatchUpdate {
            mode = .optimize
        }
    }

    func clearSessionIDsFilter() {
        selectedSessionIDsFilter = nil
        selectedSessionIDsFilterLabel = nil
    }

    /// Switches from Optimize mode to Sessions mode filtered to the affected sessions
    /// for a transcript waste finding, sorted by estimated cost descending.
    func drillDownFromDiagnosticFinding(_ finding: TokenWasteFinding) {
        let ids = Set(finding.affectedSessionIDs)
        guard !ids.isEmpty else { return }
        performBatchUpdate {
            mode = .sessions
            searchText = ""
            selectedAgentID = nil
            selectedModelID = nil
            selectedProjectKey = nil
            selectedProjectName = nil
            selectedSessionIDsFilter = ids
            selectedSessionIDsFilterLabel = finding.title
            datePreset = .all
            sortField = .cost
            sortAscending = false
            selectedSessionID = nil
        }
    }
}
