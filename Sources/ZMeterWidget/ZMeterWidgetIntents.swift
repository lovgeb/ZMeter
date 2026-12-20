import Foundation
import ZMeterShared

#if canImport(AppIntents)
    import AppIntents

    @available(macOS 14.0, *)
    struct WidgetProviderEntity: AppEntity, Hashable {
        static let followMenuBarID = ""
        static let followMenuBar = WidgetProviderEntity(
            id: followMenuBarID,
            displayName: "Follow Menu Bar"
        )

        static var typeDisplayRepresentation: TypeDisplayRepresentation {
            TypeDisplayRepresentation(name: "Provider")
        }

        static var defaultQuery = WidgetProviderEntityQuery()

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
            let available = allEntities()
            let byID = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0) })
            return identifiers.compactMap { identifier in
                if let match = byID[identifier] {
                    return match
                }
                if identifier == WidgetProviderEntity.followMenuBarID {
                    return WidgetProviderEntity.followMenuBar
                }
                return nil
            }
        }

        func suggestedEntities() async throws -> [WidgetProviderEntity] {
            allEntities()
        }

        func defaultResult() async -> WidgetProviderEntity? {
            WidgetProviderEntity.followMenuBar
        }

        private func allEntities() -> [WidgetProviderEntity] {
            var entities: [WidgetProviderEntity] = [.followMenuBar]
            guard let snapshot = WidgetSnapshotStore.shared.load() else {
                return entities
            }
            var seen: Set<String> = [WidgetProviderEntity.followMenuBarID]
            for item in snapshot.allQuotaItems {
                let key = item.quota.canonicalKey
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                entities.append(WidgetProviderEntity(id: key, displayName: item.quota.provider))
            }
            return entities
        }
    }

    @available(macOS 14.0, *)
    struct ZMeterWidgetConfigurationIntent: WidgetConfigurationIntent {
        static var title: LocalizedStringResource = "Configure ZMeter Widget"
        static var description = IntentDescription(
            "Pin a specific AI provider to this widget, or follow your menu bar selection."
        )

        @Parameter(title: "Provider")
        var provider: WidgetProviderEntity?
    }

    @available(macOS 14.0, *)
    struct RefreshQuotaIntent: AppIntent {
        static var title: LocalizedStringResource = "Refresh ZMeter Quotas"
        static var description = IntentDescription(
            "Signals the running ZMeter app to refresh quota data silently in the background."
        )
        static var openAppWhenRun: Bool = false

        func perform() async throws -> some IntentResult {
            WidgetRefreshSignal.post()
            return .result()
        }
    }
#endif
