import Foundation
import WidgetKit
import ZMeterShared

#if canImport(AppIntents)
    import AppIntents

    @available(macOS 14.0, *)
    struct WidgetProviderEntity: AppEntity, Hashable {
        static let followMenuBarID = ""
        static var followMenuBar: WidgetProviderEntity {
            WidgetProviderEntity(
                id: followMenuBarID,
                displayName: L("Follow Menu Bar")
            )
        }

        static var typeDisplayRepresentation: TypeDisplayRepresentation {
            TypeDisplayRepresentation(name: "Provider")
        }

        static let defaultQuery = WidgetProviderEntityQuery()

        let id: String
        let displayName: String

        var displayRepresentation: DisplayRepresentation {
            DisplayRepresentation(title: "\(displayName)")
        }

        var canonicalProviderKey: String? {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    @available(macOS 14.0, *)
    struct WidgetProviderEntityQuery: EntityQuery {
        func entities(for identifiers: [WidgetProviderEntity.ID]) async throws -> [WidgetProviderEntity] {
            WidgetProviderPickerResolver
                .resolveOptions(for: identifiers, snapshot: WidgetSnapshotStore.shared.load())
                .map { WidgetProviderEntity(id: $0.id, displayName: $0.displayName) }
        }

        func suggestedEntities() async throws -> [WidgetProviderEntity] {
            WidgetProviderPickerResolver
                .suggestedOptions(from: WidgetSnapshotStore.shared.load())
                .map { WidgetProviderEntity(id: $0.id, displayName: $0.displayName) }
        }

        func defaultResult() async -> WidgetProviderEntity? {
            WidgetProviderEntity.followMenuBar
        }
    }

    @available(macOS 14.0, *)
    struct ZMeterWidgetConfigurationIntent: WidgetConfigurationIntent {
        static let title: LocalizedStringResource = "Configure ZMeter Widget"
        static let description = IntentDescription(
            "Pin a specific AI provider to this widget, or follow your menu bar selection."
        )

        @Parameter(title: "Provider")
        var provider: WidgetProviderEntity?
    }

    @available(macOS 14.0, *)
    struct RefreshQuotaIntent: AppIntent {
        static let title: LocalizedStringResource = "Refresh ZMeter Quotas"
        static let description = IntentDescription(
            "Signals the running ZMeter app to refresh quota data silently in the background."
        )
        static let openAppWhenRun: Bool = false

        func perform() async throws -> some IntentResult {
            WidgetRefreshSignal.post()
            return .result()
        }
    }

    @available(macOS 14.0, *)
    struct SwitchWidgetProviderIntent: AppIntent {
        static let title: LocalizedStringResource = "Switch ZMeter Provider"
        static let description = IntentDescription(
            "Cycles to the next or previous active AI provider in the Provider Switcher widget."
        )
        static let openAppWhenRun: Bool = false

        @Parameter(title: "Step")
        var step: Int

        init() {
            step = 1
        }

        init(step: Int) {
            self.step = step
        }

        func perform() async throws -> some IntentResult {
            let snapshot = WidgetSnapshotStore.shared.load()
            let count = snapshot?.allQuotaItems.count ?? 0
            WidgetProviderSwitcherStore.shared.step(delta: step, providerCount: count)
            WidgetCenter.shared.reloadTimelines(ofKind: ZMeterWidgetKind.providerSwitcher)
            return .result()
        }
    }
#endif
