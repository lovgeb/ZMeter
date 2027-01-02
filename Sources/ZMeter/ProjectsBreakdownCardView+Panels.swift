import SwiftUI
import ZMeterCore

extension ProjectCardDisplayModel {
    /// Splits a trailing collision disambiguator suffix such as `" (4a2f)"` from a
    /// project display name so the suffix stays visible when the base name truncates.
    static func splitDisambiguator(from title: String) -> (base: String, suffix: String?) {
        guard title.hasSuffix(")"), let openIndex = title.lastIndex(of: "("), openIndex > title.startIndex else {
            return (title, nil)
        }
        let beforeOpen = title.index(before: openIndex)
        guard title[beforeOpen] == " " else {
            return (title, nil)
        }
        let innerStart = title.index(after: openIndex)
        let innerEnd = title.index(before: title.endIndex)
        let inner = title[innerStart ..< innerEnd]
        guard (4 ... 8).contains(inner.count), inner.allSatisfy(\.isHexDigit) else {
            return (title, nil)
        }
        let base = String(title[..<beforeOpen])
        guard !base.isEmpty else {
            return (title, nil)
        }
        return (base, String(title[beforeOpen...]))
    }
}

extension ProjectsBreakdownCardView {
    struct RowPresentation {
        let title: String
        let dotColor: Color
        let metrics: String
        let isMuted: Bool
        let isExpandable: Bool
        let isExpanded: Bool
        let tooltip: String?
    }

    func breakdownPanel(for project: ProjectPeriodUsage, displayTitle _: String? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let hasBranches = !project.isUnattributed && !project.branchBreakdown.isEmpty
        let activeMode: BreakdownMode = hasBranches
            ? (selectedBreakdownModeByProject[project.id] ?? .agentsAndModels)
            : .agentsAndModels

        return VStack(alignment: .leading, spacing: 5) {
            if hasBranches {
                breakdownModeToggle(projectID: project.id, activeMode: activeMode)
            }

            if activeMode == .branches {
                branchBreakdownRows(items: project.branchBreakdown)
            } else {
                agentModelBreakdownRows(items: project.breakdown)
            }

            if project.isUnattributed {
                CardHairline()
                    .padding(.top, 2)
                Text(L("Agents without local directory logs appear here.", chinese: chinese))
                    .font(ZType.micro)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            } else if let onOpenProjectExplorer {
                CardHairline()
                    .padding(.top, 2)
                viewSessionsButton(
                    project: project,
                    displayTitle: project.name,
                    action: onOpenProjectExplorer
                )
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

    private func breakdownModeToggle(projectID: String, activeMode: BreakdownMode) -> some View {
        HStack(spacing: 2) {
            breakdownModePill(
                title: L("Agents & Models", chinese: chinese),
                isSelected: activeMode == .agentsAndModels
            ) {
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    selectedBreakdownModeByProject[projectID] = .agentsAndModels
                }
            }
            breakdownModePill(
                title: L("Branches", chinese: chinese),
                isSelected: activeMode == .branches
            ) {
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    selectedBreakdownModeByProject[projectID] = .branches
                }
            }
        }
        .padding(2)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .padding(.bottom, 2)
    }

    private func breakdownModePill(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    isSelected
                        ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibleSelectablePill(isSelected: isSelected)
    }

    func rowContent(_ presentation: RowPresentation) -> some View {
        let split = ProjectCardDisplayModel.splitDisambiguator(from: presentation.title)
        return HStack(alignment: .center, spacing: 7) {
            Circle()
                .fill(presentation.dotColor)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                Text(split.base)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let suffix = split.suffix {
                    Text(suffix)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .font(presentation.isExpanded ? ZType.rowTitleBold : ZType.rowTitle)
            .foregroundStyle(presentation.isMuted ? .secondary : .primary)
            if presentation.isExpandable {
                Image(systemName: presentation.isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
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

    private func agentModelBreakdownRows(items: [ProjectAgentModelUsage]) -> some View {
        ForEach(items) { item in
            HStack(alignment: .center, spacing: 6) {
                Text("\(AgentStyle.displayName(for: item.client)) · \(item.model)")
                    .font(ZType.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Text(agentModelMetricsText(for: item))
                    .font(ZType.captionMedium.monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.82))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func branchBreakdownRows(items: [ProjectBranchUsage]) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            let branchTitle = PersonalInfoRedaction.branchDisplayTitle(
                item.branch,
                position: index + 1,
                hidePersonalInfo: hidePersonalInfo,
                chinese: chinese
            )
            HStack(alignment: .center, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text(branchTitle)
                        .font(ZType.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                Text(branchMetricsText(for: item))
                    .font(ZType.captionMedium.monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.82))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func viewSessionsButton(
        project: ProjectPeriodUsage,
        displayTitle: String,
        action: @escaping (String, String) -> Void
    ) -> some View {
        HStack {
            Spacer(minLength: 0)
            Button {
                action(project.id, displayTitle)
            } label: {
                HStack(spacing: 4) {
                    Text(L("View sessions", chinese: chinese))
                        .font(ZType.captionMedium)
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(Color.accentColor)
                .padding(.vertical, 1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func agentModelMetricsText(for item: ProjectAgentModelUsage) -> String {
        var parts = [Fmt.tokens(item.tokens)]
        if item.hasEstimatedCost {
            parts.append(
                Fmt.currency(
                    item.estimatedCostUSD,
                    currency: currencyContext.currency,
                    exchangeRates: currencyContext.exchangeRates
                )
            )
        }
        return parts.joined(separator: " · ")
    }

    private func branchMetricsText(for item: ProjectBranchUsage) -> String {
        var parts = [Fmt.tokens(item.tokens)]
        if item.hasEstimatedCost {
            parts.append(
                Fmt.currency(
                    item.estimatedCostUSD,
                    currency: currencyContext.currency,
                    exchangeRates: currencyContext.exchangeRates
                )
            )
        }
        parts.append(ProjectCardDisplayModel.shareText(item.share))
        return parts.joined(separator: " · ")
    }
}
