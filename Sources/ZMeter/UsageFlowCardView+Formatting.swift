import SwiftUI
import ZMeterCore

extension UsageFlowCardView {
    func headerCountPrefix(graph: SankeyGraph, compact: Bool) -> String {
        guard period.bucket.tokens > 0, !graph.isEmpty else { return "" }
        return Self.formatHeaderCountPrefix(
            agentCount: graph.visibleAgentCount,
            modelCount: graph.visibleModelCount,
            compact: compact,
            chinese: chinese
        )
    }

    func columnHeadersRow(
        graph: SankeyGraph,
        activeTarget: SankeyInteractionTarget?,
        isPinned: Bool
    ) -> some View {
        let focusSummary = inlineFocusSummary(graph: graph, activeTarget: activeTarget)
        return HStack(alignment: .center, spacing: 6) {
            Text(L("Agents", chinese: chinese))
                .font(ZType.microMedium)
                .foregroundStyle(Color.secondary.opacity(0.82))
                .fixedSize()
            Spacer(minLength: 4)
            if let focusSummary {
                HStack(spacing: 3) {
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 7.5, weight: .semibold))
                    }
                    Text(focusSummary)
                        .font(ZType.microMedium.monospacedDigit())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(isPinned ? Color.accentColor : Color.secondary)
                .transition(.opacity)
            }
            Spacer(minLength: 4)
            Text(L("Models", chinese: chinese))
                .font(ZType.microMedium)
                .foregroundStyle(Color.secondary.opacity(0.82))
                .fixedSize()
        }
        .frame(height: 14)
        .padding(.bottom, -4)
    }

    func inlineFocusSummary(
        graph: SankeyGraph,
        activeTarget: SankeyInteractionTarget?
    ) -> String? {
        guard let activeTarget else { return nil }
        switch activeTarget {
        case let .agent(agentID):
            guard let node = graph.agent(id: agentID) else { return nil }
            let share = DashboardView.shareText(node.tokens, of: graph.totalTokens)
            return "\(node.shortLabel) · \(Fmt.tokens(node.tokens)) (\(share))"
        case let .model(modelID):
            guard let node = graph.model(id: modelID) else { return nil }
            let share = DashboardView.shareText(node.tokens, of: graph.totalTokens)
            let split = SankeyModelLabel.forNode(node)
            return "\(split.primary) · \(Fmt.tokens(node.tokens)) (\(share))"
        case let .flow(agentID, modelID):
            guard let flow = graph.flow(agentID: agentID, modelID: modelID) else { return nil }
            let share = DashboardView.shareText(flow.tokens, of: graph.totalTokens)
            return "\(Fmt.tokens(flow.tokens)) · \(share)"
        }
    }

    static func formatHeaderCountPrefix(
        agentCount: Int,
        modelCount: Int,
        compact: Bool,
        chinese: Bool
    ) -> String {
        var parts: [String] = []
        if agentCount > 0 {
            if compact {
                parts.append("\(agentCount)A")
            } else if chinese {
                parts.append("\(agentCount) 个 Agent")
            } else {
                parts.append("\(agentCount) \(agentCount == 1 ? "agent" : "agents")")
            }
        }
        if modelCount > 0 {
            if compact {
                parts.append("\(modelCount)M")
            } else if chinese {
                parts.append("\(modelCount) 个模型")
            } else {
                parts.append("\(modelCount) \(modelCount == 1 ? "model" : "models")")
            }
        }
        guard !parts.isEmpty else { return "" }
        let joiner = (compact && chinese) ? "·" : " · "
        return parts.joined(separator: joiner) + " · "
    }

    func periodRangeLabel(_ period: PeriodSnapshot) -> String {
        DashboardView.formatPeriodRangeLabel(
            period,
            referenceDate: snapshot.generatedAt,
            calendar: snapshot.calendar,
            chinese: chinese
        )
    }

    @ViewBuilder
    var periodSubLabelView: some View {
        if period.period == .day {
            Text("\(DashboardView.countString(period.bucket.messages)) \(L("msgs", chinese: chinese))")
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
                .allowsTightening(true)
        } else {
            Text("\(period.activeDays)/\(period.spanDays) \(L("active days", chinese: chinese))")
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
                .allowsTightening(true)
        }
    }

    var periodSubLabelTooltip: String {
        let msgs = "\(DashboardView.countString(period.bucket.messages)) \(L("msgs", chinese: chinese))"
        if period.period == .day { return msgs }
        var parts = [msgs]
        if period.dailyAverageTokens > 0 {
            parts.append("\(L("Daily avg", chinese: chinese)) \(Fmt.tokens(period.dailyAverageTokens))")
        }
        return parts.joined(separator: " · ")
    }

    func periodDeltaBadge(deltaText: String, pct: Double) -> some View {
        let isFlat = period.bucket.tokens == period.previousTokens
        let foreground: Color = isFlat
            ? .secondary
            : (pct > 0
                ? ZColor.positive(for: colorScheme)
                : ZColor.declineForeground(for: colorScheme))
        let background: Color = isFlat
            ? Color.primary.opacity(0.07)
            : (pct > 0
                ? Color.green.opacity(colorScheme == .dark ? 0.16 : 0.11)
                : ZColor.declineBackground(for: colorScheme))
        return Text("\(DashboardView.periodDeltaPrefix(period, chinese: chinese)) \(deltaText)")
            .font(ZType.microSemibold.monospacedDigit())
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(background, in: Capsule())
            .help(periodDeltaTooltip(deltaText: deltaText))
    }

    private func periodDeltaTooltip(deltaText: String) -> String {
        let cal = snapshot.calendar
        let currentYear = cal.component(.year, from: snapshot.generatedAt)
        let prevStartYear = yearFromDayKey(period.previousStartKey)
        let prevEndYear = yearFromDayKey(period.previousEndKey)
        let includeStartYear = prevStartYear != nil && prevStartYear != currentYear
        let includeEndYear = prevEndYear != nil && prevEndYear != currentYear && prevEndYear != prevStartYear
        let range: String
        if period.previousStartKey == period.previousEndKey {
            range = DashboardView.formatDayKey(period.previousStartKey, includeYear: includeStartYear)
        } else {
            let start = DashboardView.formatDayKey(period.previousStartKey, includeYear: includeStartYear)
            let end = DashboardView.formatDayKey(period.previousEndKey, includeYear: includeEndYear)
            range = "\(start) – \(end)"
        }
        return DashboardView.formatPeriodDeltaTooltip(
            prefix: DashboardView.periodDeltaPrefix(period, chinese: chinese),
            range: range,
            previousTokens: period.previousTokens,
            currentTokens: period.bucket.tokens,
            deltaText: deltaText,
            chinese: chinese
        )
    }

    private func yearFromDayKey(_ key: String) -> Int? {
        let prefix = key.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first
        return prefix.flatMap { Int($0) }
    }
}
