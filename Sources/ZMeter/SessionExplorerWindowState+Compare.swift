import Foundation
import ZMeterCore

@MainActor
extension SessionExplorerWindowState {
    func configureForCompare(
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) {
        performBatchUpdate {
            mode = .compare
            applyComparePreset(.last7VsPrior7, referenceDate: referenceDate, calendar: calendar)
        }
    }

    func applyComparePreset(
        _ preset: ComparisonPreset,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) {
        performBatchUpdate {
            comparePreset = preset
            guard preset != .custom else { return }
            let resolved = preset.resolveRanges(referenceDate: referenceDate, calendar: calendar)
            compareRangeA = resolved.rangeA
            compareRangeB = resolved.rangeB
        }
    }

    func swapCompareRanges() {
        performBatchUpdate {
            let previousA = compareRangeA
            compareRangeA = compareRangeB
            compareRangeB = previousA
            comparePreset = .custom
        }
    }

    func updateCompareRangeA(start: Date, end: Date, calendar: Calendar = .current) {
        performBatchUpdate {
            compareRangeA = ComparisonDateRange.fromDates(start: start, end: end, calendar: calendar)
            comparePreset = .custom
        }
    }

    func updateCompareRangeB(start: Date, end: Date, calendar: Calendar = .current) {
        performBatchUpdate {
            compareRangeB = ComparisonDateRange.fromDates(start: start, end: end, calendar: calendar)
            comparePreset = .custom
        }
    }

    /// Switches from Compare mode to Sessions mode filtered to Range B and the chosen model,
    /// sorted by estimated cost descending.
    func drillDownFromModelMover(_ canonicalModel: String) {
        performBatchUpdate {
            mode = .sessions
            searchText = ""
            selectedAgentID = nil
            selectedModelID = canonicalModel
            selectedProjectKey = nil
            selectedProjectName = nil
            selectedSessionIDsFilter = nil
            selectedSessionIDsFilterLabel = nil
            datePreset = .customRange(startKey: compareRangeB.startKey, endKey: compareRangeB.endKey)
            sortField = .cost
            sortAscending = false
            selectedSessionID = nil
        }
    }

    /// Switches from Compare mode to Sessions mode filtered to Range B and the chosen project,
    /// sorted by estimated cost descending.
    func drillDownFromProjectMover(projectKey: String, projectName: String) {
        performBatchUpdate {
            mode = .sessions
            searchText = ""
            selectedAgentID = nil
            selectedModelID = nil
            selectedProjectKey = projectKey
            selectedProjectName = projectName
            selectedSessionIDsFilter = nil
            selectedSessionIDsFilterLabel = nil
            datePreset = .customRange(startKey: compareRangeB.startKey, endKey: compareRangeB.endKey)
            sortField = .cost
            sortAscending = false
            selectedSessionID = nil
        }
    }
}
