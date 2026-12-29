import Foundation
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
#endif
