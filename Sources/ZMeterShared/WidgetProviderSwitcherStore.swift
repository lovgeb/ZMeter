import Foundation

/// Independent configuration slot for the interactive Provider Switcher widget.
public enum WidgetProviderSwitcherSlot: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case slot1 = "slot-1"
    case slot2 = "slot-2"
    case slot3 = "slot-3"
    case slot4 = "slot-4"

    public static let defaultSlot: WidgetProviderSwitcherSlot = .slot1

    public var displayName: String {
        switch self {
        case .slot1: "Slot 1"
        case .slot2: "Slot 2"
        case .slot3: "Slot 3"
        case .slot4: "Slot 4"
        }
    }

    public static func from(rawID: String?) -> WidgetProviderSwitcherSlot {
        guard let rawID else { return .defaultSlot }
        let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return WidgetProviderSwitcherSlot(rawValue: trimmed) ?? .defaultSlot
    }
}

/// Persisted selection state for the interactive Provider Switcher widget.
public struct WidgetProviderSwitcherState: Codable, Equatable, Sendable {
    public let selectedIndex: Int
    public let selectedAccountKeysBySlot: [String: String]
    public let updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case selectedIndex
        case selectedAccountKeysBySlot
        case updatedAt
    }

    public init(
        selectedIndex: Int = 0,
        selectedAccountKeysBySlot: [String: String] = [:],
        updatedAt: Date = Date()
    ) {
        self.selectedIndex = max(0, selectedIndex)
        self.selectedAccountKeysBySlot = Self.sanitizedSlotMap(selectedAccountKeysBySlot)
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedIndex = try container.decodeIfPresent(Int.self, forKey: .selectedIndex) ?? 0
        let decodedSlots = try container.decodeIfPresent([String: String].self, forKey: .selectedAccountKeysBySlot)
            ?? [:]
        let decodedUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.init(
            selectedIndex: decodedIndex,
            selectedAccountKeysBySlot: decodedSlots,
            updatedAt: decodedUpdatedAt
        )
    }

    private static func sanitizedSlotMap(_ raw: [String: String]) -> [String: String] {
        var cleaned: [String: String] = [:]
        for (rawSlot, rawKey) in raw {
            let trimmedSlot = rawSlot.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let slot = WidgetProviderSwitcherSlot(rawValue: trimmedSlot) else { continue }
            let accountKey = QuotaParser.accountKey(for: rawKey)
            guard !accountKey.isEmpty else { continue }
            cleaned[slot.rawValue] = accountKey
        }
        return cleaned
    }
}

/// Resolved provider selection for rendering the Provider Switcher widget.
public struct WidgetProviderSwitcherSelection: Equatable, Sendable {
    public let item: StatusBarQuotaItem
    public let index: Int
    public let total: Int

    public init(item: StatusBarQuotaItem, index: Int, total: Int) {
        self.item = item
        self.index = index
        self.total = total
    }
}

/// Atomic JSON store in the shared App Group container persisting the active provider
/// index selected via `SwitchWidgetProviderIntent`.
public final class WidgetProviderSwitcherStore: @unchecked Sendable {
    public static let defaultFileName = "widget-switcher-state.json"
    public static let maxStateBytes = 4096
    public static let shared = WidgetProviderSwitcherStore(
        appGroupIdentifier: WidgetSnapshotStore.resolveAppGroupIdentifier()
    )

    private let appGroupIdentifier: String?
    private let fileName: String
    private let explicitFileURL: URL?
    private let containerURLProvider: @Sendable (String) -> URL?
    private let lock = NSLock()

    public init(
        appGroupIdentifier: String = WidgetSnapshotStore.appGroupIdentifier,
        fileName: String = WidgetProviderSwitcherStore.defaultFileName,
        containerURLProvider: (@Sendable (String) -> URL?)? = nil
    ) {
        self.appGroupIdentifier = appGroupIdentifier
        self.fileName = fileName
        explicitFileURL = nil
        self.containerURLProvider = containerURLProvider ?? WidgetProviderSwitcherStore.defaultContainerURL(for:)
    }

    public init(fileURL: URL) {
        appGroupIdentifier = nil
        fileName = fileURL.lastPathComponent
        explicitFileURL = fileURL
        containerURLProvider = { _ in nil }
    }

