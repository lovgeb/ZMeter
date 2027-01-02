import SwiftUI
import ZMeterCore

struct SessionExplorerInspectorPalette: Equatable {
    let cacheSavingsAccent: Color
    let cacheSavingsText: Color
    let cacheSavingsFill: Color
    let cacheSavingsBorder: Color
    let tokenInput = ModelColor.input
    let tokenOutput = ModelColor.output
    let tokenCache = ModelColor.cacheRead
    let tokenTrack: Color

    init(colorScheme: ColorScheme) {
        let isDark = colorScheme == .dark
        let accent = ZColor.positive(for: colorScheme)
        cacheSavingsAccent = accent
        cacheSavingsText = isDark ? accent : .primary
        cacheSavingsFill = accent.opacity(isDark ? 0.14 : 0.10)
        cacheSavingsBorder = accent.opacity(isDark ? 0.32 : 0.24)
        tokenTrack = Color.primary.opacity(isDark ? 0.10 : 0.08)
    }
}

struct SessionTurnBreakdownPresentation: Equatable {
    let headerLabel: String
    let truncationNotice: String?

    init(session: IndexedSession, chinese: Bool = prefersChinese) {
        let shown = session.turns.count
        let total = session.turnCount
        let omitted = session.omittedTurnCount
        if omitted > 0 {
            headerLabel = String(format: L("Latest %d of %d turns", chinese: chinese), shown, total)
            if omitted == 1 {
                truncationNotice = String(
                    format: L(
                        "Showing latest %d turns. Turn 1 omitted; totals include all %d turns.",
                        chinese: chinese
                    ),
                    shown,
                    total
                )
            } else {
                truncationNotice = String(
                    format: L(
                        "Showing latest %d turns. Turns 1–%d omitted; totals include all %d turns.",
                        chinese: chinese
                    ),
                    shown,
                    omitted,
                    total
                )
            }
        } else {
            let unit = total == 1 ? L("turn", chinese: chinese) : L("turns", chinese: chinese)
            headerLabel = "\(total) \(unit)"
            truncationNotice = nil
        }
    }
}

extension SessionExplorerInspectorView {
    static func displayedProjectName(
        for session: IndexedSession,
        hidePersonalInfo: Bool,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let projectName = session.projectName, !projectName.isEmpty else {
            return nil
        }
        return PersonalInfoRedaction.projectLabel(
            projectName,
            isUnattributed: session.projectKey == ProjectPeriodUsage.unattributedID,
            position: 1,
            hidePersonalInfo: hidePersonalInfo,
            chinese: chinese
        )
    }

    static func displayedGitBranch(
        for session: IndexedSession,
        hidePersonalInfo: Bool,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let gitBranch = session.gitBranch, !gitBranch.isEmpty else {
            return nil
        }
        return PersonalInfoRedaction.branchDisplayTitle(
            gitBranch,
            position: 1,
            hidePersonalInfo: hidePersonalInfo,
            chinese: chinese
        )
    }

    func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    func turnTruncationNotice(_ message: String) -> some View {
        let accent = Color(red: 1.0, green: 0.624, blue: 0.039)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(accent)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(colorScheme == .dark ? Color(red: 1.0, green: 0.78, blue: 0.45) : .primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(accent.opacity(0.28), lineWidth: 0.6)
        }
    }
}
