import SwiftUI
import ZMeterCore

/// Pure display model that groups `PeriodSnapshot.projectTotals` into the top
/// attributed rows, an optional collapsible `Other` bucket, and a trailing
/// `Unattributed` reconciliation row.
struct ProjectCardDisplayModel: Equatable {
    static let maxPrimaryProjects = 5

    struct Segment: Identifiable, Equatable {
        let id: String
        let share: Double
        let colorIndex: Int
        let isMuted: Bool
    }

    let primaryProjects: [ProjectPeriodUsage]
    let overflowProjects: [ProjectPeriodUsage]
    let otherSummary: ProjectPeriodUsage?
    let unattributed: ProjectPeriodUsage?
    let attributedCount: Int
    let segments: [Segment]

    static func build(from totals: [ProjectPeriodUsage]) -> ProjectCardDisplayModel {
        let attributed = totals.filter { !$0.isUnattributed }
        let unattributed = totals.first { $0.isUnattributed }

        let primary = Array(attributed.prefix(maxPrimaryProjects))
        let overflow = attributed.count > maxPrimaryProjects
            ? Array(attributed.dropFirst(maxPrimaryProjects))
            : []

        let otherSummary = buildOtherSummary(from: overflow)

        var segments: [Segment] = primary.enumerated().map { index, project in
            Segment(id: project.id, share: project.share, colorIndex: index, isMuted: false)
        }
        if let otherSummary, otherSummary.share > 0 {
            segments.append(
                Segment(
                    id: otherSummary.id,
                    share: otherSummary.share,
                    colorIndex: maxPrimaryProjects,
                    isMuted: true
                )
            )
        }
        if let unattributed, unattributed.share > 0 {
            segments.append(
                Segment(
                    id: unattributed.id,
                    share: unattributed.share,
                    colorIndex: maxPrimaryProjects + 1,
                    isMuted: true
                )
            )
        }

        return ProjectCardDisplayModel(
            primaryProjects: primary,
            overflowProjects: overflow,
            otherSummary: otherSummary,
            unattributed: unattributed,
            attributedCount: attributed.count,
            segments: segments
        )
    }

    private static func buildOtherSummary(from overflow: [ProjectPeriodUsage]) -> ProjectPeriodUsage? {
        guard !overflow.isEmpty else { return nil }
        let tokens = overflow.reduce(0) { $0 + $1.tokens }
        let input = overflow.reduce(0) { $0 + $1.input }
        let output = overflow.reduce(0) { $0 + $1.output }
        let cacheRead = overflow.reduce(0) { $0 + $1.cacheRead }
        let cacheWrite = overflow.reduce(0) { $0 + $1.cacheWrite }
        let reasoning = overflow.reduce(0) { $0 + $1.reasoning }
        let cost = overflow.reduce(0.0) { $0 + $1.estimatedCostUSD }
        let priced = overflow.reduce(0) { $0 + $1.pricedTokens }
        let share = overflow.reduce(0.0) { $0 + $1.share }
        return ProjectPeriodUsage(
            id: "other",
            name: "Other",
            isUnattributed: false,
            tokens: tokens,
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning,
            estimatedCostUSD: cost,
            pricedTokens: priced,
            share: share,
            breakdown: []
        )
    }

    static func shareText(_ share: Double) -> String {
        guard share.isFinite, share > 0 else { return "0%" }
        let pct = share * 100
        if pct < 0.5 {
            return "<1%"
        }
        return "\(Int(pct.rounded()))%"
    }
}

/// Compact popover card summarizing token usage, estimated cost, and share by
/// local project directory with inline expandable Agent × Model breakdowns.
struct ProjectsBreakdownCardView: View {
    let period: PeriodSnapshot
    var currencyContext: CurrencyDisplayContext = .usdFallback
    var chinese: Bool = prefersChinese

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedProjectIDs: Set<String> = []
    @State private var isOtherExpanded = false

    private static let palette: [Color] = [
        Color(red: 0.23, green: 0.51, blue: 0.96), // blue
        Color(red: 0.55, green: 0.36, blue: 0.96), // purple
        Color(red: 0.06, green: 0.73, blue: 0.51), // emerald
        Color(red: 0.96, green: 0.62, blue: 0.04), // amber
        Color(red: 0.96, green: 0.25, blue: 0.37), // rose
        Color(red: 0.02, green: 0.71, blue: 0.83) // cyan
    ]

    var body: some View {
        let model = ProjectCardDisplayModel.build(from: period.projectTotals)

        VStack(alignment: .leading, spacing: 9) {
            headerRow(attributedCount: model.attributedCount)
            shareBar(segments: model.segments)
            projectRows(model: model)
        }
        .cardSurface()
        .onChange(of: period.period) { _ in
            resetExpansion()
        }
        .onChange(of: period.offset) { _ in
            resetExpansion()
        }
    }

    private func resetExpansion() {
        expandedProjectIDs.removeAll()
        isOtherExpanded = false
    }
}

