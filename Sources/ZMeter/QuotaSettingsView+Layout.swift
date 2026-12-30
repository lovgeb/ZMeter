import SwiftUI
import ZMeterCore

extension QuotaSettingsView {
    func menuBarLayoutSection(settings: QuotaDisplaySettings, shownCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Layout"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            CapsuleSegmentedPicker(
                options: StatusBarLayoutMode.allCases,
                title: { $0.shortTitle },
                selection: Binding(
                    get: { store.quotaSettings.statusBarLayoutMode },
                    set: { store.setStatusBarLayoutMode($0) }
                ),
                expandEqually: true
            )
            if let hint = layoutHint(for: settings, shownCount: shownCount) {
                Text(hint)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func layoutHint(for settings: QuotaDisplaySettings, shownCount _: Int) -> String? {
        switch settings.statusBarLayoutMode {
        case .mergedHorizontal:
            nil
        case .mergedStacked:
            L("Stacks two providers into two compact rows")
        case .separateItems:
            L("Creates one menu bar item per provider")
        }
    }
}
