import SwiftUI
import ZMeterCore

extension BottomDockBarView {
    @ViewBuilder
    func exportHTMLMenuSection(
        _ snapshot: UsageSnapshot,
        availability: ExportMenuAvailability
    ) -> some View {
        if availability.showHTMLReport {
            Section(L("HTML report")) {
                if availability.showWeeklyHTML {
                    Menu(L("Weekly HTML report")) {
                        ForEach(Array(snapshot.weeks.prefix(12))) { week in
                            Button(week.title) {
                                exportWeeklyHTML(week, snapshot: snapshot)
                            }
                        }
                    }
                }
                if availability.showMonthlyHTML {
                    Menu(L("Monthly HTML report")) {
                        ForEach(Array(snapshot.months.prefix(12))) { month in
                            Button(month.title) {
                                exportMonthlyHTML(month, snapshot: snapshot)
                            }
                        }
                    }
                }
            }
        }
    }

    private func exportWeeklyHTML(_ week: WeekReport, snapshot: UsageSnapshot) {
        guard !store.isExporting else { return }
        let prevKey = ReportPeriodScope.previousPeriodKey(for: week.key, calendar: snapshot.calendar)
        let prev = prevKey.flatMap { key in snapshot.weeks.first { $0.key == key } }
        let comparison = ReportPeriodScope.compareToPreviousPeriod(
            current: week,
            previous: prev,
            at: snapshot.generatedAt,
            calendar: snapshot.calendar
        )
        let hourlyPoints = ReportHTMLHourlyPoint.fromHourlyEntries(Array(store.currentHourByClient.values))
        let options = ReportHTMLOptions(
            previousReportKey: comparison?.previousKey,
            comparison: comparison,
            dailyContributions: snapshot.dailyContributions,
            hourlyPoints: hourlyPoints,
            generatedAt: snapshot.generatedAt,
            calendar: snapshot.calendar,
            chinese: prefersChinese
        )
        Task {
            if let url = await ReportExporter.saveHTML(
                week,
                options: options,
                onExportStateChange: { store.setExporting($0) }
            ) {
                store.notifyExported(url: url)
            }
        }
    }

    private func exportMonthlyHTML(_ month: MonthReport, snapshot: UsageSnapshot) {
        guard !store.isExporting else { return }
        let prevKey = ReportPeriodScope.previousPeriodKey(for: month.key, calendar: snapshot.calendar)
        let prev = prevKey.flatMap { key in snapshot.months.first { $0.key == key } }
        let comparison = ReportPeriodScope.compareToPreviousPeriod(
            current: month,
            previous: prev,
            at: snapshot.generatedAt,
            calendar: snapshot.calendar
        )
        let hourlyPoints = ReportHTMLHourlyPoint.fromHourlyEntries(Array(store.currentHourByClient.values))
        let options = ReportHTMLOptions(
            previousReportKey: comparison?.previousKey,
            comparison: comparison,
            dailyContributions: snapshot.dailyContributions,
            hourlyPoints: hourlyPoints,
            generatedAt: snapshot.generatedAt,
            calendar: snapshot.calendar,
            chinese: prefersChinese
        )
        Task {
            if let url = await ReportExporter.saveHTML(
                month,
                options: options,
                onExportStateChange: { store.setExporting($0) }
            ) {
                store.notifyExported(url: url)
            }
        }
    }
}
