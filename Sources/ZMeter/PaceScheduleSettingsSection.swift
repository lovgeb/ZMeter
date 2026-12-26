import SwiftUI
import ZMeterCore
import ZMeterShared

/// General tab section for configuring opt-in weekly working days and working hours
/// used in DST-safe quota pace calculations across the app and widgets.
struct PaceScheduleSettingsSection: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme

    private static let startTimeOptions: [Int] = Array(
        stride(
            from: 0,
            through: QuotaPaceSchedule.minutesPerDay - QuotaPaceSchedule.minWindowMinutes,
            by: 30
        )
    )

    var body: some View {
        let schedule = store.quotaSettings.paceSchedule
        VStack(alignment: .leading, spacing: 8) {
            headerRow(schedule: schedule)
            enableToggleRow(schedule: schedule)
            if schedule.isEnabled {
                presetsRow(schedule: schedule)
                workDaysRow(schedule: schedule)
                workHoursRow(schedule: schedule)
                scopeRow(schedule: schedule)
                previewStrip(schedule: schedule)
            } else {
                Text(L("Align quota pace and forecasts with your working days and hours."))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func headerRow(schedule: QuotaPaceSchedule) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("PACE SCHEDULE"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
            Spacer()
            Text(schedule.formattedWeeklyHours())
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(height: 18)
    }

    private func enableToggleRow(schedule: QuotaPaceSchedule) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("Work schedule pacing"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { schedule.isEnabled },
                set: { enabled in
                    var next = store.quotaSettings.paceSchedule
                    next.isEnabled = enabled
                    store.setPaceSchedule(next)
                }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    private func presetsRow(schedule: QuotaPaceSchedule) -> some View {
        HStack(alignment: .center, spacing: 6) {
            presetPill(
                title: "Mon–Fri 09:00–17:00",
                preset: .nineToFive,
                isActive: schedule.matchesPreset(.nineToFive)
            )
            presetPill(
                title: "Mon–Fri 08:00–16:30",
                preset: .eightToFourThirty,
                isActive: schedule.matchesPreset(.eightToFourThirty)
            )
            Spacer(minLength: 0)
        }
    }

    private func presetPill(
        title: String,
        preset: QuotaPaceSchedule,
        isActive: Bool
    ) -> some View {
        let fill = if isActive {
            Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14)
        } else {
            Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035)
        }
        let stroke = if isActive {
            Color.accentColor.opacity(colorScheme == .dark ? 0.55 : 0.42)
        } else {
            Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12)
        }
        return Button {
            var next = store.quotaSettings.paceSchedule
            next.isEnabled = true
            next.activeWeekdays = preset.activeWeekdays
            next.startMinutes = preset.startMinutes
            next.endMinutes = preset.endMinutes
            store.setPaceSchedule(next)
        } label: {
            Text(title)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(fill, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(stroke, lineWidth: 0.75)
                }
        }
        .buttonStyle(.plain)
    }

    private func workDaysRow(schedule: QuotaPaceSchedule) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("Work days"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            HStack(alignment: .center, spacing: 5) {
                ForEach(QuotaPaceSchedule.orderedWeekdays, id: \.self) { weekday in
                    weekdayPill(weekday: weekday, schedule: schedule)
                }
            }
        }
        .hoverRowHighlight()
    }

    private func weekdayPill(weekday: Int, schedule: QuotaPaceSchedule) -> some View {
        let isSelected = schedule.activeWeekdays.contains(weekday)
        let isLastActive = isSelected && schedule.activeWeekdays.count <= 1
        let symbol = QuotaPaceSchedule.shortWeekdaySymbol(for: weekday)
        let fill: Color = isSelected
            ? Color.accentColor
            : Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.065)

        return Button {
            guard !isLastActive else { return }
            var next = store.quotaSettings.paceSchedule
            if isSelected {
                next.activeWeekdays.remove(weekday)
            } else {
                next.activeWeekdays.insert(weekday)
            }
            store.setPaceSchedule(next)
        } label: {
            Text(symbol)
                .font(ZType.microSemibold)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .frame(width: 24, height: 24)
                .background(fill, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(isLastActive)
        .accessibilityLabel(QuotaPaceSchedule.weekdayName(for: weekday))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func workHoursRow(schedule: QuotaPaceSchedule) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("Work hours"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            startTimePicker(schedule: schedule)
            Text(L("to"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
            endTimePicker(schedule: schedule)
            Text(L("Local time"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .hoverRowHighlight()
    }

    private func startTimePicker(schedule: QuotaPaceSchedule) -> some View {
        Picker(
            L("Start time"),
            selection: Binding(
                get: { schedule.startMinutes },
                set: { newStart in
                    var next = store.quotaSettings.paceSchedule
                    next.startMinutes = newStart
                    if next.endMinutes < newStart + QuotaPaceSchedule.minWindowMinutes {
                        next.endMinutes = min(
                            QuotaPaceSchedule.minutesPerDay,
                            newStart + QuotaPaceSchedule.minWindowMinutes
                        )
                    }
                    store.setPaceSchedule(next)
                }
            )
        ) {
            ForEach(Self.startTimeOptions, id: \.self) { minutes in
                Text(QuotaPaceSchedule.formatMinutes(minutes))
                    .font(ZType.microMedium.monospacedDigit())
                    .tag(minutes)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }

    private func endTimePicker(schedule: QuotaPaceSchedule) -> some View {
        let endOptions = Array(
            stride(
                from: schedule.startMinutes + QuotaPaceSchedule.minWindowMinutes,
                through: QuotaPaceSchedule.minutesPerDay,
                by: 30
            )
        )
        return Picker(
            L("End time"),
            selection: Binding(
                get: { schedule.endMinutes },
                set: { newEnd in
                    var next = store.quotaSettings.paceSchedule
                    next.endMinutes = newEnd
                    store.setPaceSchedule(next)
                }
            )
        ) {
            ForEach(endOptions, id: \.self) { minutes in
                Text(QuotaPaceSchedule.formatMinutes(minutes))
                    .font(ZType.microMedium.monospacedDigit())
                    .tag(minutes)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }
}

extension PaceScheduleSettingsSection {
    private func scopeRow(schedule: QuotaPaceSchedule) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("Apply to"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            CapsuleSegmentedPicker(
                options: QuotaPaceScheduleScope.allCases,
                title: { $0.displayTitle() },
                selection: Binding(
                    get: { schedule.scope },
                    set: { newScope in
                        var next = store.quotaSettings.paceSchedule
                        next.scope = newScope
                        store.setPaceSchedule(next)
                    }
                ),
                expandEqually: false
            )
        }
        .hoverRowHighlight()
    }

    private func previewStrip(schedule: QuotaPaceSchedule) -> some View {
        let preview = Self.makePreview(schedule: schedule)
        let badgeTone = previewBadgeColor(for: preview.tier)
        let fill = Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035)
        let stroke = Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09)

        return HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(prefersChinese ? "Claude · 周配额" : "Claude · Weekly")
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let tier = preview.tier {
                    HStack(alignment: .center, spacing: 4) {
                        Circle()
                            .fill(badgeTone)
                            .frame(width: 5, height: 5)
                        Text(tier.label())
                            .font(ZType.microSemibold)
                            .foregroundStyle(badgeTone)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(badgeTone.opacity(colorScheme == .dark ? 0.18 : 0.12), in: Capsule())
                }
            }
            .fixedSize()

            Spacer(minLength: 4)

            Text(preview.detailText)
                .font(ZType.micro.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(stroke, lineWidth: 0.75)
        }
    }

    private func previewBadgeColor(for tier: QuotaPaceTier?) -> Color {
        switch tier {
        case .runningHot:
            SharedQuotaColors.critical(for: colorScheme)
        case .onTrack:
            SharedQuotaColors.positive(for: colorScheme)
        case .roomToSpare:
            SharedQuotaColors.maintenance(for: colorScheme)
        case nil:
            Color.secondary
        }
    }

    struct SchedulePreview: Equatable {
        let tier: QuotaPaceTier?
        let detailText: String
    }

    static func makePreview(
        schedule: QuotaPaceSchedule,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> SchedulePreview {
        // Deterministic Monday 00:00 -> next Monday 00:00 weekly window, evaluated at Monday 17:00 with 20% used.
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 6
        comps.day = 1 // Monday, June 1, 2026 (no DST transition)
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        let windowStart = calendar.date(from: comps) ?? Date()
        let resetsAt = calendar.date(byAdding: .day, value: 7, to: windowStart)
            ?? windowStart.addingTimeInterval(QuotaWindowDuration.weekly)
        let evalDate = calendar.date(byAdding: .hour, value: 17, to: windowStart)
            ?? windowStart.addingTimeInterval(17 * 3600)

        let assessment = QuotaPaceCalculator.evaluate(
            window: QuotaPaceWindow(
                remainingPercent: 80,
                resetsAt: resetsAt,
                windowDuration: resetsAt.timeIntervalSince(windowStart)
            ),
            now: evalDate,
            schedule: schedule,
            calendar: calendar
        )
        let elapsedPct = Int(((assessment?.elapsedFraction ?? 0) * 100.0).rounded())
        let detail = chinese
            ? "周一 17:00 · 已用 20% · 工作时间已过 \(elapsedPct)%"
            : "Mon 17:00 · 20% used · \(elapsedPct)% work time elapsed"
        return SchedulePreview(tier: assessment?.tier, detailText: detail)
    }
}
