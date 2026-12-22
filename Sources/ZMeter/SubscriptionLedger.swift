import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZMeterCore

// MARK: - Ledger & Heatmap Data Model

struct SubscriptionLedgerEntry: Identifiable, Equatable {
    let id: UUID
    let agentID: String
    let subscription: AgentSubscription
    let dateKey: String?
}

struct SubscriptionHeatmapDay: Identifiable, Equatable {
    enum Kind: Equatable {
        case empty
        case expense(level: Int)
        case rental(level: Int)
        case mixed(expenseLevel: Int, rentalLevel: Int)
    }

    var id: String { dateKey }
    let dateKey: String
    let date: Date
    let entries: [SubscriptionLedgerEntry]
    let expenseCount: Int
    let rentalCount: Int
    let expenseTotal: String?
    let rentalTotal: String?
    let netTotal: String?
    let kind: Kind

    var hasEntries: Bool { !entries.isEmpty }
}

struct SubscriptionHeatmapMonthLabel: Identifiable, Equatable {
    var id: Int { month }
    let month: Int
    let columnIndex: Int
    let title: String
}

struct SubscriptionAgentLedgerSummary: Identifiable, Equatable {
    var id: String { agentID }
    let agentID: String
    let entryCount: Int
    let expenseCount: Int
    let rentalCount: Int
    let expenseTotal: String?
    let rentalTotal: String?
    let netTotal: String?
    let isNetIncome: Bool
}

struct SubscriptionHeatmapYear: Equatable {
    let year: Int
    let weeks: [[SubscriptionHeatmapDay?]]
    let monthLabels: [SubscriptionHeatmapMonthLabel]
    let dayByKey: [String: SubscriptionHeatmapDay]
    let columnIndexByDayKey: [String: Int]
    let entries: [SubscriptionLedgerEntry]
    let undatedEntries: [SubscriptionLedgerEntry]
    let expenseTotal: String?
    let rentalTotal: String?
    let netTotal: String?
    let isNetIncome: Bool
    let expenseCount: Int
    let rentalCount: Int
    let datedExpenseCount: Int
    let evergreenExpenseCount: Int
    let datedRentalCount: Int
    let evergreenRentalCount: Int
    let agentSummaries: [SubscriptionAgentLedgerSummary]

    var hasExportableEntries: Bool {
        !entries.isEmpty || !undatedEntries.isEmpty
    }

    func expenseSubtitle(chinese: Bool = prefersChinese) -> String {
        Self.entryCountSubtitle(
            dated: datedExpenseCount,
            evergreen: evergreenExpenseCount,
            hasAnyUndated: !undatedEntries.isEmpty,
            chinese: chinese
        )
    }

    func rentalSubtitle(chinese: Bool = prefersChinese) -> String {
        Self.entryCountSubtitle(
            dated: datedRentalCount,
            evergreen: evergreenRentalCount,
            hasAnyUndated: !undatedEntries.isEmpty,
            chinese: chinese
        )
    }

    static func entryCountSubtitle(
        dated: Int,
        evergreen: Int,
        hasAnyUndated: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        if evergreen > 0, dated > 0 {
            return chinese ? "\(dated) 笔按日 · \(evergreen) 笔常驻" : "\(dated) dated · \(evergreen) evergreen"
        }
        if evergreen > 0 {
            return chinese ? "\(evergreen) 笔常驻" : "\(evergreen) evergreen"
        }
        if hasAnyUndated, dated > 0 {
            return chinese ? "\(dated) 笔按日" : "\(dated) dated"
        }
        return chinese ? "\(dated) 笔" : "\(dated) \(dated == 1 ? "entry" : "entries")"
    }
}

enum SubscriptionLedgerBuilder {
    private static let enMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                   "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func availableYears(
        from subscriptions: [String: [AgentSubscription]],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [Int] {
        var years: Set<Int> = [calendar.component(.year, from: referenceDate)]
        for items in subscriptions.values {
            for sub in items where sub.isValid {
                if let key = sub.startDate,
                   let date = SubscriptionFmt.date(from: key, calendar: calendar)
                {
                    years.insert(calendar.component(.year, from: date))
                }
            }
        }
        return years.sorted()
    }

