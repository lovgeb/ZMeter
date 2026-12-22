import AppKit
import SwiftUI
import ZMeterCore

/// Shared observable state for the reusable Subscription Ledger macOS window.
@MainActor
final class SubscriptionLedgerWindowState: ObservableObject {
    @Published var year: Int

    init(year: Int = Calendar.current.component(.year, from: Date())) {
        self.year = year
    }
}

/// Reusable `NSWindow` + `NSHostingController` manager for the detached
/// 720pt-minimum annual subscription ledger window. Keeps the window alive
/// across close/reopen (`isReleasedWhenClosed = false`) so live `Store`
/// publications never touch a deallocated window or leak hosting views.
@MainActor
final class SubscriptionLedgerWindowController: NSObject, NSWindowDelegate {
    private let store: Store
    private let state: SubscriptionLedgerWindowState
    private(set) var window: NSWindow?
    private var hostingController: NSHostingController<AnyView>?

    init(store: Store) {
        self.store = store
        let initialYear = store.snapshot.map { $0.calendar.component(.year, from: $0.generatedAt) }
            ?? Calendar.current.component(.year, from: Date())
        state = SubscriptionLedgerWindowState(year: initialYear)
        super.init()
    }

    func show(year: Int) {
        state.year = year
        let ledgerWindow = ensureWindow()
        ledgerWindow.title = L("ZMeter · Subscription Ledger")
        ledgerWindow.animationBehavior = ZMotion.shouldReduce(false) ? .none : .documentWindow
        if ledgerWindow.isMiniaturized {
            ledgerWindow.deminiaturize(nil)
        }
        ledgerWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.orderOut(nil)
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let initialSize = NSSize(
            width: max(ZMetrics.ledgerWindowMinWidth, 740),
            height: max(ZMetrics.ledgerWindowMinHeight, 600)
        )
        let newWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = L("ZMeter · Subscription Ledger")
        newWindow.minSize = NSSize(
            width: ZMetrics.ledgerWindowMinWidth,
            height: ZMetrics.ledgerWindowMinHeight
        )
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self

        let root = SubscriptionLedgerWindowView(state: state)
            .environmentObject(store)
        let hosting = NSHostingController(rootView: AnyView(root))
        newWindow.contentViewController = hosting
        newWindow.center()

        hostingController = hosting
        window = newWindow
        return newWindow
    }
}

/// Detached macOS workspace for reviewing and editing the full-year
/// subscription and rental heatmap without horizontal scrolling.
struct SubscriptionLedgerWindowView: View {
    static let heatmapCellSize: CGFloat = 9.0
    static let heatmapCellSpacing: CGFloat = 2.4
    static let composerAnchorID = "ledger-entry-composer"

    @EnvironmentObject var store: Store
    @ObservedObject var state: SubscriptionLedgerWindowState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedDayKey: String?
    @State private var hoveredDay: SubscriptionHeatmapDay?
    @State private var showAllLedgerRows = false
    @State private var pendingDeleteEntryID: UUID?
    @State private var hoveredDeleteEntryID: UUID?
    @State private var composerMode: SubscriptionEntryComposerMode?
    @State private var composerScrollRequestID = 0
    @State private var composerInitialAgentID: String = "claude"
    @State private var composerInitialIsIncome: Bool = false
    @State private var composerInitialAmount: String = ""
    @State private var composerInitialCurrency: SubscriptionCurrency = .defaultForLocale
    @State private var composerInitialCycle: BillingCycle = .monthly
    @State private var composerInitialDateKey: String?

    private var activeCalendar: Calendar {
        store.snapshot?.calendar ?? .current
    }

    private var referenceDate: Date {
        store.snapshot?.generatedAt ?? Date()
    }

