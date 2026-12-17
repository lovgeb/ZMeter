import Foundation

/// Atomic JSON persistence store backed by a shared App Group container
/// (`group.com.zmeter.menubar`) for sharing quota and token snapshots
/// between the main ZMeter menu bar app and the WidgetKit extension.
public final class WidgetSnapshotStore: Sendable {
    public static let appGroupIdentifier = "group.com.zmeter.menubar"
    public static let defaultFileName = "widget-snapshot.json"
    public static let shared = WidgetSnapshotStore()

    private let appGroupIdentifier: String?
    private let fileName: String
    private let explicitFileURL: URL?

    public init(
        appGroupIdentifier: String = WidgetSnapshotStore.appGroupIdentifier,
        fileName: String = WidgetSnapshotStore.defaultFileName
    ) {
        self.appGroupIdentifier = appGroupIdentifier
        self.fileName = fileName
        explicitFileURL = nil
    }

    public init(fileURL: URL) {
        appGroupIdentifier = nil
        fileName = fileURL.lastPathComponent
        explicitFileURL = fileURL
    }

    public var snapshotFileURL: URL? {
        if let explicitFileURL {
            return explicitFileURL
        }
        guard let appGroupIdentifier else { return nil }
        #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS)
            guard let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: appGroupIdentifier
            ) else {
                return nil
            }
            return container.appendingPathComponent(fileName, isDirectory: false)
        #else
            return nil
        #endif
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

    /// Reads and validates the latest snapshot from disk.
    /// Returns `nil` when the file is missing, empty, corrupt, or has an unsupported schema version.
    public func load() -> WidgetSnapshot? {
        guard let targetURL = snapshotFileURL, let data = try? Data(contentsOf: targetURL), !data.isEmpty,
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

        let tempURL = directory.appendingPathComponent(
            ".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        var shouldCleanupTemp = true
        defer {
            if shouldCleanupTemp {
                try? fileManager.removeItem(at: tempURL)
            }
        }

        try data.write(to: tempURL, options: [])
        let result = tempURL.path.withCString { src in
            targetURL.path.withCString { dst in
                rename(src, dst)
            }
        }
        if result != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        shouldCleanupTemp = false
    }
}