    static func buildYear(
        _ year: Int,
        from subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current,
        includeAgentSummaries: Bool = true
    ) -> SubscriptionHeatmapYear {
        var datedByDay: [String: [SubscriptionLedgerEntry]] = [:]
        var yearEntries: [SubscriptionLedgerEntry] = []
        var undatedEntries: [SubscriptionLedgerEntry] = []

        for (agentID, items) in subscriptions {
            for sub in items where sub.isValid {
                let entry = SubscriptionLedgerEntry(
                    id: sub.id,
                    agentID: agentID,
                    subscription: sub,
                    dateKey: sub.startDate
                )
                guard let key = sub.startDate,
                      let date = SubscriptionFmt.date(from: key, calendar: calendar) else
                {
                    undatedEntries.append(entry)
                    continue
                }
                if calendar.component(.year, from: date) == year {
                    datedByDay[key, default: []].append(entry)
                    yearEntries.append(entry)
                }
            }
        }

        let sortEntries: (SubscriptionLedgerEntry, SubscriptionLedgerEntry) -> Bool = { lhs, rhs in
            let lKey = lhs.dateKey ?? ""
            let rKey = rhs.dateKey ?? ""
            if lKey != rKey { return lKey > rKey }
            let lName = AgentStyle.displayName(for: lhs.agentID)
            let rName = AgentStyle.displayName(for: rhs.agentID)
            if lName != rName { return lName < rName }
            return lhs.subscription.amount > rhs.subscription.amount
        }
        yearEntries.sort(by: sortEntries)
        undatedEntries.sort(by: sortEntries)

        var maxExpenseMag = 0.0
        var maxRentalMag = 0.0
        for entries in datedByDay.values {
            let expMag = entries
                .filter { $0.subscription.amount > 0 }
                .reduce(0.0) { $0 + normalizedMagnitude($1.subscription.amount, currency: $1.subscription.currency) }
            let rentMag = entries
                .filter { $0.subscription.amount < 0 }
                .reduce(0.0) { $0 + normalizedMagnitude($1.subscription.amount, currency: $1.subscription.currency) }
            maxExpenseMag = max(maxExpenseMag, expMag)
            maxRentalMag = max(maxRentalMag, rentMag)
        }

        let jan1 = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date()
        let totalDays = calendar.range(of: .day, in: .year, for: jan1)?.count ?? 365
        let jan1Weekday = calendar.component(.weekday, from: jan1)
        let jan1Row = (jan1Weekday + 5) % 7
        let totalSlots = jan1Row + totalDays
        let weekCount = max(1, (totalSlots + 6) / 7)

        var weeks = Array(
            repeating: [SubscriptionHeatmapDay?](repeating: nil, count: 7),
            count: weekCount
        )
        var monthLabels: [SubscriptionHeatmapMonthLabel] = []
        monthLabels.reserveCapacity(12)
        var dayByKey: [String: SubscriptionHeatmapDay] = [:]
        dayByKey.reserveCapacity(totalDays)
        var columnIndexByDayKey: [String: Int] = [:]
        columnIndexByDayKey.reserveCapacity(totalDays)
        let yearPrefix = String(format: "%04d-", year)

        for offset in 0 ..< totalDays {
            guard let date = calendar.date(byAdding: .day, value: offset, to: jan1) else { continue }
            let slot = jan1Row + offset
            let col = slot / 7
            let row = slot % 7
            let comps = calendar.dateComponents([.month, .day], from: date)
            let month = comps.month ?? 1
            let dayNum = comps.day ?? 1

            if dayNum == 1 {
                let title = prefersChinese ? "\(month)月" : enMonths[max(0, min(11, month - 1))]
                monthLabels.append(SubscriptionHeatmapMonthLabel(month: month, columnIndex: col, title: title))
            }

            let key = "\(yearPrefix)\(month < 10 ? "0" : "")\(month)-\(dayNum < 10 ? "0" : "")\(dayNum)"
            let dayModel: SubscriptionHeatmapDay
            if let rawDayEntries = datedByDay[key], !rawDayEntries.isEmpty {
                let dayEntries = rawDayEntries.count > 1 ? rawDayEntries.sorted(by: sortEntries) : rawDayEntries
                let expenses = dayEntries.filter { $0.subscription.amount > 0 }
                let rentals = dayEntries.filter { $0.subscription.amount < 0 }

                let expTotal = expenses.isEmpty
                    ? nil
                    : SubscriptionFmt.formatCurrencyTotals(
                        expenses.map { ($0.subscription.currency, $0.subscription.amount) },
                        unit: ""
                    )
                let rentTotal = rentals.isEmpty
                    ? nil
                    : SubscriptionFmt.formatCurrencyTotals(
                        rentals.map { ($0.subscription.currency, abs($0.subscription.amount)) },
                        unit: ""
                    )
                let netTotal = SubscriptionFmt.formatCurrencyTotals(
                    dayEntries.map { ($0.subscription.currency, $0.subscription.amount) },
                    unit: ""
                )

                let expMag = expenses.reduce(0.0) {
                    $0 + normalizedMagnitude($1.subscription.amount, currency: $1.subscription.currency)
                }
                let rentMag = rentals.reduce(0.0) {
                    $0 + normalizedMagnitude($1.subscription.amount, currency: $1.subscription.currency)
                }

                let kind: SubscriptionHeatmapDay.Kind = if expenses.isEmpty, rentals.isEmpty {
                    .empty
                } else if !expenses.isEmpty, !rentals.isEmpty {
                    .mixed(
                        expenseLevel: intensityLevel(expMag, maxValue: maxExpenseMag),
                        rentalLevel: intensityLevel(rentMag, maxValue: maxRentalMag)
                    )
                } else if !expenses.isEmpty {
                    .expense(level: intensityLevel(expMag, maxValue: maxExpenseMag))
                } else {
                    .rental(level: intensityLevel(rentMag, maxValue: maxRentalMag))
                }

                dayModel = SubscriptionHeatmapDay(
                    dateKey: key,
                    date: date,
                    entries: dayEntries,
                    expenseCount: expenses.count,
                    rentalCount: rentals.count,
                    expenseTotal: expTotal,
                    rentalTotal: rentTotal,
                    netTotal: netTotal,
                    kind: kind
                )
            } else {
                dayModel = SubscriptionHeatmapDay(
                    dateKey: key,
                    date: date,
                    entries: [],
                    expenseCount: 0,
                    rentalCount: 0,
                    expenseTotal: nil,
                    rentalTotal: nil,
                    netTotal: nil,
                    kind: .empty
                )
            }
            weeks[col][row] = dayModel
            dayByKey[key] = dayModel
            columnIndexByDayKey[key] = col
        }

        let datedExpenses = yearEntries.filter { $0.subscription.amount > 0 }
        let datedRentals = yearEntries.filter { $0.subscription.amount < 0 }
        let evergreenExpenses = undatedEntries.filter { $0.subscription.amount > 0 }
        let evergreenRentals = undatedEntries.filter { $0.subscription.amount < 0 }
        let countedEntries = yearEntries + undatedEntries
        let allExpenses = datedExpenses + evergreenExpenses
        let allRentals = datedRentals + evergreenRentals

        let expenseTotal = SubscriptionFmt.formatCurrencyTotals(
            allExpenses.map { ($0.subscription.currency, $0.subscription.amount) },
            unit: ""
        )
        let rentalTotal = SubscriptionFmt.formatCurrencyTotals(
            allRentals.map { ($0.subscription.currency, abs($0.subscription.amount)) },
            unit: ""
        )
        let netPairs = countedEntries.map { ($0.subscription.currency, $0.subscription.amount) }
        let netTotal = SubscriptionFmt.formatCurrencyTotals(netPairs, unit: "")
        let isNetIncome = isNetNegative(netPairs)

        let agentSummaries: [SubscriptionAgentLedgerSummary]
        if includeAgentSummaries {
            let groupedByAgent = Dictionary(grouping: countedEntries, by: \.agentID)
            agentSummaries = groupedByAgent.map { agentID, entries in
                let agentExp = entries.filter { $0.subscription.amount > 0 }
                let agentRent = entries.filter { $0.subscription.amount < 0 }
                let agentNetPairs = entries.map { ($0.subscription.currency, $0.subscription.amount) }
                return SubscriptionAgentLedgerSummary(
                    agentID: agentID,
                    entryCount: entries.count,
                    expenseCount: agentExp.count,
                    rentalCount: agentRent.count,
                    expenseTotal: SubscriptionFmt.formatCurrencyTotals(
                        agentExp.map { ($0.subscription.currency, $0.subscription.amount) },
                        unit: ""
                    ),
                    rentalTotal: SubscriptionFmt.formatCurrencyTotals(
                        agentRent.map { ($0.subscription.currency, abs($0.subscription.amount)) },
                        unit: ""
                    ),
                    netTotal: SubscriptionFmt.formatCurrencyTotals(agentNetPairs, unit: ""),
                    isNetIncome: isNetNegative(agentNetPairs)
                )
            }
            .sorted { lhs, rhs in
                if lhs.entryCount != rhs.entryCount { return lhs.entryCount > rhs.entryCount }
                return AgentStyle.displayName(for: lhs.agentID) < AgentStyle.displayName(for: rhs.agentID)
            }
        } else {
            agentSummaries = []
        }

        return SubscriptionHeatmapYear(
            year: year,
            weeks: weeks,
            monthLabels: monthLabels,
            dayByKey: dayByKey,
            columnIndexByDayKey: columnIndexByDayKey,
            entries: yearEntries,
            undatedEntries: undatedEntries,
            expenseTotal: expenseTotal,
            rentalTotal: rentalTotal,
            netTotal: netTotal,
            isNetIncome: isNetIncome,
            expenseCount: allExpenses.count,
            rentalCount: allRentals.count,
            datedExpenseCount: datedExpenses.count,
            evergreenExpenseCount: evergreenExpenses.count,
            datedRentalCount: datedRentals.count,
            evergreenRentalCount: evergreenRentals.count,
            agentSummaries: agentSummaries
        )
    }

