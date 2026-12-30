import Foundation

/// Persisted selection state for the interactive Provider Switcher widget.
public struct WidgetProviderSwitcherState: Codable, Equatable, Sendable {
    public let selectedIndex: Int
    public let updatedAt: Date

    public init(selectedIndex: Int, updatedAt: Date = Date()) {
        self.selectedIndex = max(0, selectedIndex)
        self.updatedAt = updatedAt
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

    @discardableResult
    public func saveSelectedIndex(_ index: Int, now: Date = Date()) -> Bool {
        lock.withLock {
            saveStateUnlocked(WidgetProviderSwitcherState(selectedIndex: max(0, index), updatedAt: now))
        }
    }

    /// Advances the persisted provider index by `delta` (positive or negative),
    /// wrapping cleanly modulo `providerCount`.
    @discardableResult
    public func step(delta: Int, providerCount: Int, now: Date = Date()) -> Int {
        lock.withLock {
            guard providerCount > 0 else {
                _ = saveStateUnlocked(WidgetProviderSwitcherState(selectedIndex: 0, updatedAt: now))
                return 0
            }
            let current = loadStateUnlocked()?.selectedIndex ?? 0
            let normalizedCurrent = Self.normalizedIndex(current, count: providerCount)
            let nextIndex = Self.normalizedIndex(normalizedCurrent + delta, count: providerCount)
            _ = saveStateUnlocked(WidgetProviderSwitcherState(selectedIndex: nextIndex, updatedAt: now))
            return nextIndex
        }
    }

    public func resolveSelection(from snapshot: WidgetSnapshot) -> WidgetProviderSwitcherSelection? {
        let items = snapshot.allQuotaItems
        guard !items.isEmpty else { return nil }
        let index = Self.normalizedIndex(loadSelectedIndex(), count: items.count)
        return WidgetProviderSwitcherSelection(item: items[index], index: index, total: items.count)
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
