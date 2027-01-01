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

        @Parameter(title: "Show Extended Quota Details", default: false)
        var showExtendedQuotaDetails: Bool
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
    enum WidgetProviderSwitcherSlotOption: String, AppEnum {
        case slot1 = "slot-1"
        case slot2 = "slot-2"
        case slot3 = "slot-3"
        case slot4 = "slot-4"

        static var typeDisplayRepresentation: TypeDisplayRepresentation {
            TypeDisplayRepresentation(name: "Slot")
        }

        static var caseDisplayRepresentations: [WidgetProviderSwitcherSlotOption: DisplayRepresentation] {
            [
                .slot1: DisplayRepresentation(title: "Slot 1"),
                .slot2: DisplayRepresentation(title: "Slot 2"),
                .slot3: DisplayRepresentation(title: "Slot 3"),
                .slot4: DisplayRepresentation(title: "Slot 4")
            ]
        }

        var slot: WidgetProviderSwitcherSlot {
            WidgetProviderSwitcherSlot.from(rawID: rawValue)
        }
    }

    @available(macOS 14.0, *)
    struct ProviderSwitcherConfigurationIntent: WidgetConfigurationIntent {
        static let title: LocalizedStringResource = "Configure Provider Switcher"
        static let description = IntentDescription(
            "Choose an independent switcher slot so multiple widgets keep separate provider selections."
        )

        @Parameter(title: "Slot", default: .slot1)
        var slot: WidgetProviderSwitcherSlotOption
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

        @Parameter(title: "Slot")
        var slotID: String

        init() {
            step = 1
            slotID = WidgetProviderSwitcherSlot.defaultSlot.rawValue
        }

        init(step: Int, slot: WidgetProviderSwitcherSlot = .defaultSlot) {
            self.step = step
            slotID = slot.rawValue
        }

        func perform() async throws -> some IntentResult {
            let snapshot = WidgetSnapshotStore.shared.load()
            let slot = WidgetProviderSwitcherSlot.from(rawID: slotID)
            WidgetProviderSwitcherStore.shared.step(delta: step, snapshot: snapshot, slot: slot)
            WidgetCenter.shared.reloadTimelines(ofKind: ZMeterWidgetKind.providerSwitcher)
            return .result()
        }
    }
#endif
