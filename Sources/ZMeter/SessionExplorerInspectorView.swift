import SwiftUI
import ZMeterCore

/// Persistent right-hand Session Inspector pane displaying primary cost/token metrics,
/// cache savings strip, Input/Output/Cache distribution bar, model switches, and
/// scrollable per-turn cost breakdown.
struct SessionExplorerInspectorView: View {
    let session: IndexedSession?
    let currencyContext: CurrencyDisplayContext
    var hidePersonalInfo: Bool = false
    @Environment(\.colorScheme) var colorScheme

    private var palette: SessionExplorerInspectorPalette { SessionExplorerInspectorPalette(colorScheme: colorScheme) }

    var body: some View {
        Group {
            if let session {
                inspectorContent(session)
            } else {
                emptyState
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(paneBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.75)
        }
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var paneBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.122, green: 0.122, blue: 0.129)
            : Color(nsColor: .controlBackgroundColor)
    }

    private var wellBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.106, green: 0.106, blue: 0.114)
            : Color.black.opacity(0.035)
    }

    private var paneBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.09)
            : Color.black.opacity(0.09)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            Text(L("Select a session"))
                .font(ZType.rowTitleBold)
                .foregroundStyle(.primary)
            Text(L("Inspect token splits, cache savings, model switches, and per-turn costs."))
                .font(ZType.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func inspectorContent(_ session: IndexedSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow(session)
            CardHairline()
            primaryMetricsGrid(session)
            if let cacheShare = session.cacheShare, cacheShare > 0 {
                cacheSavingsStrip(session, cacheShare: cacheShare)
            }
            tokenDistributionSection(session)
            if !session.modelSwitches.isEmpty {
                modelSwitchesSection(session)
            }
            CardHairline()
            turnBreakdownSection(session)
        }
    }

    private func headerRow(_ session: IndexedSession) -> some View {
        let start = Fmt.timeHHMM(session.startedAt)
        let end = Fmt.timeHHMM(session.endedAt)
        let range = start == end ? start : "\(start) – \(end)"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(AgentStyle.color(for: session.agentID))
                    .frame(width: 9, height: 9)
                Text("\(session.agentDisplayName) · \(range)")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)
                Spacer(minLength: 4)
                Text(Fmt.shortDay(session.dayKey))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }
            let displayedProject = Self.displayedProjectName(for: session, hidePersonalInfo: hidePersonalInfo)
            let displayedBranch = Self.displayedGitBranch(for: session, hidePersonalInfo: hidePersonalInfo)
            if displayedProject != nil || displayedBranch != nil {
                projectBranchMetadataRow(
                    projectName: displayedProject,
                    gitBranch: displayedBranch
                )
            }
        }
    }

    private func primaryMetricsGrid(_ session: IndexedSession) -> some View {
        let costText = Fmt.currency(
            session.estimatedCostUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        return HStack(spacing: 8) {
            metricCard(title: L("Total Cost"), value: costText)
            metricCard(title: L("Total Tokens"), value: Fmt.tokens(session.totalTokens))
        }
    }

    private func metricCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(wellBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityDescriptor(AccessibilityDescriptors.inspectorMetricCard(title: title, value: value))
    }

    private func cacheSavingsStrip(_ session: IndexedSession, cacheShare: Double) -> some View {
        let pct = Int((cacheShare * 100).rounded())
        let savedAmount = Fmt.currency(
            session.estimatedCacheSavingsUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let hasSavings = session.estimatedCacheSavingsUSD > 0.005
        let text = if hasSavings {
            "\(pct)% \(L("cached")) · \(L("saved")) \(savedAmount)"
        } else {
            "\(pct)% \(L("cached"))"
        }
        let descriptor = AccessibilityDescriptors.cacheSavingsStrip(
            cachePercent: pct,
            savedAmount: hasSavings ? savedAmount : nil
        )
        return HStack(spacing: 6) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.cacheSavingsAccent)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.cacheSavingsText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.cacheSavingsFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.cacheSavingsBorder, lineWidth: 0.6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityDescriptor(descriptor)
    }

    private func tokenDistributionSection(_ session: IndexedSession) -> some View {
        let total = max(session.totalTokens, 1)
        let inputCount = session.inputTokens
        let outputCount = SafeNumerics.addingSaturating(session.outputTokens, session.reasoningTokens)
        let cacheCount = SafeNumerics.addingSaturating(session.cacheReadTokens, session.cacheWriteTokens)
        let inputRatio = Double(inputCount) / Double(total)
        let outputRatio = Double(outputCount) / Double(total)
        let cacheRatio = Double(cacheCount) / Double(total)
        let inputPct = Int((inputRatio * 100).rounded())
        let outputPct = Int((outputRatio * 100).rounded())
        let cachePct = Int((cacheRatio * 100).rounded())
        let totalText = Fmt.tokens(session.totalTokens)
        let descriptor = AccessibilityDescriptors.tokenDistribution(
            totalTokensText: totalText,
            inputPercent: inputPct,
            outputPercent: outputPct,
            cachePercent: cachePct
        )

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(L("Token Distribution"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(totalText) \(L("total"))")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Rectangle().fill(palette.tokenInput).frame(width: geo.size.width * inputRatio)
                    Rectangle().fill(palette.tokenOutput).frame(width: geo.size.width * outputRatio)
                    Rectangle().fill(palette.tokenCache).frame(width: geo.size.width * cacheRatio)
                }
            }
            .frame(height: 7)
            .background(palette.tokenTrack, in: Capsule())
            .clipShape(Capsule())
            .accessibilityHidden(true)

            HStack {
                legendDot(color: palette.tokenInput, label: "\(L("Input")) \(inputPct)%")
                Spacer(minLength: 4)
                legendDot(color: palette.tokenOutput, label: "\(L("Output")) \(outputPct)%")
                Spacer(minLength: 4)
                legendDot(color: palette.tokenCache, label: "\(L("Cache")) \(cachePct)%")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityDescriptor(descriptor)
    }
}

private extension SessionExplorerInspectorView {
    func modelSwitchesSection(_ session: IndexedSession) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("MODEL SWITCHES"))
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(session.modelSwitches.prefix(4)) { item in
                    HStack(spacing: 5) {
                        Text("\(L("Turn")) \(item.turnIndex)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("\(item.fromModel) → \(item.toModel)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        }
    }

    func turnBreakdownSection(_ session: IndexedSession) -> some View {
        let presentation = SessionTurnBreakdownPresentation(session: session)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("TURN BREAKDOWN"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(presentation.headerLabel)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if let notice = presentation.truncationNotice {
                turnTruncationNotice(notice)
            }

            if session.turns.isEmpty {
                Text(L("Per-turn breakdown is not available in this local log."))
                    .font(ZType.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(session.turns.reversed()) { turn in
                            turnRow(turn)
                            Divider().opacity(0.20)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func turnRow(_ turn: SessionTurnRecord) -> some View {
        let costText = Fmt.currency(
            turn.estimatedCostUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        return HStack(spacing: 8) {
            Text("\(L("Turn")) \(turn.turnIndex)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(minWidth: 48, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)

            Text(turn.canonicalModel)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(0)

            Spacer(minLength: 4)

            Text(Fmt.tokens(turn.totalTokens))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 48, alignment: .trailing)
                .layoutPriority(1)

            Text(costText)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 54, alignment: .trailing)
                .layoutPriority(1)
        }
        .padding(.vertical, 6)
    }
}

private extension SessionExplorerInspectorView {
    func projectBranchMetadataRow(projectName: String?, gitBranch: String?) -> some View {
        HStack(spacing: 6) {
            if let projectName, !projectName.isEmpty {
                metadataChip(systemImage: "folder", text: projectName)
            }
            if let gitBranch, !gitBranch.isEmpty {
                metadataChip(systemImage: "arrow.triangle.branch", text: gitBranch)
            }
            Spacer(minLength: 0)
        }
    }

    func metadataChip(systemImage: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
        )
    }
}
