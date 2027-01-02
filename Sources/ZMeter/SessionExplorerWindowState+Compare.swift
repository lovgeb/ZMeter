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
            selectedCompareDayIndex = nil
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
            selectedCompareDayIndex = nil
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
            selectedCompareDayIndex = nil
        }
    }

    func updateCompareRangeA(start: Date, end: Date, calendar: Calendar = .current) {
        performBatchUpdate {
            compareRangeA = ComparisonDateRange.fromDates(start: start, end: end, calendar: calendar)
            comparePreset = .custom
            selectedCompareDayIndex = nil
        }
    }

    func updateCompareRangeB(start: Date, end: Date, calendar: Calendar = .current) {
        performBatchUpdate {
            compareRangeB = ComparisonDateRange.fromDates(start: start, end: end, calendar: calendar)
            comparePreset = .custom
            selectedCompareDayIndex = nil
        }
    }

    func toggleCompareDay(_ dayIndex: Int) {
        selectedCompareDayIndex = selectedCompareDayIndex == dayIndex ? nil : dayIndex
    }

    func clearCompareDaySelection() {
        selectedCompareDayIndex = nil
    }

    func moveCompareDaySelection(by delta: Int, in pairedDays: [ComparisonPairedDay]) {
        guard !pairedDays.isEmpty else {
            selectedCompareDayIndex = nil
            return
        }
        if let current = selectedCompareDayIndex,
           let currentIndex = pairedDays.firstIndex(where: { $0.dayIndex == current })
        {
            let nextIndex = max(0, min(pairedDays.count - 1, currentIndex + delta))
            selectedCompareDayIndex = pairedDays[nextIndex].dayIndex
            return
        }
        selectedCompareDayIndex = delta >= 0 ? pairedDays.first?.dayIndex : pairedDays.last?.dayIndex
    }

    /// Switches from Compare mode to Sessions mode filtered to Range B and the chosen model,
    /// sorted by estimated cost descending.
    func drillDownFromModelMover(_ canonicalModel: String) {
        performBatchUpdate {
            mode = .sessions
            selectedCompareDayIndex = nil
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
            selectedCompareDayIndex = nil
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