    private static func normalizedMagnitude(_ amount: Double, currency: SubscriptionCurrency) -> Double {
        abs(amount) * (currency == .usd ? 7.2 : 1.0)
    }

    private static func intensityLevel(_ value: Double, maxValue: Double) -> Int {
        guard value > 0, maxValue > 0 else { return 1 }
        let ratio = value / maxValue
        if ratio >= 0.72 { return 3 }
        if ratio >= 0.34 { return 2 }
        return 1
    }

    static func isNetNegative(_ pairs: [(SubscriptionCurrency, Double)]) -> Bool {
        var totals: [SubscriptionCurrency: Double] = [:]
        for (currency, val) in pairs {
            totals[currency, default: 0] += val
        }
        let nonZero = totals.values.filter { abs($0) >= 0.005 }
        return !nonZero.isEmpty && nonZero.allSatisfy { $0 < 0 }
    }
}

// MARK: - Heatmap Colors & Grid View

enum SubscriptionHeatmapColor {
    static func expenseFill(level: Int, colorScheme: ColorScheme) -> Color {
        if colorScheme == .dark {
            switch level {
            case 1: Color(red: 0.95, green: 0.42, blue: 0.40).opacity(0.75)
            case 2: Color(red: 0.94, green: 0.30, blue: 0.29)
            default: Color(red: 0.84, green: 0.17, blue: 0.17)
            }
        } else {
            switch level {
            case 1: Color(red: 0.96, green: 0.45, blue: 0.44)
            case 2: Color(red: 0.89, green: 0.25, blue: 0.24)
            default: Color(red: 0.72, green: 0.13, blue: 0.13)
            }
        }
    }

    static func rentalFill(level: Int, colorScheme: ColorScheme) -> Color {
        if colorScheme == .dark {
            switch level {
            case 1: Color(red: 0.25, green: 0.74, blue: 0.42).opacity(0.75)
            case 2: Color(red: 0.18, green: 0.72, blue: 0.37)
            default: Color(red: 0.12, green: 0.58, blue: 0.28)
            }
        } else {
            switch level {
            case 1: Color(red: 0.36, green: 0.78, blue: 0.49)
            case 2: Color(red: 0.14, green: 0.58, blue: 0.28)
            default: Color(red: 0.08, green: 0.42, blue: 0.19)
            }
        }
    }

    static func emptyFill(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.09)
            : Color(red: 0.905, green: 0.916, blue: 0.930)
    }

    static func expenseAccent(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.98, green: 0.42, blue: 0.40)
            : Color(red: 0.78, green: 0.17, blue: 0.17)
    }

    static func rentalAccent(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.24, green: 0.78, blue: 0.44)
            : Color(red: 0.09, green: 0.50, blue: 0.24)
    }
}

