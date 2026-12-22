import Foundation
import ZMeterCore
#if os(macOS)
    import Security
#endif

/// Atomic JSON persistence store backed by a shared App Group container
/// (`<TeamID>.com.zmeter.menubar`, with `group.com.zmeter.menubar` fallback)
/// for sharing quota and token snapshots between the main ZMeter menu bar app
/// and the WidgetKit extension.
public final class WidgetSnapshotStore: @unchecked Sendable {
    public static let appGroupSuffix = "com.zmeter.menubar"
    public static let appGroupIdentifier = "group.\(appGroupSuffix)"
    public static let defaultFileName = "widget-snapshot.json"
    public static let maxSnapshotBytes = BoundedFileReader.maxWidgetSnapshotBytes
    public static let shared = WidgetSnapshotStore(
        appGroupIdentifier: WidgetSnapshotStore.resolveAppGroupIdentifier()
    )

    private let appGroupIdentifier: String?
    private let fileName: String
    private let explicitFileURL: URL?
    private let containerURLProvider: @Sendable (String) -> URL?
    let writeQueue = DispatchQueue(label: "zmeter.widget.snapshot", qos: .utility)
    private let stateLock = NSLock()
    private var cachedContainerURL: URL?
    private var pendingSnapshot: WidgetSnapshot?
    private var pendingCompletions: [@Sendable (Bool) -> Void] = []
    private var isDrainScheduled = false
    private var completedWriteAttempts = 0

    public init(
        appGroupIdentifier: String = WidgetSnapshotStore.appGroupIdentifier,
        fileName: String = WidgetSnapshotStore.defaultFileName,
        containerURLProvider: (@Sendable (String) -> URL?)? = nil
    ) {
        self.appGroupIdentifier = appGroupIdentifier
        self.fileName = fileName
        explicitFileURL = nil
        self.containerURLProvider = containerURLProvider ?? WidgetSnapshotStore.defaultContainerURL(for:)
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

    public static func resolveAppGroupIdentifier(entitledGroups: [String]? = nil) -> String {
        let groups = entitledGroups ?? currentProcessApplicationGroups()
        return groups.first(where: isUsableAppGroupIdentifier) ?? appGroupIdentifier
    }

    static func isUsableAppGroupIdentifier(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$("), !trimmed.hasPrefix(".") else {
            return false
        }
        return true
    }

    private static func currentProcessApplicationGroups() -> [String] {
        #if os(macOS)
            guard let task = SecTaskCreateFromSelf(nil),
                  let rawValue = SecTaskCopyValueForEntitlement(
                      task,
                      "com.apple.security.application-groups" as CFString,
                      nil
                  ) else
            {
                return []
            }
            return rawValue as? [String] ?? []
        #else
            return []
        #endif
    }

    public var snapshotFileURL: URL? {
        if let explicitFileURL {
            return explicitFileURL
        }
        guard let appGroupIdentifier, let container = resolvedContainerURL(for: appGroupIdentifier) else {
            return nil
        }
        return container.appending(component: fileName, directoryHint: .notDirectory)
    }

    private func resolvedContainerURL(for appGroupIdentifier: String) -> URL? {
        stateLock.lock()
        if let cached = cachedContainerURL {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()

        let resolved = containerURLProvider(appGroupIdentifier)
        if let resolved {
            stateLock.lock()
            cachedContainerURL = resolved
            stateLock.unlock()
        }
        return resolved
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Atomically writes `snapshot` to the shared container.
    /// Returns `false` (without throwing or crashing) when the App Group container
    /// is unavailable — for example, in unsigned local ad-hoc builds.
    @discardableResult
    public func save(_ snapshot: WidgetSnapshot) -> Bool {
        stateLock.lock()
        completedWriteAttempts += 1
        stateLock.unlock()

        guard let targetURL = snapshotFileURL else {
            return false
        }
        do {
            let data = try Self.makeEncoder().encode(snapshot)
            try writeAtomically(data, to: targetURL)
            return true
        } catch {
            return false
        }
    }

    /// Atomically writes `snapshot` on a dedicated serial `.utility` queue.
    /// Rapid bursts coalesce so only the latest pending payload is encoded and written,
    /// while all queued completion handlers receive the final write outcome.
    public func saveAsync(
        _ snapshot: WidgetSnapshot,
        completion: (@Sendable (Bool) -> Void)? = nil
    ) {
        stateLock.lock()
        pendingSnapshot = snapshot
        if let completion {
            pendingCompletions.append(completion)
        }
        let shouldSchedule = !isDrainScheduled
        if shouldSchedule {
            isDrainScheduled = true
        }
        stateLock.unlock()

        guard shouldSchedule else { return }
        writeQueue.async { [self] in
            drainPendingWrites()
        }
    }

    private func drainPendingWrites() {
        while true {
            stateLock.lock()
            guard let snapshot = pendingSnapshot else {
                isDrainScheduled = false
                stateLock.unlock()
                return
            }
            let completions = pendingCompletions
            pendingSnapshot = nil
            pendingCompletions.removeAll(keepingCapacity: true)
            stateLock.unlock()

            let saved = save(snapshot)
            for completion in completions {
                completion(saved)
            }
        }
    }

    var writeAttemptCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return completedWriteAttempts
    }

    func waitForPendingWrites() {
        writeQueue.sync {}
    }

    /// Reads and validates the latest snapshot from disk.
    /// Returns `nil` when the file is missing, empty, oversized, non-regular, corrupt,
    /// or has an unsupported schema version.
    public func load(maxBytes: Int = WidgetSnapshotStore.maxSnapshotBytes) -> WidgetSnapshot? {
        guard let targetURL = snapshotFileURL,
              let data = BoundedFileReader.readData(at: targetURL, maxBytes: maxBytes),
              !data.isEmpty,
              let decoded = try? Self.makeDecoder().decode(
                  WidgetSnapshot.self,
                  from: data
              ), decoded.schemaVersion == WidgetSnapshot.currentSchemaVersion else { return nil }
        return decoded
    }

    /// Removes the persisted snapshot file if present.
    public func clear() {
        guard let targetURL = snapshotFileURL else { return }
        try? FileManager.default.removeItem(at: targetURL)
    }

    private func writeAtomically(_ data: Data, to targetURL: URL) throws {
        let fileManager = FileManager.default
        let directory = targetURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let tempURL = directory.appending(
            component: ".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp",
            directoryHint: .notDirectory
        )
        var shouldCleanupTemp = true
        defer {
            if shouldCleanupTemp {
                try? fileManager.removeItem(at: tempURL)
            }
        }

        try data.write(to: tempURL, options: [])
        let result = tempURL.path(percentEncoded: false).withCString { src in
            targetURL.path(percentEncoded: false).withCString { dst in
                rename(src, dst)
            }
        }
        if result != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        shouldCleanupTemp = false
    }
}