private extension ProjectsBreakdownCardView {
    func headerRow(attributedCount: Int) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("BY PROJECT", chinese: chinese))
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if attributedCount > 0 {
                let formatKey = attributedCount == 1 ? "%d project" : "%d projects"
                Text(String(format: L(formatKey, chinese: chinese), attributedCount))
                    .font(ZType.captionMedium.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func shareBar(segments: [ProjectCardDisplayModel.Segment]) -> some View {
        GeometryReader { proxy in
            let visible = segments.filter { $0.share > 0 }
            let spacing: CGFloat = 1.5
            let totalSpacing = CGFloat(max(0, visible.count - 1)) * spacing
            let availableWidth = max(0, proxy.size.width - totalSpacing)
            let totalShare = max(visible.reduce(0) { $0 + $1.share }, 0.0001)

            HStack(spacing: spacing) {
                ForEach(visible) { segment in
                    let fraction = segment.share / totalShare
                    let width = max(2, availableWidth * fraction)
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(segmentColor(segment))
                        .frame(width: width)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 7)
        .clipShape(Capsule())
        .background {
            Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
        }
    }

    private func projectRows(model: ProjectCardDisplayModel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(model.primaryProjects.enumerated()), id: \.element.id) { index, project in
                projectRowBlock(project: project, dotColor: projectColor(at: index), isMuted: false)
            }

            if let otherSummary = model.otherSummary {
                otherRow(summary: otherSummary, overflow: model.overflowProjects)
            }

            if let unattributed = model.unattributed {
                if !model.primaryProjects.isEmpty || model.otherSummary != nil {
                    CardHairline()
                        .padding(.vertical, 2)
                }
                projectRowBlock(
                    project: unattributed,
                    dotColor: mutedDotColor,
                    isMuted: true
                )
            }
        }
    }

    private struct RowPresentation {
        let title: String
        let dotColor: Color
        let metrics: String
        let isMuted: Bool
        let isExpandable: Bool
        let isExpanded: Bool
    }

    @ViewBuilder
    private func otherRow(summary: ProjectPeriodUsage, overflow: [ProjectPeriodUsage]) -> some View {
        Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                isOtherExpanded.toggle()
            }
        } label: {
            let label = isOtherExpanded
                ? L("Show less", chinese: chinese)
                : String(format: L("Other (%d)", chinese: chinese), overflow.count)
            rowContent(
                RowPresentation(
                    title: label,
                    dotColor: mutedDotColor,
                    metrics: metricsText(for: summary),
                    isMuted: true,
                    isExpandable: true,
                    isExpanded: isOtherExpanded
                )
            )
        }
        .buttonStyle(.plain)

        if isOtherExpanded {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(overflow.enumerated()), id: \.element.id) { idx, project in
                    projectRowBlock(
                        project: project,
                        dotColor: projectColor(at: ProjectCardDisplayModel.maxPrimaryProjects + idx),
                        isMuted: false
                    )
                }
            }
            .padding(.leading, 10)
        }
    }

    @ViewBuilder
    private func projectRowBlock(project: ProjectPeriodUsage, dotColor: Color, isMuted: Bool) -> some View {
        let isExpandable = !project.breakdown.isEmpty
        let isExpanded = expandedProjectIDs.contains(project.id)
        let title = project.isUnattributed ? L("Unattributed", chinese: chinese) : project.name
        let presentation = RowPresentation(
            title: title,
            dotColor: dotColor,
            metrics: metricsText(for: project),
            isMuted: isMuted,
            isExpandable: isExpandable,
            isExpanded: isExpanded
        )

        VStack(alignment: .leading, spacing: 4) {
            if isExpandable {
                Button {
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        toggleProject(project.id)
                    }
                } label: {
                    rowContent(presentation)
                }
                .buttonStyle(.plain)
            } else {
                rowContent(presentation)
            }

            if isExpanded, !project.breakdown.isEmpty {
                breakdownPanel(items: project.breakdown)
            }
        }
    }

    private func rowContent(_ presentation: RowPresentation) -> some View {
        HStack(alignment: .center, spacing: 7) {
            Circle()
                .fill(presentation.dotColor)
                .frame(width: 7, height: 7)
            Text(presentation.title)
                .font(presentation.isExpanded ? ZType.rowTitleBold : ZType.rowTitle)
                .foregroundStyle(presentation.isMuted ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if presentation.isExpandable {
                Image(systemName: presentation.isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 6)
            Text(presentation.metrics)
                .font(ZType.captionMedium.monospacedDigit())
                .foregroundStyle(presentation.isMuted ? .tertiary : .secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .hoverRowHighlight()
    }

    private func breakdownPanel(items: [ProjectAgentModelUsage]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(items) { item in
                HStack(alignment: .center, spacing: 6) {
                    Text("\(AgentStyle.displayName(for: item.client)) · \(item.model)")
                        .font(ZType.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(Fmt.tokens(item.tokens))
                        .font(ZType.captionMedium.monospacedDigit())
                        .foregroundStyle(.primary.opacity(0.82))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.048 : 0.036))
        }
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.065),
                lineWidth: 0.5
            )
        }
        .padding(.leading, 14)
        .padding(.bottom, 2)
    }

    private func toggleProject(_ id: String) {
        if expandedProjectIDs.contains(id) {
            expandedProjectIDs.remove(id)
        } else {
            expandedProjectIDs.insert(id)
        }
    }

    private func metricsText(for project: ProjectPeriodUsage) -> String {
        var parts = [Fmt.tokens(project.tokens)]
        if project.hasEstimatedCost {
            parts.append(
                Fmt.currency(
                    project.estimatedCostUSD,
                    currency: currencyContext.currency,
                    exchangeRates: currencyContext.exchangeRates
                )
            )
        }
        parts.append(ProjectCardDisplayModel.shareText(project.share))
        return parts.joined(separator: " · ")
    }

    private var mutedDotColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.28 : 0.24)
    }

    private func projectColor(at index: Int) -> Color {
        Self.palette[index % Self.palette.count]
    }

    private func segmentColor(_ segment: ProjectCardDisplayModel.Segment) -> Color {
        segment.isMuted ? mutedDotColor : projectColor(at: segment.colorIndex)
    }
}
