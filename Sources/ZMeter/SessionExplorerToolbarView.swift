import AppKit
import SwiftUI
import ZMeterCore

/// Top search, filter, sort, and CSV export toolbar for the detached Session Explorer window.
struct SessionExplorerToolbarView: View {
    @ObservedObject var state: SessionExplorerWindowState
    var isSearchFocused: FocusState<Bool>.Binding
    let visibleSessions: [IndexedSession]
    let agentOptions: [String]
    let modelOptions: [String]
    let isRefreshing: Bool
    var isScanningOptimize = false
    let currencyContext: CurrencyDisplayContext
    var hidePersonalInfo: Bool = false
    let paneBorder: Color
    var availableWidth: CGFloat = 1200
    var referenceDate = Date()
    var calendar: Calendar = .current
    var onRefreshIndex: () -> Void = {}
    var onRescanOptimize: () -> Void = {}
    var onExported: (URL, Int) -> Void = { _, _ in }

    static func projectFilterPillLabel(
        projectKey: String,
        selectedProjectName: String?,
        hidePersonalInfo: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        let rawLabel = selectedProjectName ?? projectKey
        return PersonalInfoRedaction.projectLabel(
            rawLabel,
            isUnattributed: projectKey == ProjectPeriodUsage.unattributedID,
            position: 1,
            hidePersonalInfo: hidePersonalInfo,
            chinese: chinese
        )
    }

    static func handleCSVExportResult(
        url: URL?,
        sessionCount: Int,
        onExported: (URL, Int) -> Void
    ) {
        guard let url else { return }
        onExported(url, sessionCount)
    }

    @Environment(\.colorScheme) private var colorScheme

    private var usesTwoRowLayout: Bool {
        let projectPillExtra = state.selectedProjectKey != nil ? 120 : 0
        let singleRowThreshold = CGFloat(980 + max(0, agentOptions.count - 2) * 85 + projectPillExtra)
        return availableWidth < singleRowThreshold
    }

    var body: some View {
        Group {
            if state.mode == .compare {
                HStack(spacing: 10) {
                    SessionExplorerModeSwitcher(mode: $state.mode, paneBorder: paneBorder)
                    SessionExplorerCompareToolbarControls(
                        state: state,
                        referenceDate: referenceDate,
                        calendar: calendar,
                        paneBorder: paneBorder
                    )
                }
            } else if state.mode == .optimize {
                HStack(spacing: 10) {
                    SessionExplorerModeSwitcher(mode: $state.mode, paneBorder: paneBorder)
                    SessionExplorerOptimizeToolbarControls(
                        state: state,
                        isScanning: isScanningOptimize,
                        paneBorder: paneBorder,
                        onRescan: onRescanOptimize
                    )
                }
            } else if usesTwoRowLayout {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        leadingPrimaryControls
                        Spacer(minLength: 4)
                        trailingActionControls
                    }
                    HStack(spacing: 8) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            agentFilterBar
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        secondaryFilterControls
                        Spacer(minLength: 0)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    leadingPrimaryControls
                    agentFilterBar
                    secondaryFilterControls
                    Spacer(minLength: 4)
                    trailingActionControls
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            colorScheme == .dark
                ? Color(red: 0.106, green: 0.106, blue: 0.114)
                : Color(nsColor: .underPageBackgroundColor)
        )
    }

    @ViewBuilder
    private var leadingPrimaryControls: some View {
        SessionExplorerModeSwitcher(mode: $state.mode, paneBorder: paneBorder)
        searchField
    }

    @ViewBuilder
    private var secondaryFilterControls: some View {
        if !modelOptions.isEmpty {
            modelFilterMenu
        }
        if let projectKey = state.selectedProjectKey, !projectKey.isEmpty {
            projectFilterPill(
                label: Self.projectFilterPillLabel(
                    projectKey: projectKey,
                    selectedProjectName: state.selectedProjectName,
                    hidePersonalInfo: hidePersonalInfo
                )
            )
        }
        if let sessionIDs = state.selectedSessionIDsFilter, !sessionIDs.isEmpty {
            sessionIDsFilterPill(
                label: state.selectedSessionIDsFilterLabel ?? L("Optimize"),
                count: sessionIDs.count
            )
        }
        dateFilterControl
    }

    @ViewBuilder
    private var trailingActionControls: some View {
        sortMenu
        exportCSVButton
        refreshButton
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(L("Search sessions ( / )"), text: $state.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused(isSearchFocused)
                .frame(minWidth: 150, maxWidth: usesTwoRowLayout ? 280 : 210)
            if !state.searchText.isEmpty {
                Button {
                    state.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Clear search"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.35) : Color.black.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isSearchFocused.wrappedValue ? Color.orange.opacity(0.85) : paneBorder,
                    lineWidth: isSearchFocused.wrappedValue ? 1 : 0.6
                )
        }
    }

    private var agentFilterBar: some View {
        let options: [SessionExplorerSegmentedControl<String?>.Option] =
            [.init(title: L("All"), value: nil)]
                + agentOptions.map { .init(title: AgentNaming.displayName(for: $0), value: $0) }
        return SessionExplorerSegmentedControl(
            selection: $state.selectedAgentID,
            options: options,
            paneBorder: paneBorder
        )
    }

    private var modelFilterMenu: some View {
        SessionExplorerToolbarMenu(
            title: state.selectedModelID ?? L("All models"),
            isEmphasized: state.selectedModelID != nil,
            paneBorder: paneBorder
        ) {
            Button(L("All models")) {
                state.selectedModelID = nil
            }
            Divider()
            ForEach(modelOptions, id: \.self) { model in
                Button(model) {
                    state.selectedModelID = model
                }
            }
        }
    }
}

private extension SessionExplorerToolbarView {
    func projectFilterPill(label: String) -> some View {
        SessionExplorerDismissibleFilterPill(
            label: label,
            leadingSystemImage: "folder",
            truncationMode: .middle,
            maxLabelWidth: 160,
            dismissAccessibilityLabel: L("Clear project filter")
        ) {
            state.clearProjectFilter()
        }
    }

