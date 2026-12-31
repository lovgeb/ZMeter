import SwiftUI
import ZMeterCore

enum SessionExplorerEmptyStateKind: Equatable {
    case emptyIndex
    case unindexedSpikeDay(dayKey: String)
    case filteredEmpty

    @MainActor
    static func resolve(
        totalIndexedCount: Int,
        visibleCount: Int,
        state: SessionExplorerWindowState
    ) -> SessionExplorerEmptyStateKind? {
        guard visibleCount == 0 else { return nil }
        if totalIndexedCount == 0 {
            return .emptyIndex
        }
        if case let .day(dayKey) = state.datePreset, !state.hasNonDateFilters {
            return .unindexedSpikeDay(dayKey: dayKey)
        }
        return .filteredEmpty
    }
}

extension SessionExplorerTableView {
    func contextualEmptyState(for kind: SessionExplorerEmptyStateKind) -> some View {
        VStack(spacing: 10) {
            Image(systemName: emptyStateIcon(for: kind))
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            Text(emptyStateTitle(for: kind))
                .font(ZType.rowTitleBold)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            Text(emptyStateMessage(for: kind))
                .font(ZType.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            emptyStateActions(for: kind)
                .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var keyboardHintFooter: some View {
        HStack(spacing: 14) {
            keyboardHintItem(keycap: "↑↓", label: L("Navigate"))
            keyboardHintItem(keycap: "/", label: L("Search"))
            keyboardHintItem(keycap: "Esc", label: L("Clear"))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.18) : Color.black.opacity(0.025)
        )
    }

    private func keyboardHintItem(keycap: String, label: String) -> some View {
        HStack(spacing: 5) {
            Text(keycap)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(paneBorder, lineWidth: 0.5)
                }
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func emptyStateIcon(for kind: SessionExplorerEmptyStateKind) -> String {
        switch kind {
        case .emptyIndex:
            "tray"
        case .unindexedSpikeDay:
            "calendar.badge.exclamationmark"
        case .filteredEmpty:
            "line.3.horizontal.decrease.circle"
        }
    }

    private func emptyStateTitle(for kind: SessionExplorerEmptyStateKind) -> String {
        switch kind {
        case .emptyIndex:
            L("No local sessions indexed yet")
        case let .unindexedSpikeDay(dayKey):
            String(format: L("No indexed sessions on %@"), Fmt.shortDay(dayKey, includeYear: true))
        case .filteredEmpty:
            L("No matching sessions")
        }
    }

    private func emptyStateMessage(for kind: SessionExplorerEmptyStateKind) -> String {
        switch kind {
        case .emptyIndex:
            L("Session Explorer indexes local transcripts for Claude Code, Oh My Pi, Codex, and T3 Code.")
        case .unindexedSpikeDay:
            L(
                "Session Explorer indexes local transcripts for Claude Code, Oh My Pi, Codex, and T3 Code. "
                    + "Activity on this day may come from another agent."
            )
        case .filteredEmpty:
            L("No indexed sessions match your current search or filters.")
        }
    }

    @ViewBuilder
    private func emptyStateActions(for kind: SessionExplorerEmptyStateKind) -> some View {
        switch kind {
        case .emptyIndex:
            primaryEmptyActionButton(title: L("Refresh Index")) {
                onRefreshIndex()
            }
        case .unindexedSpikeDay:
            primaryEmptyActionButton(title: L("Show All Sessions")) {
                state.resetToAllSessions()
            }
        case .filteredEmpty:
            HStack(spacing: 8) {
                primaryEmptyActionButton(title: L("Reset Filters")) {
                    state.clearFilters()
                }
                if state.datePreset != .all {
                    secondaryEmptyActionButton(title: L("Show All Sessions")) {
                        state.resetToAllSessions()
                    }
                }
            }
        }
    }

    private func primaryEmptyActionButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color(red: 0.17, green: 0.09, blue: 0.0))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Color(red: 1.0, green: 0.624, blue: 0.039),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    private func secondaryEmptyActionButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(paneBorder, lineWidth: 0.6)
                }
        }
        .buttonStyle(.plain)
    }
}
