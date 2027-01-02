import AppKit
import SwiftUI
import ZMeterCore

/// Detached macOS Session Explorer window matching the approved dark utility design:
/// top search/filter toolbar, left high-density sortable session table, and right
/// persistent session inspector with token distribution and turn breakdown.
struct SessionExplorerWindowView: View {
    @ObservedObject var viewModel: SessionExplorerViewModel
    @ObservedObject var state: SessionExplorerWindowState
    var onBodyEvaluation: (@MainActor () -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        onBodyEvaluation?()
        let visibleSessions = viewModel.visibleSessions
        let selectedSession = viewModel.resolvedSelection(for: state.selectedSessionID)

        return GeometryReader { geo in
            let contentWidth = max(0, geo.size.width - 28 - 12)
            let inspectorWidth = max(300, min(390, contentWidth * 0.34))
            let tableWidth = max(0, contentWidth - inspectorWidth)

            VStack(spacing: 0) {
                SessionExplorerToolbarView(
                    state: state,
                    isSearchFocused: $isSearchFocused,
                    visibleSessions: visibleSessions,
                    agentOptions: viewModel.agentOptions,
                    modelOptions: viewModel.modelOptions,
                    isRefreshing: viewModel.isRefreshingSessionIndex,
                    isScanningOptimize: viewModel.isScanningOptimize,
                    currencyContext: viewModel.currencyDisplayContext,
                    paneBorder: paneBorder,
                    availableWidth: geo.size.width,
                    referenceDate: viewModel.referenceDate,
                    calendar: viewModel.activeCalendar,
                    onRefreshIndex: { viewModel.refreshSessionIndex(forceFullScan: true) },
                    onRescanOptimize: { viewModel.rescanOptimizeDiagnostics() }
                )
                CardHairline()
                if state.mode == .compare {
                    if let comparisonResult = viewModel.comparisonResult {
                        SessionExplorerCompareView(
                            result: comparisonResult,
                            metric: state.compareMetric,
                            currencyContext: viewModel.currencyDisplayContext,
                            paneBackground: paneBackground,
                            paneBorder: paneBorder,
                            onSelectModel: { model in
                                state.drillDownFromModelMover(model)
                            },
                            onSelectProject: { projectKey, projectName in
                                state.drillDownFromProjectMover(projectKey: projectKey, projectName: projectName)
                            }
                        )
                    }
                } else if state.mode == .optimize {
                    SessionExplorerOptimizeView(
                        report: viewModel.optimizeReport,
                        isScanning: viewModel.isScanningOptimize,
                        categoryFilter: $state.optimizeCategoryFilter,
                        currencyContext: viewModel.currencyDisplayContext,
                        paneBackground: paneBackground,
                        paneBorder: paneBorder,
                        onDrillDownToSessions: { finding in
                            state.drillDownFromDiagnosticFinding(finding)
                        }
                    )
                } else {
                    splitBody(
                        totalIndexedCount: viewModel.totalIndexedCount,
                        visibleSessions: visibleSessions,
                        selectedSession: selectedSession,
                        tableWidth: tableWidth,
                        inspectorWidth: inspectorWidth
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(
            minWidth: SessionExplorerWindowController.defaultMinSize.width,
            minHeight: SessionExplorerWindowController.defaultMinSize.height
        )
        .background(windowBackground)
        .onChange(of: state.focusSearchTrigger) { _ in
            isSearchFocused = true
        }
        .onChange(of: state.defocusSearchTrigger) { _ in
            isSearchFocused = false
        }
        .onAppear {
            viewModel.refreshSessionIndexIfNeeded()
        }
    }

    private var windowBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.075, green: 0.075, blue: 0.082)
            : Color(nsColor: .windowBackgroundColor)
    }

    private var paneBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.122, green: 0.122, blue: 0.129)
            : Color(nsColor: .controlBackgroundColor)
    }

    private var paneBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.09)
            : Color.black.opacity(0.09)
    }

    private func splitBody(
        totalIndexedCount: Int,
        visibleSessions: [IndexedSession],
        selectedSession: IndexedSession?,
        tableWidth: CGFloat,
        inspectorWidth: CGFloat
    ) -> some View {
        HStack(spacing: 12) {
            SessionExplorerTableView(
                state: state,
                totalIndexedCount: totalIndexedCount,
                visibleSessions: visibleSessions,
                selectedSessionID: selectedSession?.id,
                isRefreshing: viewModel.isRefreshingSessionIndex,
                currencyContext: viewModel.currencyDisplayContext,
                paneBackground: paneBackground,
                paneBorder: paneBorder,
                availableWidth: tableWidth,
                onRefreshIndex: { viewModel.refreshSessionIndex(forceFullScan: true) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            SessionExplorerInspectorView(
                session: selectedSession,
                currencyContext: viewModel.currencyDisplayContext
            )
            .frame(width: inspectorWidth)
            .frame(maxHeight: .infinity)
        }
        .padding(14)
    }
}