    func sessionIDsFilterPill(label: String, count: Int) -> some View {
        SessionExplorerDismissibleFilterPill(
            label: "\(label) (\(count))",
            leadingSystemImage: "wand.and.stars",
            truncationMode: .tail,
            maxLabelWidth: 190,
            dismissAccessibilityLabel: L("Clear diagnostic session filter")
        ) {
            state.clearSessionIDsFilter()
        }
    }

    @ViewBuilder
    var dateFilterControl: some View {
        switch state.datePreset {
        case let .day(dayKey):
            SessionExplorerDismissibleFilterPill(
                label: Fmt.shortDay(dayKey, includeYear: true),
                usesMonospacedDigits: true,
                dismissAccessibilityLabel: L("Clear date filter")
            ) {
                state.datePreset = .all
            }
        case let .customRange(startKey, endKey):
            SessionExplorerDismissibleFilterPill(
                label: ComparePalette.formatRange(ComparisonDateRange(startKey: startKey, endKey: endKey)),
                usesMonospacedDigits: true,
                dismissAccessibilityLabel: L("Clear date filter")
            ) {
                state.datePreset = .all
            }
        default:
            SessionExplorerToolbarMenu(
                title: datePresetLabel,
                isEmphasized: false,
                paneBorder: paneBorder
            ) {
                Button(L("All Dates")) { state.datePreset = .all }
                Button(L("Last 7 Days")) { state.datePreset = .last7Days }
                Button(L("Last 30 Days")) { state.datePreset = .last30Days }
            }
        }
    }

    var datePresetLabel: String {
        switch state.datePreset {
        case .all: L("All Dates")
        case let .day(dayKey): Fmt.shortDay(dayKey, includeYear: true)
        case let .customRange(startKey, endKey):
            ComparePalette.formatRange(ComparisonDateRange(startKey: startKey, endKey: endKey))
        case .last7Days: L("Last 7 Days")
        case .last30Days: L("Last 30 Days")
        }
    }

    var sortMenu: some View {
        SessionExplorerToolbarMenu(
            title: "\(sortLabel(state.sortField)) \(state.sortAscending ? "↑" : "↓")",
            paneBorder: paneBorder
        ) {
            sortMenuItem(L("Cost"), field: .cost)
            sortMenuItem(L("Start Time"), field: .startTime)
            sortMenuItem(L("Tokens"), field: .tokens)
            sortMenuItem(L("Cache %"), field: .cacheShare)
            sortMenuItem(L("Turns"), field: .turns)
        }
    }

    func sortMenuItem(_ title: String, field: SessionSortField) -> some View {
        Button {
            state.toggleSort(field)
        } label: {
            Text(title)
        }
    }

    func sortLabel(_ field: SessionSortField) -> String {
        switch field {
        case .cost: L("Cost")
        case .startTime: L("Time")
        case .tokens: L("Tokens")
        case .cacheShare: L("Cache %")
        case .turns: L("Turns")
        case .agent: L("Agent")
        case .model: L("Model")
        }
    }

    var exportCSVButton: some View {
        let dateTag: String = switch state.datePreset {
        case let .day(dayKey): dayKey
        case let .customRange(startKey, endKey): "\(startKey)-to-\(endKey)"
        case .last7Days: "last-7d"
        case .last30Days: "last-30d"
        case .all: "all"
        }
        return Button {
            let exportedSessions = visibleSessions
            let savedURL = SessionExplorerCSVExporter.exportWithSavePanel(
                sessions: exportedSessions,
                dateTag: dateTag,
                currencyContext: currencyContext
            )
            Self.handleCSVExportResult(
                url: savedURL,
                sessionCount: exportedSessions.count,
                onExported: onExported
            )
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(L("Export CSV"))
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color(red: 0.17, green: 0.09, blue: 0.0))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Color(red: 1.0, green: 0.624, blue: 0.039),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(visibleSessions.isEmpty)
        .opacity(visibleSessions.isEmpty ? 0.45 : 1.0)
    }

    var refreshButton: some View {
        Button {
            onRefreshIndex()
        } label: {
            Group {
                if isRefreshing {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
            }
            .frame(width: 24, height: 24)
        }
        .buttonStyle(ChromeIconButtonStyle())
        .help(L("Refresh sessions"))
        .accessibilityLabel(L("Refresh sessions"))
    }
}