struct SubscriptionHeatmapGridView: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    let model: SubscriptionHeatmapYear
    var selectedDateKey: String?
    var scrollable: Bool = true
    var cellSize: CGFloat = 9.5
    var cellSpacing: CGFloat = 2.5
    var initialScrollDateKey: String?
    var onHoverDay: ((SubscriptionHeatmapDay?) -> Void)?
    var onSelectDay: ((SubscriptionHeatmapDay) -> Void)?

    static func == (lhs: SubscriptionHeatmapGridView, rhs: SubscriptionHeatmapGridView) -> Bool {
        lhs.model == rhs.model
            && lhs.selectedDateKey == rhs.selectedDateKey
            && lhs.scrollable == rhs.scrollable
            && lhs.cellSize == rhs.cellSize
            && lhs.cellSpacing == rhs.cellSpacing
            && lhs.initialScrollDateKey == rhs.initialScrollDateKey
            && (lhs.onSelectDay == nil) == (rhs.onSelectDay == nil)
    }

    private var gridWidth: CGFloat {
        let count = model.weeks.count
        guard count > 0 else { return 0 }
        return CGFloat(count) * cellSize + CGFloat(count - 1) * cellSpacing
    }

    private var weekdayLabelWidth: CGFloat {
        prefersChinese ? 24 : 23
    }

    private var monthHeaderHeight: CGFloat { 14 }

    var body: some View {
        HStack(alignment: .top, spacing: 5) {
            VStack(alignment: .trailing, spacing: 4) {
                Color.clear
                    .frame(width: weekdayLabelWidth, height: monthHeaderHeight)
                weekdayAxis
            }
            .frame(width: weekdayLabelWidth)

            if scrollable {
                ScrollView(.horizontal, showsIndicators: false) {
                    gridContent
                        .background {
                            HeatmapScrollPositioner(
                                scrollToken: "\(model.year):\(initialScrollDateKey ?? "")",
                                targetFraction: targetColumnFraction()
                            )
                        }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                gridContent
            }
        }
    }

    private var weekdayAxis: some View {
        VStack(alignment: .trailing, spacing: cellSpacing) {
            ForEach(0 ..< 7, id: \.self) { row in
                Text(weekdayLabel(for: row))
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(Color.secondary.opacity(0.85))
                    .lineLimit(1)
                    .frame(width: weekdayLabelWidth, height: cellSize, alignment: .trailing)
            }
        }
    }

    private func weekdayLabel(for row: Int) -> String {
        switch row {
        case 0: L("Mon")
        case 2: L("Wed")
        case 4: L("Fri")
        default: ""
        }
    }

    private var gridContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: gridWidth, height: monthHeaderHeight)
                ForEach(model.monthLabels) { item in
                    Text(item.title)
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .offset(x: CGFloat(item.columnIndex) * (cellSize + cellSpacing), y: 0)
                }
            }
            .frame(width: gridWidth, height: monthHeaderHeight, alignment: .topLeading)

            HStack(alignment: .top, spacing: cellSpacing) {
                ForEach(Array(model.weeks.enumerated()), id: \.offset) { colIndex, column in
                    VStack(spacing: cellSpacing) {
                        ForEach(0 ..< 7, id: \.self) { row in
                            if let day = column[row] {
                                dayCell(day)
                            } else {
                                Color.clear
                                    .frame(width: cellSize, height: cellSize)
                            }
                        }
                    }
                    .id(colIndex)
                }
            }
        }
    }

    struct DayCellAccessibilityInfo: Equatable {
        let label: String
        let value: String
        let hint: String
        let isSelected: Bool
    }

    static func accessibilityInfo(
        for day: SubscriptionHeatmapDay,
        isSelected: Bool,
        interactive: Bool = true,
        chinese: Bool = prefersChinese
    ) -> DayCellAccessibilityInfo {
        var valueParts: [String] = []
        if let exp = day.expenseTotal {
            valueParts.append("\(L("Subscription", chinese: chinese)) \(exp)")
        }
        if let rent = day.rentalTotal {
            valueParts.append("\(L("Rental income", chinese: chinese)) \(rent)")
        }
        if valueParts.isEmpty {
            valueParts.append(L("No entries", chinese: chinese))
        }
        let separator = chinese ? "，" : ", "
        let hint: String = if !interactive {
            ""
        } else if day.entries.isEmpty {
            L("Select to record entry", chinese: chinese)
        } else {
            L("Select to view or record entries", chinese: chinese)
        }
        return DayCellAccessibilityInfo(
            label: day.dateKey,
            value: valueParts.joined(separator: separator),
            hint: hint,
            isSelected: isSelected
        )
    }

    private func dayCellVisual(_ day: SubscriptionHeatmapDay, isSelected: Bool) -> some View {
        let radius = max(2.0, cellSize * 0.24)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        return ZStack {
            switch day.kind {
            case .empty:
                shape.fill(SubscriptionHeatmapColor.emptyFill(for: colorScheme))
            case let .expense(level):
                shape.fill(SubscriptionHeatmapColor.expenseFill(level: level, colorScheme: colorScheme))
            case let .rental(level):
                shape.fill(SubscriptionHeatmapColor.rentalFill(level: level, colorScheme: colorScheme))
            case let .mixed(expenseLevel, rentalLevel):
                DiagonalSplitCell(
                    topLeftColor: SubscriptionHeatmapColor.expenseFill(level: expenseLevel, colorScheme: colorScheme),
                    bottomRightColor: SubscriptionHeatmapColor.rentalFill(level: rentalLevel, colorScheme: colorScheme),
                    cornerRadius: radius
                )
            }
        }
        .frame(width: cellSize, height: cellSize)
        .overlay {
            if isSelected {
                shape.strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
        }
    }

    @ViewBuilder
    private func dayCell(_ day: SubscriptionHeatmapDay) -> some View {
        let isSelected = selectedDateKey == day.dateKey
        let cell = dayCellVisual(day, isSelected: isSelected)

        if let onSelectDay {
            let a11y = Self.accessibilityInfo(for: day, isSelected: isSelected)
            Button {
                onSelectDay(day)
            } label: {
                cell
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside {
                    onHoverDay?(day)
                } else {
                    onHoverDay?(nil)
                }
            }
            .help(tooltip(for: day))
            .accessibilityLabel(a11y.label)
            .accessibilityValue(a11y.value)
            .accessibilityHint(a11y.hint)
            .accessibilityAddTraits(a11y.isSelected ? .isSelected : [])
        } else {
            let a11y = Self.accessibilityInfo(for: day, isSelected: isSelected, interactive: false)
            cell
                .accessibilityElement()
                .accessibilityLabel(a11y.label)
                .accessibilityValue(a11y.value)
        }
    }

    private func tooltip(for day: SubscriptionHeatmapDay) -> String {
        var parts = [day.dateKey]
        if let exp = day.expenseTotal {
            parts.append("\(L("Subscription")) \(exp)")
        }
        if let rent = day.rentalTotal {
            parts.append("\(L("Rental income")) \(rent)")
        }
        if day.entries.isEmpty {
            parts.append(L("Click cell to record"))
        }
        return parts.joined(separator: " · ")
    }

    private func targetColumnFraction() -> CGFloat {
        guard model.weeks.count > 1, let col = targetColumnIndex() else { return 1.0 }
        return CGFloat(col) / CGFloat(model.weeks.count - 1)
    }

    private func targetColumnIndex() -> Int? {
        let key = initialScrollDateKey
            ?? model.entries.first?.dateKey
            ?? SubscriptionFmt.todayDateKey()
        if let colIndex = model.columnIndexByDayKey[key] {
            return colIndex
        }
        return max(0, model.weeks.count - 1)
    }
}

