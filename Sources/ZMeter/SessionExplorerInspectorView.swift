import SwiftUI
import ZMeterCore

/// Persistent right-hand Session Inspector pane displaying primary cost/token metrics,
/// cache savings strip, Input/Output/Cache distribution bar, model switches, and
/// scrollable per-turn cost breakdown.
struct SessionExplorerInspectorView: View {
    let session: IndexedSession?
    let currencyContext: CurrencyDisplayContext
    @Environment(\.colorScheme) private var colorScheme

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
        return HStack(spacing: 8) {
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
    }

    private func cacheSavingsStrip(_ session: IndexedSession, cacheShare: Double) -> some View {
        let pct = Int((cacheShare * 100).rounded())
        let savedAmount = Fmt.currency(
            session.estimatedCacheSavingsUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let text = if session.estimatedCacheSavingsUSD > 0.005 {
            "\(pct)% \(L("cached")) · \(L("saved")) \(savedAmount)"
        } else {
            "\(pct)% \(L("cached"))"
        }
        let accent = Color(red: 1.0, green: 0.624, blue: 0.039)
        return HStack(spacing: 6) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent)
            Text(text)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(accent.opacity(0.32), lineWidth: 0.6)
        }
    }

    private func tokenDistributionSection(_ session: IndexedSession) -> some View {
        let total = max(session.totalTokens, 1)
        let inputCount = session.inputTokens
        let outputCount = SafeNumerics.addingSaturating(session.outputTokens, session.reasoningTokens)
        let cacheCount = SafeNumerics.addingSaturating(session.cacheReadTokens, session.cacheWriteTokens)
        let inputRatio = Double(inputCount) / Double(total)
        let outputRatio = Double(outputCount) / Double(total)
        let cacheRatio = Double(cacheCount) / Double(total)

        let inputColor = Color(red: 0.76, green: 0.757, blue: 1.0)
        let outputColor = Color(red: 0.325, green: 0.925, blue: 0.435)
        let cacheColor = Color(red: 1.0, green: 0.624, blue: 0.039)

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(L("Token Distribution"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(Fmt.tokens(session.totalTokens)) \(L("total"))")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Rectangle().fill(inputColor).frame(width: geo.size.width * inputRatio)
                    Rectangle().fill(outputColor).frame(width: geo.size.width * outputRatio)
                    Rectangle().fill(cacheColor).frame(width: geo.size.width * cacheRatio)
                }
            }
            .frame(height: 7)
            .background(Color.black.opacity(0.28), in: Capsule())
            .clipShape(Capsule())

            HStack {
                legendDot(color: inputColor, label: "\(L("Input")) \(Int((inputRatio * 100).rounded()))%")
                Spacer(minLength: 4)
                legendDot(color: outputColor, label: "\(L("Output")) \(Int((outputRatio * 100).rounded()))%")
                Spacer(minLength: 4)
                legendDot(color: cacheColor, label: "\(L("Cache")) \(Int((cacheRatio * 100).rounded()))%")
            }
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func modelSwitchesSection(_ session: IndexedSession) -> some View {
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

private extension SessionExplorerInspectorView {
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

    private func turnTruncationNotice(_ message: String) -> some View {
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