    var body: some View {
        let calendar = activeCalendar
        let model = SubscriptionLedgerBuilder.buildYear(
            state.year,
            from: store.subscriptions,
            calendar: calendar
        )
        let activeDay = selectedDayKey.flatMap { model.dayByKey[$0] }
        let inspectedDay = hoveredDay ?? activeDay
        let zeroText = SubscriptionFmt.amount(0, currency: .defaultForLocale)
        let expenseColor = SubscriptionHeatmapColor.expenseAccent(for: colorScheme)
        let rentalColor = SubscriptionHeatmapColor.rentalAccent(for: colorScheme)

        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let notice = store.exportNotice {
                        exportNoticeBanner(notice)
                    }

                    toolbarRow(model: model, calendar: calendar, expenseColor: expenseColor, rentalColor: rentalColor)

                    heatmapCard(
                        model: model,
                        inspectedDay: inspectedDay,
                        expenseColor: expenseColor,
                        rentalColor: rentalColor
                    )

                    totalsRow(
                        model: model,
                        zeroText: zeroText,
                        expenseColor: expenseColor,
                        rentalColor: rentalColor
                    )

                    dayDetailCard(
                        model: model,
                        activeDay: activeDay,
                        calendar: calendar,
                        expenseColor: expenseColor,
                        rentalColor: rentalColor
                    )

                    if showAllLedgerRows {
                        allRecordsCard(
                            model: model,
                            expenseColor: expenseColor,
                            rentalColor: rentalColor
                        )
                    } else if Self.shouldShowUndatedNotice(showAllLedgerRows: showAllLedgerRows, model: model) {
                        undatedEvergreenNoticeRow(count: model.undatedEntries.count)
                    }
                }
                .padding(16)
            }
            .onChange(of: composerScrollRequestID) { _ in
                guard composerMode != nil else { return }
                DispatchQueue.main.async {
                    withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                        scrollProxy.scrollTo(Self.composerAnchorID, anchor: .top)
                    }
                }
            }
        }
        .frame(
            minWidth: ZMetrics.ledgerWindowMinWidth,
            minHeight: ZMetrics.ledgerWindowMinHeight
        )
        .onChange(of: state.year) { _ in
            selectedDayKey = nil
            hoveredDay = nil
            clearPendingDeleteState()
        }
        .onChange(of: selectedDayKey) { _ in
            clearPendingDeleteState()
        }
        .onChange(of: showAllLedgerRows) { shown in
            if !shown {
                clearPendingDeleteState()
            }
        }
        .onDisappear {
            clearPendingDeleteState()
        }
        .onExitCommand {
            if pendingDeleteEntryID != nil {
                cancelPendingDelete()
            } else if composerMode != nil {
                closeComposer()
            } else if selectedDayKey != nil {
                selectedDayKey = nil
            }
        }
    }

    // MARK: - Toolbar

    private func toolbarRow(
        model: SubscriptionHeatmapYear,
        calendar: Calendar,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 4) {
                Button {
                    shiftYear(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 0,
                    verticalPadding: 0,
                    cornerRadius: 6,
                    baseOpacity: 0.06
                ))
                .disabled(state.year <= 2020)
                .accessibleIconButton(L("Previous year"))

                Text(prefersChinese ? "\(String(model.year))年" : "\(String(model.year))")
                    .font(ZType.rowMetric)
                    .foregroundStyle(.primary)
                    .frame(minWidth: 48, alignment: .center)

                Button {
                    shiftYear(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 0,
                    verticalPadding: 0,
                    cornerRadius: 6,
                    baseOpacity: 0.06
                ))
                .disabled(state.year >= 2100)
                .accessibleIconButton(L("Next year"))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08), lineWidth: 0.5)
            }

            HStack(spacing: 6) {
                legendPill(color: expenseColor, label: L("Subscription"))
                legendPill(color: rentalColor, label: L("Rental"))
            }

            Spacer(minLength: 8)

            let exportDisabled = !Self.canExport(model: model)
            HStack(spacing: 6) {
                Button {
                    let year = model.year
                    let subscriptions = store.subscriptions
                    let exportCalendar = calendar
                    Task {
                        if let url = await SubscriptionLedgerExporter.saveImage(
                            year: year,
                            subscriptions: subscriptions,
                            calendar: exportCalendar
                        ) {
                            store.notifyExported(url: url)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "photo")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(L("Export PNG"))
                            .font(ZType.microMedium)
                    }
                    .foregroundStyle(Color.primary.opacity(exportDisabled ? 0.4 : 0.88))
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 9,
                    verticalPadding: 5,
                    cornerRadius: 7,
                    baseOpacity: 0.07
                ))
                .disabled(exportDisabled)

                Button {
                    if let url = SubscriptionLedgerExporter.saveCSV(
                        year: model.year,
                        subscriptions: store.subscriptions,
                        calendar: calendar
                    ) {
                        store.notifyExported(url: url)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "tablecells")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(L("Export CSV"))
                            .font(ZType.microMedium)
                    }
                    .foregroundStyle(Color.primary.opacity(exportDisabled ? 0.4 : 0.88))
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 9,
                    verticalPadding: 5,
                    cornerRadius: 7,
                    baseOpacity: 0.07
                ))
                .disabled(exportDisabled)
            }
        }
    }

    private func legendPill(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(ZType.microMedium)
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(colorScheme == .dark ? 0.14 : 0.10), in: Capsule())
        .overlay { Capsule().strokeBorder(color.opacity(colorScheme == .dark ? 0.28 : 0.20), lineWidth: 0.5) }
    }

    // MARK: - Unclipped Annual Heatmap Card

    private func heatmapCard(
        model: SubscriptionHeatmapYear,
        inspectedDay: SubscriptionHeatmapDay?,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        let weekCount = model.weeks.count
        let dayCount = model.dayByKey.count
        let spanLabel = prefersChinese
            ? "\(weekCount) 周 · \(dayCount) 天"
            : "\(weekCount) weeks · \(dayCount) days"

        return VStack(alignment: .leading, spacing: 10) {
            SubscriptionHeatmapGridView(
                model: model,
                selectedDateKey: selectedDayKey,
                scrollable: false,
                cellSize: Self.heatmapCellSize,
                cellSpacing: Self.heatmapCellSpacing,
                onHoverDay: { day in
                    hoveredDay = day
                },
                onSelectDay: { day in
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        if selectedDayKey == day.dateKey {
                            selectedDayKey = nil
                        } else {
                            selectedDayKey = day.dateKey
                        }
                    }
                }
            )
            .frame(maxWidth: .infinity, alignment: .center)

            CardHairline()

            HStack(spacing: 8) {
                readoutSummary(day: inspectedDay, expenseColor: expenseColor, rentalColor: rentalColor)
                Spacer(minLength: 8)
                Text(spanLabel)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(height: 16)
        }
        .cardSurface()
    }

    private func readoutSummary(
        day: SubscriptionHeatmapDay?,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        HStack(spacing: 6) {
            if let day {
                if day.hasEntries {
                    Circle()
                        .fill(day.expenseCount > 0 ? expenseColor : rentalColor)
                        .frame(width: 6.5, height: 6.5)
                }
                Text(day.dateKey)
                    .font(ZType.captionSemibold.monospacedDigit())
                    .foregroundStyle(.primary)
                if let exp = day.expenseTotal {
                    Text("· \(L("Subscription")) \(exp)")
                        .font(ZType.captionMedium.monospacedDigit())
                        .foregroundStyle(expenseColor)
                }
                if let rent = day.rentalTotal {
                    Text("· \(L("Rental")) \(rent)")
                        .font(ZType.captionMedium.monospacedDigit())
                        .foregroundStyle(rentalColor)
                }
                if !day.hasEntries {
                    Text("· \(L("No entries"))")
                        .font(ZType.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(L("Click a cell to view or record"))
                    .font(ZType.caption)
                    .foregroundStyle(Color.secondary.opacity(0.85))
            }
        }
        .lineLimit(1)
    }

    // MARK: - Three-Column Annual Totals Bar

    private func totalsRow(
        model: SubscriptionHeatmapYear,
        zeroText: String,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        HStack(spacing: 10) {
            totalMetricCard(
                title: L("Subscription expense"),
                value: model.expenseTotal ?? zeroText,
                subtitle: model.expenseSubtitle(),
                valueColor: model.expenseTotal == nil ? .secondary : expenseColor
            )
            totalMetricCard(
                title: L("Rental income"),
                value: model.rentalTotal ?? zeroText,
                subtitle: model.rentalSubtitle(),
                valueColor: model.rentalTotal == nil ? .secondary : rentalColor
            )
            totalMetricCard(
                title: L("Total cost"),
                value: model.netTotal ?? zeroText,
                subtitle: model.isNetIncome ? L("Net income") : L("Net total"),
                valueColor: model.isNetIncome ? rentalColor : .primary
            )
        }
    }

    private func totalMetricCard(
        title: String,
        value: String,
        subtitle: String,
        valueColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(ZType.cardHero)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(ZType.micro.monospacedDigit())
                .foregroundStyle(Color.secondary.opacity(0.8))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(.quiet, verticalPadding: 10)
    }

    // MARK: - Day Detail & Composer Card

    private func dayDetailCard(
        model: SubscriptionHeatmapYear,
        activeDay: SubscriptionHeatmapDay?,
        calendar: Calendar,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                if let activeDay {
                    Text(activeDay.dateKey)
                        .font(ZType.rowMetric)
                        .foregroundStyle(.primary)
                    let badgeText = prefersChinese
                        ? "\(activeDay.entries.count) 笔"
                        : "\(activeDay.entries.count) \(activeDay.entries.count == 1 ? "entry" : "entries")"
                    Text(badgeText)
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(activeDay.entries.isEmpty ? Color.secondary : expenseColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (activeDay.entries.isEmpty ? Color.primary : expenseColor)
                                .opacity(colorScheme == .dark ? 0.14 : 0.10),
                            in: Capsule()
                        )
                    Button {
                        selectedDayKey = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .accessibleIconButton(L("Dismiss"))
                } else {
                    Text(L("Ledger entries"))
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                    Text(prefersChinese
                        ? "\(model.expenseCount) 笔订阅 · \(model.rentalCount) 笔出租"
                        : "\(model.expenseCount) sub · \(model.rentalCount) rental")
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if !model.entries.isEmpty || !model.undatedEntries.isEmpty {
                    Button {
                        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                            showAllLedgerRows.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(showAllLedgerRows ? L("Hide records") : L("All records"))
                                .font(ZType.microMedium)
                            Image(systemName: showAllLedgerRows ? "chevron.up" : "chevron.down")
                                .font(.system(size: 7.5, weight: .bold))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(HoverPillButtonStyle(
                        horizontalPadding: 7,
                        verticalPadding: 4,
                        cornerRadius: 6,
                        baseOpacity: 0.06
                    ))
                }

                Button {
                    openLedgerAdd(dateKey: selectedDayKey ?? defaultDateForYear(calendar: calendar))
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                        Text(L("Add entry"))
                            .font(ZType.microSemibold)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.92), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 0) {
                if let composerMode {
                    SubscriptionEntryComposerView(
                        mode: composerMode,
                        calendar: calendar,
                        referenceDate: referenceDate,
                        initialAgentID: composerInitialAgentID,
                        initialIsIncome: composerInitialIsIncome,
                        initialAmount: composerInitialAmount,
                        initialCurrency: composerInitialCurrency,
                        initialCycle: composerInitialCycle,
                        initialDateKey: composerInitialDateKey,
                        onCancel: { closeComposer() },
                        onSaved: { resolvedDate in
                            applySavedDate(resolvedDate, calendar: calendar)
                            closeComposer()
                        }
                    )
                    .id(composerMode)
                }
            }
            .id(Self.composerAnchorID)

            if let activeDay {
                if activeDay.entries.isEmpty {
                    Text(L("No entries on this day"))
                        .font(ZType.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 6) {
                        ForEach(activeDay.entries) { entry in
                            ledgerEntryRow(entry, showDate: false, expenseColor: expenseColor, rentalColor: rentalColor)
                        }
                    }
                }
            } else if !showAllLedgerRows, composerMode == nil {
                if model.entries.isEmpty {
                    Text(L("Click a cell to view or record"))
                        .font(ZType.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(model.entries.prefix(5))) { entry in
                            ledgerEntryRow(entry, showDate: true, expenseColor: expenseColor, rentalColor: rentalColor)
                        }
                    }
                }
            }
        }
        .cardSurface()
    }

    private func allRecordsCard(
        model: SubscriptionHeatmapYear,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.entries.isEmpty {
                Text(prefersChinese ? "\(model.year) 年明细 (\(model.entries.count))" :
                    "\(model.year) Entries (\(model.entries.count))")
                    .font(ZType.microSemibold)
                    .foregroundStyle(.secondary)
                VStack(spacing: 6) {
                    ForEach(model.entries) { entry in
                        ledgerEntryRow(entry, showDate: true, expenseColor: expenseColor, rentalColor: rentalColor)
                    }
                }
            }

            if !model.undatedEntries.isEmpty {
                if !model.entries.isEmpty {
                    CardHairline()
                }
                Text("\(L("Undated")) (\(model.undatedEntries.count))")
                    .font(ZType.microSemibold)
                    .foregroundStyle(.secondary)
                VStack(spacing: 6) {
                    ForEach(model.undatedEntries) { entry in
                        ledgerEntryRow(entry, showDate: true, expenseColor: expenseColor, rentalColor: rentalColor)
                    }
                }
            }
        }
        .cardSurface()
    }

    private func ledgerEntryRow(
        _ entry: SubscriptionLedgerEntry,
        showDate: Bool,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        let sub = entry.subscription
        let badgeColor = sub.isIncome ? rentalColor : expenseColor
        let isPendingDelete = pendingDeleteEntryID == entry.id
        let isDeleteHovered = hoveredDeleteEntryID == entry.id
        let criticalColor = ZColor.critical(for: colorScheme)
        let rowShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return HStack(alignment: .center, spacing: 8) {
            AgentIconView(
                clientID: entry.agentID,
                size: 16,
                ringColor: isPendingDelete
                    ? criticalColor.opacity(colorScheme == .dark ? 0.45 : 0.35)
                    : Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
            )

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(AgentStyle.displayName(for: entry.agentID))
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(sub.isIncome ? L("Rental") : L("Subscription"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(badgeColor.opacity(colorScheme == .dark ? 0.18 : 0.11), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
                if showDate {
                    Text(entry.dateKey ?? L("Undated"))
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if isPendingDelete {
                HStack(spacing: 6) {
                    Button {
                        deleteLedgerEntry(entry)
                    } label: {
                        Text(L("Delete"))
                            .font(ZType.microSemibold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(criticalColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)

                    Button {
                        cancelPendingDelete()
                    } label: {
                        Text(L("Cancel"))
                            .font(ZType.microMedium)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .layoutPriority(1)
            } else {
                Text(sub.formatted)
                    .font(ZType.rowMetric)
                    .foregroundStyle(badgeColor)
                    .lineLimit(1)

                HStack(spacing: 10) {
                    Button {
                        openLedgerEdit(entry)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibleIconButton(L("Edit"))

                    Button {
                        armPendingDelete(entry.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(isDeleteHovered ? criticalColor : Color.secondary.opacity(0.78))
                            .frame(width: 22, height: 22)
                            .background(
                                isDeleteHovered
                                    ? criticalColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                                    : .clear,
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibleIconButton(L("Remove"))
                    .onHover { inside in
                        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                            if inside {
                                hoveredDeleteEntryID = entry.id
                            } else if hoveredDeleteEntryID == entry.id {
                                hoveredDeleteEntryID = nil
                            }
                        }
                    }
                }
                .padding(.leading, 2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isPendingDelete
                ? criticalColor.opacity(colorScheme == .dark ? 0.14 : 0.08)
                : Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035),
            in: rowShape
        )
        .overlay {
            rowShape.strokeBorder(
                isPendingDelete
                    ? criticalColor.opacity(colorScheme == .dark ? 0.34 : 0.26)
                    : Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.05),
                lineWidth: isPendingDelete ? 0.75 : 0.5
            )
        }
    }

    private func exportNoticeBanner(_ notice: Store.ExportNotice) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ZColor.positive(for: colorScheme))
            Text("\(L("Saved")) \(notice.url.lastPathComponent)")
                .font(ZType.captionMedium)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Button(L("Reveal in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([notice.url])
            }
            .font(ZType.microSemibold)
            .foregroundStyle(Color.accentColor)
            .buttonStyle(.plain)
            Button {
                store.dismissExportNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .accessibleIconButton(L("Dismiss"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            ZColor.positive(for: colorScheme).opacity(colorScheme == .dark ? 0.14 : 0.10),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(ZColor.positive(for: colorScheme).opacity(0.28), lineWidth: 0.5)
        }
    }

    private func undatedEvergreenNoticeRow(count: Int) -> some View {
        let enText = "\(count) undated evergreen \(count == 1 ? "entry" : "entries") included in totals"
        return HStack(spacing: 6) {
            Text(prefersChinese ? "包含 \(count) 笔未设日期常驻订阅（已计入汇总）" : enText)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
            Spacer()
            Button(L("View")) {
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    showAllLedgerRows = true
                }
            }
            .font(ZType.microMedium)
            .foregroundStyle(Color.accentColor)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
    }

    static func canExport(model: SubscriptionHeatmapYear) -> Bool {
        model.hasExportableEntries
    }

    static func shouldShowUndatedNotice(showAllLedgerRows: Bool, model: SubscriptionHeatmapYear) -> Bool {
        !showAllLedgerRows && !model.undatedEntries.isEmpty
    }

    // MARK: - Actions

    private func shiftYear(by delta: Int) {
        let next = min(2100, max(2020, state.year + delta))
        guard next != state.year else { return }
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            state.year = next
            selectedDayKey = nil
            hoveredDay = nil
            clearPendingDeleteState()
        }
    }

    private func defaultDateForYear(calendar: Calendar) -> String {
        let todayYear = calendar.component(.year, from: referenceDate)
        if state.year == todayYear {
            return SubscriptionFmt.dateKey(from: referenceDate, calendar: calendar)
        }
        return String(format: "%04d-01-01", state.year)
    }

    private func preferredDefaultAgent() -> String {
        if let firstActive = store.snapshot?.agents.first(where: { store.isAgentInstalled($0.id) })?.id {
            return firstActive
        }
        if let firstSub = store.subscriptions.keys.sorted().first {
            return firstSub
        }
        return "claude"
    }

    private func openLedgerAdd(dateKey: String) {
        clearPendingDeleteState()
        composerInitialAgentID = preferredDefaultAgent()
        composerInitialIsIncome = false
        composerInitialAmount = ""
        composerInitialCurrency = .defaultForLocale
        composerInitialCycle = .monthly
        composerInitialDateKey = dateKey
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            composerMode = .ledgerAdd
        }
        composerScrollRequestID += 1
    }

    private func openLedgerEdit(_ entry: SubscriptionLedgerEntry) {
        clearPendingDeleteState()
        composerInitialAgentID = entry.agentID
        composerInitialIsIncome = entry.subscription.isIncome
        composerInitialAmount = SubscriptionFmt.plainNumber(abs(entry.subscription.amount))
        composerInitialCurrency = entry.subscription.currency
        composerInitialCycle = entry.subscription.cycle
        composerInitialDateKey = entry.dateKey
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            composerMode = .ledgerEdit(originalAgentID: entry.agentID, originalID: entry.id)
        }
        composerScrollRequestID += 1
    }

    private func applySavedDate(_ resolvedDate: String?, calendar: Calendar) {
        guard let resolvedDate, let date = SubscriptionFmt.date(from: resolvedDate, calendar: calendar) else {
            return
        }
        state.year = calendar.component(.year, from: date)
        selectedDayKey = resolvedDate
    }

    private func closeComposer() {
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            composerMode = nil
        }
    }

    static func armPendingDelete(_ entryID: UUID, pendingID: inout UUID?) {
        pendingID = entryID
    }

    static func cancelPendingDelete(pendingID: inout UUID?) {
        pendingID = nil
    }

    @MainActor
    @discardableResult
    static func confirmPendingDelete(
        _ entry: SubscriptionLedgerEntry,
        pendingID: inout UUID?,
        in store: Store
    ) -> Bool {
        guard pendingID == entry.id else { return false }
        pendingID = nil
        store.removeSubscription(id: entry.id, for: entry.agentID)
        return true
    }

    private func armPendingDelete(_ entryID: UUID) {
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            Self.armPendingDelete(entryID, pendingID: &pendingDeleteEntryID)
            hoveredDeleteEntryID = nil
        }
    }

    private func cancelPendingDelete() {
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            Self.cancelPendingDelete(pendingID: &pendingDeleteEntryID)
            hoveredDeleteEntryID = nil
        }
    }

    private func clearPendingDeleteState() {
        Self.cancelPendingDelete(pendingID: &pendingDeleteEntryID)
        hoveredDeleteEntryID = nil
    }

    private func deleteLedgerEntry(_ entry: SubscriptionLedgerEntry) {
        if case let .ledgerEdit(_, editingID) = composerMode, editingID == entry.id {
            closeComposer()
        }
        if hoveredDeleteEntryID == entry.id {
            hoveredDeleteEntryID = nil
        }
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            _ = Self.confirmPendingDelete(entry, pendingID: &pendingDeleteEntryID, in: store)
        }
    }
}