private struct HeatmapScrollPositioner: NSViewRepresentable {
    let scrollToken: String
    let targetFraction: CGFloat

    func makeNSView(context _: Context) -> HeatmapScrollHelperNSView {
        let view = HeatmapScrollHelperNSView(frame: .zero)
        view.scrollToken = scrollToken
        view.targetFraction = targetFraction
        return view
    }

    func updateNSView(_ nsView: HeatmapScrollHelperNSView, context _: Context) {
        nsView.scrollToken = scrollToken
        nsView.targetFraction = targetFraction
        nsView.applyInitialScrollIfNeeded()
    }
}

private final class HeatmapScrollHelperNSView: NSView {
    var scrollToken: String = ""
    var targetFraction: CGFloat = 1.0
    private var appliedToken: String?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            self?.applyInitialScrollIfNeeded()
        }
    }

    override func layout() {
        super.layout()
        applyInitialScrollIfNeeded()
    }

    func applyInitialScrollIfNeeded() {
        guard appliedToken != scrollToken,
              let scrollView = enclosingScrollView,
              let docView = scrollView.documentView else { return }
        let docWidth = docView.bounds.width
        let clipWidth = scrollView.contentView.bounds.width
        let maxOffset = max(0, docWidth - clipWidth)
        guard maxOffset > 1 else { return }
        appliedToken = scrollToken
        let targetX = min(maxOffset, max(0, maxOffset * targetFraction))
        scrollView.contentView.setBoundsOrigin(NSPoint(x: targetX, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

private struct DiagonalSplitCell: View {
    let topLeftColor: Color
    let bottomRightColor: Color
    let cornerRadius: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Path { path in
                    path.move(to: .zero)
                    path.addLine(to: CGPoint(x: w, y: 0))
                    path.addLine(to: CGPoint(x: 0, y: h))
                    path.closeSubpath()
                }
                .fill(topLeftColor)

                Path { path in
                    path.move(to: CGPoint(x: w, y: 0))
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.addLine(to: CGPoint(x: 0, y: h))
                    path.closeSubpath()
                }
                .fill(bottomRightColor)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

// MARK: - Shareable PNG Ledger Card

struct SubscriptionLedgerCardView: View {
    let model: SubscriptionHeatmapYear
    let generatedAt: Date

    private var ink: Color { ExportCardStyle.ink }
    private var sub: Color { ExportCardStyle.sub }
    private var hairline: Color { ExportCardStyle.hairline }
    private var headerRule: Color { ExportCardStyle.headerRule }
    private var cardBorder: Color { ExportCardStyle.cardBorder }
    private let accent = Color(red: 0.24, green: 0.45, blue: 0.86)
    private let expenseRed = SubscriptionHeatmapColor.expenseAccent(for: .light)
    private let rentalGreen = SubscriptionHeatmapColor.rentalAccent(for: .light)

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            heatmapCard
            if !model.agentSummaries.isEmpty {
                agentSummaryCard
            }
            if !model.entries.isEmpty || !model.undatedEntries.isEmpty {
                detailTableCard
            }
            footer
        }
        .exportCardCanvas(width: 680, padding: 24)
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 5) {
                    Circle()
                        .fill(accent)
                        .frame(width: 6, height: 6)
                    Text(prefersChinese ? "ZMeter · 订阅与出租费用账本" : "ZMETER · SUBSCRIPTION LEDGER")
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(prefersChinese ? 0 : 1.0)
                        .foregroundStyle(accent)
                }
                Text(prefersChinese ? "\(String(model.year)) 年费用总览" : "\(String(model.year)) Cost Ledger")
                    .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(ink)
            }
            Spacer()
            Text(L("generated at") + " " + ExportCardStyle.formattedStamp(from: generatedAt))
                .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                .foregroundStyle(sub)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.90), in: Capsule())
                .overlay { Capsule().strokeBorder(cardBorder, lineWidth: 0.6) }
        }
    }

    private var heatmapCard: some View {
        let zeroText = SubscriptionFmt.amount(0, currency: .defaultForLocale)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text(L("Annual ledger heatmap"))
                    .font(.system(size: 10, weight: .bold))
                    .tracking(prefersChinese ? 0 : 0.8)
                    .foregroundStyle(sub)
                Spacer()
                legendDot(color: expenseRed, label: L("Subscription"))
                legendDot(color: rentalGreen, label: L("Rental"))
                mixedLegendChip
            }

            SubscriptionHeatmapGridView(
                model: model,
                scrollable: false,
                cellSize: 8.6,
                cellSpacing: 2.3
            )

            Rectangle().fill(hairline).frame(height: 0.8)

            HStack(alignment: .top, spacing: 12) {
                summaryKPI(
                    title: L("Subscription expense"),
                    value: model.expenseTotal ?? zeroText,
                    subtitle: model.expenseSubtitle(),
                    color: model.expenseTotal == nil ? sub : expenseRed
                )
                kpiDivider
                summaryKPI(
                    title: L("Rental income"),
                    value: model.rentalTotal ?? zeroText,
                    subtitle: model.rentalSubtitle(),
                    color: model.rentalTotal == nil ? sub : rentalGreen
                )
                kpiDivider
                summaryKPI(
                    title: L("Total cost"),
                    value: model.netTotal ?? zeroText,
                    subtitle: model.isNetIncome ? L("Net income") : L("Net total"),
                    color: model.isNetIncome ? rentalGreen : ink
                )
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .exportCardSurface(elevated: true)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(sub)
        }
    }

    private var mixedLegendChip: some View {
        HStack(spacing: 4) {
            DiagonalSplitCell(topLeftColor: expenseRed, bottomRightColor: rentalGreen, cornerRadius: 2)
                .frame(width: 8, height: 8)
            Text(L("Mixed"))
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(sub)
        }
    }

    private var kpiDivider: some View {
        Rectangle()
            .fill(hairline)
            .frame(width: 0.8)
            .padding(.vertical, 2)
    }

    private func summaryKPI(title: String, value: String, subtitle: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(sub)
            Text(value)
                .font(.system(size: 16.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(subtitle)
                .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                .foregroundStyle(sub)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var agentSummaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Per-agent cost summary"))
                .font(.system(size: 10, weight: .bold))
                .tracking(prefersChinese ? 0 : 0.8)
                .foregroundStyle(sub)

            HStack(spacing: 8) {
                Text(L("Agent"))
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(sub)
                    .frame(maxWidth: .infinity, alignment: .leading)
                tableHead(L("Entries"), 52)
                tableHead(L("Subscription expense"), 104)
                tableHead(L("Rental income"), 104)
                tableHead(L("Total cost"), 108)
            }
            .padding(.bottom, 4)
            .overlay(alignment: .bottom) {
                Rectangle().fill(headerRule).frame(height: 0.8)
            }

            VStack(spacing: 0) {
                ForEach(Array(model.agentSummaries.enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            AgentIconView(clientID: row.agentID, size: 15, ringColor: Color.black.opacity(0.14))
                            Text(AgentStyle.displayName(for: row.agentID))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(ink)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        cell("\(row.entryCount)", 52, color: sub, weight: .medium)
                        cell(
                            row.expenseTotal ?? "—",
                            104,
                            color: row.expenseTotal == nil ? sub.opacity(0.6) : expenseRed,
                            weight: .medium
                        )
                        cell(
                            row.rentalTotal ?? "—",
                            104,
                            color: row.rentalTotal == nil ? sub.opacity(0.6) : rentalGreen,
                            weight: .medium
                        )
                        cell(row.netTotal ?? "—", 108, color: row.isNetIncome ? rentalGreen : ink, weight: .semibold)
                    }
                    .padding(.vertical, 5.5)
                    .overlay(alignment: .bottom) {
                        if index < model.agentSummaries.count - 1 {
                            Rectangle().fill(hairline).frame(height: 0.6)
                        }
                    }
                }
            }
        }
        .exportCardSurface()
    }

    private var detailTableCard: some View {
        let allDetailEntries = model.entries + model.undatedEntries
        let visible = Array(allDetailEntries.prefix(40))
        let overflowCount = max(0, allDetailEntries.count - visible.count)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Ledger entries"))
                    .font(.system(size: 10, weight: .bold))
                    .tracking(prefersChinese ? 0 : 0.8)
                    .foregroundStyle(sub)
                Spacer()
                Text(prefersChinese
                    ? "共 \(allDetailEntries.count) 笔"
                    : "\(allDetailEntries.count) \(allDetailEntries.count == 1 ? "entry" : "entries")")
                    .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(sub)
            }

            if !visible.isEmpty {
                HStack(spacing: 8) {
                    tableHead(L("Date"), 78, alignment: .leading)
                    Text(L("Agent"))
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(sub)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    tableHead(L("Type"), 72, alignment: .leading)
                    tableHead(L("Cycle"), 48)
                    tableHead(L("Amount"), 92)
                }
                .padding(.bottom, 4)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(headerRule).frame(height: 0.8)
                }

                VStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, entry in
                        let isIncome = entry.subscription.isIncome
                        HStack(spacing: 8) {
                            Text(entry.dateKey ?? L("Undated"))
                                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(sub)
                                .frame(width: 78, alignment: .leading)

                            HStack(spacing: 5) {
                                AgentIconView(clientID: entry.agentID, size: 13, ringColor: Color.black.opacity(0.14))
                                Text(AgentStyle.displayName(for: entry.agentID))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(ink)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text(isIncome ? L("Rental income") : L("Subscription"))
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(isIncome ? rentalGreen : expenseRed)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    (isIncome ? rentalGreen : expenseRed).opacity(0.11),
                                    in: Capsule()
                                )
                                .frame(width: 72, alignment: .leading)

                            cell(entry.subscription.cycle.label, 48, color: sub, weight: .regular)
                            cell(
                                entry.subscription.formatted,
                                92,
                                color: isIncome ? rentalGreen : expenseRed,
                                weight: .semibold
                            )
                        }
                        .padding(.vertical, 4.5)
                        .overlay(alignment: .bottom) {
                            if index < visible.count - 1 {
                                Rectangle().fill(hairline).frame(height: 0.6)
                            }
                        }
                    }
                }
            }

            if overflowCount > 0 {
                Text(prefersChinese
                    ? "其余 \(overflowCount) 笔记录请导出 CSV 表格查看完整明细。"
                    : "\(overflowCount) more entries — export CSV for the full table.")
                    .font(.system(size: 8.5))
                    .foregroundStyle(sub)
                    .padding(.top, 2)
            }

            if !model.undatedEntries.isEmpty {
                let count = model.undatedEntries.count
                let enNotice = "\(count) undated evergreen \(count == 1 ? "entry is" : "entries are") "
                    + "included in totals and not plotted on the annual heatmap."
                Text(prefersChinese
                    ? "包含 \(count) 笔未设日期常驻订阅，已计入汇总，未在年度热力图中标点。"
                    : enNotice)
                    .font(.system(size: 8.5))
                    .foregroundStyle(sub)
                    .padding(.top, 2)
            }
        }
        .exportCardSurface()
    }

    private func tableHead(_ label: String, _ width: CGFloat, alignment: HorizontalAlignment = .trailing) -> some View {
        Text(label)
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(sub)
            .frame(width: width, alignment: alignment == .leading ? .leading : .trailing)
    }

    private func cell(_ text: String, _ width: CGFloat, color: Color, weight: Font.Weight) -> some View {
        Text(text)
            .font(.system(size: 10, weight: weight, design: .rounded).monospacedDigit())
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: width, alignment: .trailing)
    }

    private var footer: some View {
        Text(prefersChinese
            ? "红色代表订阅支出，绿色代表出租收益，对角双色代表同日既有支出又有收益。"
            :
            "Red indicates subscription expenses, green indicates rental income, and split tiles indicate both on the same day.")
            .font(.system(size: 8.5))
            .foregroundStyle(sub)
    }
}

