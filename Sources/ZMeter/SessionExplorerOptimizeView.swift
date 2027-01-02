import SwiftUI
import ZMeterCore

/// Read-only Optimize diagnostics workspace inside the detached Session Explorer window.
/// Matches the approved asymmetric two-column layout: left summary sidebar (grade,
/// reclaimable spend, category breakdown, coverage footnote) and right prioritized findings pane.
struct SessionExplorerOptimizeView: View {
    let report: TokenWasteDiagnosticsReport?
    let isScanning: Bool
    @Binding var categoryFilter: TokenWasteCategoryFilter
    let currencyContext: CurrencyDisplayContext
    let paneBackground: Color
    let paneBorder: Color
    let onDrillDownToSessions: (TokenWasteFinding) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedFindingID: String?

    var body: some View {
        GeometryReader { geo in
            let contentWidth = max(0, geo.size.width - 28 - 12)
            let sidebarWidth = max(250, min(360, contentWidth * 0.30))

            HStack(alignment: .top, spacing: 12) {
                summarySidebar
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: .infinity, alignment: .top)

                findingsPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(14)
        }
        .onChange(of: report?.generatedAt) { _ in
            syncDefaultExpandedFinding()
        }
        .onChange(of: categoryFilter) { _ in
            syncDefaultExpandedFinding()
        }
        .onAppear {
            syncDefaultExpandedFinding()
        }
    }

    private var visibleFindings: [TokenWasteFinding] {
        report?.findings(for: categoryFilter) ?? []
    }

