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
    let currencyContext: CurrencyDisplayContext
    let paneBorder: Color
    var availableWidth: CGFloat = 1200
    var referenceDate = Date()
    var calendar: Calendar = .current
    var onRefreshIndex: () -> Void = {}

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
            } else if usesTwoRowLayout {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        SessionExplorerModeSwitcher(mode: $state.mode, paneBorder: paneBorder)
                        searchField
                        Spacer(minLength: 4)
                        sortMenu
                        exportCSVButton
                        refreshButton
                    }
                    HStack(spacing: 8) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            agentFilterBar
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        if !modelOptions.isEmpty {
                            modelFilterMenu
                        }
                        if let projectKey = state.selectedProjectKey, !projectKey.isEmpty {
                            projectFilterPill(label: state.selectedProjectName ?? projectKey)
                        }
                        dateFilterControl
                        Spacer(minLength: 0)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    SessionExplorerModeSwitcher(mode: $state.mode, paneBorder: paneBorder)
                    searchField
                    agentFilterBar
                    if !modelOptions.isEmpty {
                        modelFilterMenu
                    }
                    if let projectKey = state.selectedProjectKey, !projectKey.isEmpty {
                        projectFilterPill(label: state.selectedProjectName ?? projectKey)
                    }
                    dateFilterControl
                    Spacer(minLength: 4)
                    sortMenu
                    exportCSVButton
                    refreshButton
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
        HStack(spacing: 2) {
            agentPill(title: L("All"), agentID: nil)
            ForEach(agentOptions, id: \.self) { agentID in
                agentPill(title: AgentNaming.displayName(for: agentID), agentID: agentID)
            }
        }
        .padding(2)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.6)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func agentPill(title: String, agentID: String?) -> some View {
        let isSelected = state.selectedAgentID == agentID
        return Button {
            state.selectedAgentID = agentID
        } label: {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    isSelected
                        ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var modelFilterMenu: some View {
        let label = state.selectedModelID ?? L("All models")
        return Menu {
            Button(L("All models")) {
                state.selectedModelID = nil
            }
            Divider()
            ForEach(modelOptions, id: \.self) { model in
                Button(model) {
                    state.selectedModelID = model
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(state.selectedModelID == nil ? .secondary : .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(paneBorder, lineWidth: 0.6)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

private extension SessionExplorerToolbarView {
    func projectFilterPill(label: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let fill = Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.10)
        return HStack(spacing: 5) {
            Image(systemName: "folder")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color.orange)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.orange)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160, alignment: .leading)
            Button { state.clearProjectFilter() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L("Clear project filter"))
            .accessibilityLabel(L("Clear project filter"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(fill, in: shape)
        .overlay { shape.strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.6) }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    var dateFilterControl: some View {
        switch state.datePreset {
        case let .day(dayKey):
            SessionExplorerDismissibleDatePill(label: Fmt.shortDay(dayKey, includeYear: true)) {
                state.datePreset = .all
            }
        case let .customRange(startKey, endKey):
            SessionExplorerDismissibleDatePill(
                label: ComparePalette.formatRange(ComparisonDateRange(startKey: startKey, endKey: endKey))
            ) {
                state.datePreset = .all
            }
        default:
            Menu {
                Button(L("All Dates")) { state.datePreset = .all }
                Button(L("Last 7 Days")) { state.datePreset = .last7Days }
                Button(L("Last 30 Days")) { state.datePreset = .last30Days }
            } label: {
                HStack(spacing: 4) {
                    Text(datePresetLabel)
                        .font(.system(size: 11, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(paneBorder, lineWidth: 0.6)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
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
        Menu {
            sortMenuItem(L("Cost"), field: .cost)
            sortMenuItem(L("Start Time"), field: .startTime)
            sortMenuItem(L("Tokens"), field: .tokens)
            sortMenuItem(L("Cache %"), field: .cacheShare)
            sortMenuItem(L("Turns"), field: .turns)
        } label: {
            HStack(spacing: 4) {
                Text("\(sortLabel(state.sortField)) \(state.sortAscending ? "↑" : "↓")")
                    .font(.system(size: 11, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(paneBorder, lineWidth: 0.6)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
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
            SessionExplorerCSVExporter.exportWithSavePanel(
                sessions: visibleSessions,
                dateTag: dateTag,
                currencyContext: currencyContext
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