// MARK: - Exporter (PNG Image & CSV Table)

@MainActor
enum SubscriptionLedgerExporter {
    private static let errorLogPrefix = "[ZMeter] subscription export failed:"

    @discardableResult
    static func saveImage(
        year: Int,
        subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current
    ) async -> URL? {
        await ExportPipeline.saveImage(
            chooseURL: { ExportPipeline.savePanel(name: "ZMeter-subscriptions-\(year).png", type: .png) },
            captureImage: { await captureCGImage(year: year, subscriptions: subscriptions, calendar: calendar) },
            onError: { ExportPipeline.presentError($0, logPrefix: errorLogPrefix) }
        )
    }

    @discardableResult
    static func saveImage(
        year _: Int,
        subscriptions _: [String: [AgentSubscription]],
        calendar _: Calendar = .current,
        chooseURL: () -> URL?,
        renderPNG: () -> Result<Data, ReportExportError>,
        writeData: (Data, URL) throws -> Void = { try $0.write(to: $1) },
        onError: (Error) -> Void
    ) -> URL? {
        ExportPipeline.saveImage(
            chooseURL: chooseURL,
            renderPNG: renderPNG,
            writeData: writeData,
            onError: onError
        )
    }

    @discardableResult
    static func saveCSV(
        year: Int?,
        subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current
    ) -> URL? {
        let suffix = year.map(String.init) ?? "all"
        return ExportPipeline.save(
            name: "ZMeter-subscriptions-\(suffix).csv",
            type: .commaSeparatedText,
            logPrefix: errorLogPrefix
        ) {
            csvData(year: year, subscriptions: subscriptions, calendar: calendar)
        }
    }