    private var summarySidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            healthGradeCard
            reclaimableSpendCard
            breakdownCard
            Spacer(minLength: 8)
            coverageFootnote
        }
    }

    private var healthGradeCard: some View {
        let grade = report?.healthGrade ?? .gradeA
        let count = report?.findings.count ?? 0
        let subtitle: String = if isScanning, report == nil {
            L("Scanning…")
        } else if count == 0 {
            L("No diagnostics detected")
        } else if count == 1 {
            L("1 diagnostic detected")
        } else {
            String(format: L("%d diagnostics detected"), count)
        }
        let gradeColor = gradeTint(for: grade)
        let badgeShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Setup Health Grade"))
                    .font(ZType.captionMedium)
                    .foregroundStyle(.secondary)
                Text(subtitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(report == nil ? "—" : grade.rawValue)
                .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(gradeColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    gradeColor.opacity(colorScheme == .dark ? 0.14 : 0.10),
                    in: badgeShape
                )
                .overlay {
                    badgeShape.strokeBorder(gradeColor.opacity(0.32), lineWidth: 0.75)
                }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paneBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.65)
        }
    }

    private var reclaimableSpendCard: some View {
        let savingsText = Fmt.currency(
            report?.totalEstimatedSavingsUSD ?? 0,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let suffix = report?.timeWindow.shortSuffix ?? TokenWasteTimeWindow.last30Days.shortSuffix
        let tokensText = Fmt.tokens(report?.totalEstimatedWastedTokens ?? 0)
        let reclaimableSubtitle = String(format: L("%@ reclaimable tokens"), tokensText)

        return VStack(alignment: .leading, spacing: 6) {
            Text(L("Estimated Reclaimable Spend"))
                .font(ZType.captionMedium)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(savingsText)
                    .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                Text(suffix)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.secondary)
            }
            Text(reclaimableSubtitle)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(ZColor.positive(for: colorScheme))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paneBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.65)
        }
    }

    private var breakdownCard: some View {
        let transcriptCount = report?.transcriptFindings.count ?? 0
        let configCount = report?.configFindings.count ?? 0
        let transcriptCost = Fmt.currency(
            report?.transcriptSavingsUSD ?? 0,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let configCost = Fmt.currency(
            report?.configSavingsUSD ?? 0,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )

        return VStack(alignment: .leading, spacing: 8) {
            Text(L("Breakdown"))
                .font(ZType.captionMedium)
                .foregroundStyle(.secondary)

            breakdownRow(
                title: L("Transcript Waste"),
                count: transcriptCount,
                formattedCost: transcriptCost,
                targetFilter: .transcriptWaste
            )
            CardHairline()
            breakdownRow(
                title: L("Config Audits"),
                count: configCount,
                formattedCost: configCost,
                targetFilter: .configAudits
            )
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paneBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.65)
        }
    }

    private func breakdownRow(
        title: String,
        count: Int,
        formattedCost: String,
        targetFilter: TokenWasteCategoryFilter
    ) -> some View {
        let countText = count == 1 ? L("1 finding") : String(format: L("%d findings"), count)
        let isSelected = categoryFilter == targetFilter
        return Button {
            categoryFilter = isSelected ? .all : targetFilter
        } label: {
            Text("\(title) (\(countText) · \(formattedCost))")
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(isSelected ? ZColor.positive(for: colorScheme) : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var coverageFootnote: some View {
        let sources = report?.scannedSources ?? [L("local configs")]
        let sourcesLine = String(
            format: L("Scanned local sources: %@"),
            sources.joined(separator: ", ")
        )
        return VStack(alignment: .leading, spacing: 4) {
            Text(sourcesLine)
                .font(ZType.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notices = report?.coverageNotices, !notices.isEmpty {
                let partialText = String(
                    format: L("Partial config coverage (%d skipped)"),
                    notices.count
                )
                Text(partialText)
                    .font(ZType.micro)
                    .foregroundStyle(ZColor.warning(for: colorScheme))
            }
        }
        .padding(.horizontal, 4)
    }
}

private extension SessionExplorerOptimizeView {
    var findingsPane: some View {
        let findings = visibleFindings
        let countLabel = findings.count == 1
            ? L("1 prioritized finding")
            : String(format: L("%d prioritized findings"), findings.count)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return VStack(spacing: 0) {
            HStack {
                Text(L("Actionable Diagnostics"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(countLabel)
                    .font(ZType.captionMedium.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            CardHairline()

            if isScanning, report == nil {
                scanningPlaceholder
            } else if findings.isEmpty {
                emptyFindingsPlaceholder
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(findings.enumerated()), id: \.element.id) { index, finding in
                            SessionExplorerOptimizeFindingRow(
                                finding: finding,
                                isExpanded: expandedFindingID == finding.id,
                                currencyContext: currencyContext,
                                paneBorder: paneBorder,
                                onToggle: {
                                    expandedFindingID = (expandedFindingID == finding.id) ? nil : finding.id
                                },
                                onViewAffectedSessions: {
                                    onDrillDownToSessions(finding)
                                }
                            )
                            if index < findings.count - 1 {
                                CardHairline()
                            }
                        }
                    }
                }
            }
        }
        .background(paneBackground, in: shape)
        .overlay {
            shape.strokeBorder(paneBorder, lineWidth: 0.65)
        }
    }

    var scanningPlaceholder: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.regular)
            Text(L("Scanning local transcripts and agent configs…"))
                .font(ZType.rowTitle)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    var emptyFindingsPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(ZColor.positive(for: colorScheme))
            Text(L("No token waste detected"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
            Text(L("Your local transcripts and agent configs look efficient for this time window."))
                .font(ZType.rowTitle)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    func gradeTint(for grade: TokenWasteHealthGrade) -> Color {
        switch grade {
        case .gradeAPlus, .gradeA, .gradeAMinus, .gradeBPlus, .gradeB, .gradeBMinus:
            ZColor.positive(for: colorScheme)
        case .gradeCPlus, .gradeC, .gradeCMinus:
            ZColor.warning(for: colorScheme)
        case .gradeD, .gradeF:
            ZColor.critical(for: colorScheme)
        }
    }

    func syncDefaultExpandedFinding() {
        let findings = visibleFindings
        if let current = expandedFindingID, findings.contains(where: { $0.id == current }) {
            return
        }
        expandedFindingID = findings.first?.id
    }
}