    private static func defaultContainerURL(for appGroupIdentifier: String) -> URL? {
        #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS)
            FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: appGroupIdentifier
            )
        #else
            nil
        #endif
    }

    public var stateFileURL: URL? {
        if let explicitFileURL {
            return explicitFileURL
        }
        guard let appGroupIdentifier, let container = containerURLProvider(appGroupIdentifier) else {
            return nil
        }
        return container.appending(component: fileName, directoryHint: .notDirectory)
    }

    public func loadState() -> WidgetProviderSwitcherState? {
        lock.withLock {
            loadStateUnlocked()
        }
    }

    public func loadSelectedIndex() -> Int {
        loadState()?.selectedIndex ?? 0
    }

    public func selectedAccountKey(
        forSlot slot: WidgetProviderSwitcherSlot = .defaultSlot
    ) -> String? {
        loadState()?.selectedAccountKeysBySlot[slot.rawValue]
    }

    @discardableResult
    public func saveSelectedIndex(_ index: Int, now: Date = Date()) -> Bool {
        lock.withLock {
            let existing = loadStateUnlocked()
            var slotMap = existing?.selectedAccountKeysBySlot ?? [:]
            slotMap.removeValue(forKey: WidgetProviderSwitcherSlot.defaultSlot.rawValue)
            return saveStateUnlocked(
                WidgetProviderSwitcherState(
                    selectedIndex: max(0, index),
                    selectedAccountKeysBySlot: slotMap,
                    updatedAt: now
                )
            )
        }
    }

    @discardableResult
    public func saveSelectedAccountKey(
        _ accountKey: String?,
        forSlot slot: WidgetProviderSwitcherSlot = .defaultSlot,
        now: Date = Date()
    ) -> Bool {
        lock.withLock {
            let existing = loadStateUnlocked()
            var slotMap = existing?.selectedAccountKeysBySlot ?? [:]
            if let accountKey {
                let normalized = QuotaParser.accountKey(for: accountKey)
                if normalized.isEmpty {
                    slotMap.removeValue(forKey: slot.rawValue)
                } else {
                    slotMap[slot.rawValue] = normalized
                }
            } else {
                slotMap.removeValue(forKey: slot.rawValue)
            }
            return saveStateUnlocked(
                WidgetProviderSwitcherState(
                    selectedIndex: existing?.selectedIndex ?? 0,
                    selectedAccountKeysBySlot: slotMap,
                    updatedAt: now
                )
            )
        }
    }

    /// Advances the persisted provider index by `delta` (positive or negative),
    /// wrapping cleanly modulo `providerCount`.
    @discardableResult
    public func step(delta: Int, providerCount: Int, now: Date = Date()) -> Int {
        lock.withLock {
            let existing = loadStateUnlocked()
            var slotMap = existing?.selectedAccountKeysBySlot ?? [:]
            slotMap.removeValue(forKey: WidgetProviderSwitcherSlot.defaultSlot.rawValue)
            guard providerCount > 0 else {
                _ = saveStateUnlocked(
                    WidgetProviderSwitcherState(
                        selectedIndex: 0,
                        selectedAccountKeysBySlot: slotMap,
                        updatedAt: now
                    )
                )
                return 0
            }
            let current = existing?.selectedIndex ?? 0
            let normalizedCurrent = Self.normalizedIndex(current, count: providerCount)
            let nextIndex = Self.normalizedIndex(normalizedCurrent + delta, count: providerCount)
            _ = saveStateUnlocked(
                WidgetProviderSwitcherState(
                    selectedIndex: nextIndex,
                    selectedAccountKeysBySlot: slotMap,
                    updatedAt: now
                )
            )
            return nextIndex
        }
    }

    /// Advances the persisted account selection for `slot` by `delta`, keeping other slots intact
    /// and persisting the newly selected account key.
    @discardableResult
    public func step(
        delta: Int,
        snapshot: WidgetSnapshot?,
        slot: WidgetProviderSwitcherSlot = .defaultSlot,
        now: Date = Date()
    ) -> WidgetProviderSwitcherSelection? {
        let items = snapshot?.allQuotaItems ?? []
        return lock.withLock {
            let existing = loadStateUnlocked()
            var slotMap = existing?.selectedAccountKeysBySlot ?? [:]
            guard !items.isEmpty else {
                slotMap.removeValue(forKey: slot.rawValue)
                let nextLegacyIndex = slot == .defaultSlot ? 0 : (existing?.selectedIndex ?? 0)
                _ = saveStateUnlocked(
                    WidgetProviderSwitcherState(
                        selectedIndex: nextLegacyIndex,
                        selectedAccountKeysBySlot: slotMap,
                        updatedAt: now
                    )
                )
                return nil
            }
            let currentIndex = Self.resolveIndex(in: items, state: existing, slot: slot)
            let nextIndex = Self.normalizedIndex(currentIndex + delta, count: items.count)
            let nextItem = items[nextIndex]
            slotMap[slot.rawValue] = nextItem.quota.accountKey
            let nextLegacyIndex = slot == .defaultSlot ? nextIndex : (existing?.selectedIndex ?? 0)
            _ = saveStateUnlocked(
                WidgetProviderSwitcherState(
                    selectedIndex: nextLegacyIndex,
                    selectedAccountKeysBySlot: slotMap,
                    updatedAt: now
                )
            )
            return WidgetProviderSwitcherSelection(item: nextItem, index: nextIndex, total: items.count)
        }
    }

    public func resolveSelection(
        from snapshot: WidgetSnapshot,
        slot: WidgetProviderSwitcherSlot = .defaultSlot
    ) -> WidgetProviderSwitcherSelection? {
        let items = snapshot.allQuotaItems
        guard !items.isEmpty else { return nil }
        let state = loadState()
        let index = Self.resolveIndex(in: items, state: state, slot: slot)
        return WidgetProviderSwitcherSelection(item: items[index], index: index, total: items.count)
    }

    private static func resolveIndex(
        in items: [StatusBarQuotaItem],
        state: WidgetProviderSwitcherState?,
        slot: WidgetProviderSwitcherSlot
    ) -> Int {
        guard !items.isEmpty else { return 0 }
        if let savedKey = state?.selectedAccountKeysBySlot[slot.rawValue] {
            if let exactIndex = items.firstIndex(where: { $0.quota.accountKey == savedKey }) {
                return exactIndex
            }
            if let canonicalIndex = items.firstIndex(where: { $0.quota.canonicalKey == savedKey }) {
                return canonicalIndex
            }
            return 0
        }
        if slot == .defaultSlot, let legacyIndex = state?.selectedIndex {
            return normalizedIndex(legacyIndex, count: items.count)
        }
        return 0
    }

    public static func normalizedIndex(_ rawIndex: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let remainder = rawIndex % count
        return remainder >= 0 ? remainder : remainder + count
    }

    public func clear() {
        lock.withLock {
            guard let targetURL = stateFileURL else { return }
            try? FileManager.default.removeItem(at: targetURL)
        }
    }

    private func loadStateUnlocked() -> WidgetProviderSwitcherState? {
        guard let targetURL = stateFileURL,
              let data = BoundedFileReader.readData(at: targetURL, maxBytes: Self.maxStateBytes),
              !data.isEmpty,
              let decoded = try? WidgetSnapshotStore.makeDecoder().decode(
                  WidgetProviderSwitcherState.self,
                  from: data
              ) else { return nil }
        return decoded
    }

    private func saveStateUnlocked(_ state: WidgetProviderSwitcherState) -> Bool {
        guard let targetURL = stateFileURL,
              let data = try? WidgetSnapshotStore.makeEncoder().encode(state) else { return false }
        let fileManager = FileManager.default
        let directory = targetURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let tempURL = directory.appending(
                component: ".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp",
                directoryHint: .notDirectory
            )
            var shouldCleanup = true
            defer {
                if shouldCleanup {
                    try? fileManager.removeItem(at: tempURL)
                }
            }
            try data.write(to: tempURL, options: [])
            let result = tempURL.path(percentEncoded: false).withCString { src in
                targetURL.path(percentEncoded: false).withCString { dst in
                    rename(src, dst)
                }
            }
            guard result == 0 else { return false }
            shouldCleanup = false
            return true
        } catch {
            return false
        }
    }
}