    static func renderPNGData(
        year: Int,
        subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current,
        generatedAt: Date = Date()
    ) -> Result<Data, ReportExportError> {
        let model = SubscriptionLedgerBuilder.buildYear(year, from: subscriptions, calendar: calendar)
        let clientIDs = Array(
            Set(model.agentSummaries.map(\.agentID))
                .union(model.entries.map(\.agentID))
                .union(model.undatedEntries.map(\.agentID))
        )
        AgentIcon.prewarmSync(clientIDs: clientIDs)
        return ExportPipeline.renderPNGResult(
            SubscriptionLedgerCardView(model: model, generatedAt: generatedAt)
        )
    }

    static func imageData(
        year: Int,
        subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current,
        generatedAt: Date = Date()
    ) -> Data? {
        try? renderPNGData(
            year: year,
            subscriptions: subscriptions,
            calendar: calendar,
            generatedAt: generatedAt
        ).get()
    }

    static func csvData(
        year: Int?,
        subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current
    ) -> Data {
        let zh = prefersChinese
        var entries: [SubscriptionLedgerEntry] = []

        for (agentID, items) in subscriptions {
            for sub in items where sub.isValid {
                if let year, !matchesExportYear(sub.startDate, year: year, calendar: calendar) {
                    continue
                }
                entries.append(
                    SubscriptionLedgerEntry(
                        id: sub.id,
                        agentID: agentID,
                        subscription: sub,
                        dateKey: sub.startDate
                    )
                )
            }
        }

        entries.sort { lhs, rhs in
            let lKey = lhs.dateKey ?? ""
            let rKey = rhs.dateKey ?? ""
            if lKey != rKey { return lKey > rKey }
            let lName = AgentStyle.displayName(for: lhs.agentID)
            let rName = AgentStyle.displayName(for: rhs.agentID)
            if lName != rName { return lName < rName }
            return lhs.subscription.amount > rhs.subscription.amount
        }

        var lines: [String] = []

        // Section 1: Summary by Year & Currency
        lines.append(zh ? "费用汇总" : "COST SUMMARY")
        lines.append(csvRow(zh
                ? ["年份", "币种", "订阅支出", "出租收益", "费用总计", "订阅笔数", "出租笔数"]
                : [
                    "Year",
                    "Currency",
                    "Subscription expense",
                    "Rental income",
                    "Net total",
                    "Subscription entries",
                    "Rental entries"
                ]))

        struct SummaryKey: Hashable, Comparable {
            let yearLabel: String
            let currency: SubscriptionCurrency

            static func < (lhs: SummaryKey, rhs: SummaryKey) -> Bool {
                if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel > rhs.yearLabel }
                return lhs.currency.rawValue < rhs.currency.rawValue
            }
        }
        struct SummaryAcc {
            var expense = 0.0
            var rental = 0.0
            var net = 0.0
            var expenseCount = 0
            var rentalCount = 0
        }

        var summaryMap: [SummaryKey: SummaryAcc] = [:]
        for entry in entries {
            let yearLabel: String = if let key = entry.dateKey,
                                       let date = SubscriptionFmt.date(from: key, calendar: calendar)
            {
                String(calendar.component(.year, from: date))
            } else {
                zh ? "未设日期" : "Undated"
            }
            let sk = SummaryKey(yearLabel: yearLabel, currency: entry.subscription.currency)
            var acc = summaryMap[sk] ?? SummaryAcc()
            let amt = entry.subscription.amount
            if amt > 0 {
                acc.expense += amt
                acc.expenseCount += 1
            } else {
                acc.rental += abs(amt)
                acc.rentalCount += 1
            }
            acc.net += amt
            summaryMap[sk] = acc
        }

        for key in summaryMap.keys.sorted() {
            guard let acc = summaryMap[key] else { continue }
            lines.append(csvRow([
                .text(key.yearLabel),
                .text(key.currency.rawValue.uppercased()),
                .numeric(SubscriptionFmt.plainNumber(acc.expense)),
                .numeric(SubscriptionFmt.plainNumber(acc.rental)),
                .numeric(SubscriptionFmt.plainNumber(acc.net)),
                .numeric("\(acc.expenseCount)"),
                .numeric("\(acc.rentalCount)")
            ]))
        }

        // Section 2: Per-Agent Summary
        lines.append("")
        lines.append(zh ? "按Agent费用汇总" : "PER-AGENT COST SUMMARY")
        lines.append(csvRow(zh
                ? ["Agent", "币种", "订阅支出", "出租收益", "费用总计", "总笔数"]
                : ["Agent", "Currency", "Subscription expense", "Rental income", "Net total", "Entries"]))

        struct AgentCurrencyKey: Hashable {
            let agentID: String
            let currency: SubscriptionCurrency
        }
        var agentMap: [AgentCurrencyKey: SummaryAcc] = [:]
        for entry in entries {
            let ak = AgentCurrencyKey(agentID: entry.agentID, currency: entry.subscription.currency)
            var acc = agentMap[ak] ?? SummaryAcc()
            let amt = entry.subscription.amount
            if amt > 0 {
                acc.expense += amt
                acc.expenseCount += 1
            } else {
                acc.rental += abs(amt)
                acc.rentalCount += 1
            }
            acc.net += amt
            agentMap[ak] = acc
        }

        let sortedAgentKeys = agentMap.keys.sorted { lhs, rhs in
            let lName = AgentStyle.displayName(for: lhs.agentID)
            let rName = AgentStyle.displayName(for: rhs.agentID)
            if lName != rName { return lName < rName }
            return lhs.currency.rawValue < rhs.currency.rawValue
        }
        for key in sortedAgentKeys {
            guard let acc = agentMap[key] else { continue }
            lines.append(csvRow([
                .text(AgentStyle.displayName(for: key.agentID)),
                .text(key.currency.rawValue.uppercased()),
                .numeric(SubscriptionFmt.plainNumber(acc.expense)),
                .numeric(SubscriptionFmt.plainNumber(acc.rental)),
                .numeric(SubscriptionFmt.plainNumber(acc.net)),
                .numeric("\(acc.expenseCount + acc.rentalCount)")
            ]))
        }

        // Section 3: Entry Detail
        lines.append("")
        lines.append(zh ? "费用明细" : "COST ENTRIES")
        lines.append(csvRow(zh
                ? ["日期", "Agent", "类型", "金额", "币种", "周期", "原始显示"]
                : ["Date", "Agent", "Type", "Amount", "Currency", "Cycle", "Formatted"]))

        for entry in entries {
            let sub = entry.subscription
            let typeLabel = sub.isIncome ? (zh ? "出租收益" : "Rental income") : (zh ? "订阅" : "Subscription")
            lines.append(csvRow([
                .text(entry.dateKey ?? (zh ? "未设日期" : "Undated")),
                .text(AgentStyle.displayName(for: entry.agentID)),
                .text(typeLabel),
                .numeric(SubscriptionFmt.plainNumber(sub.amount)),
                .text(sub.currency.rawValue.uppercased()),
                .text(sub.cycle.label),
                .text(sub.formatted)
            ]))
        }

        return CSVEncoding.encode(lines: lines)
    }

    private static func matchesExportYear(_ startDate: String?, year: Int, calendar: Calendar) -> Bool {
        guard let key = startDate, let date = SubscriptionFmt.date(from: key, calendar: calendar) else {
            return true
        }
        return calendar.component(.year, from: date) == year
    }

    nonisolated static func csvRow(_ fields: [String]) -> String {
        CSVEncoding.row(fields)
    }

    nonisolated static func csvRow(_ cells: [CSVCell]) -> String {
        CSVEncoding.row(cells)
    }
}

extension SubscriptionLedgerExporter {
    static func captureCGImage(
        year: Int,
        subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current,
        generatedAt: Date = Date()
    ) async -> Result<CGImage, ReportExportError> {
        let model = SubscriptionLedgerBuilder.buildYear(year, from: subscriptions, calendar: calendar)
        let clientIDs = Array(
            Set(model.agentSummaries.map(\.agentID))
                .union(model.entries.map(\.agentID))
                .union(model.undatedEntries.map(\.agentID))
        )
        await AgentIcon.prewarmAsync(clientIDs: clientIDs)
        return ExportPipeline.renderCGImage(
            SubscriptionLedgerCardView(model: model, generatedAt: generatedAt)
        )
    }
}
