import Foundation
import ZMeterCore

/// Shared App Group container resolution, bounded JSON reads, and POSIX atomic
/// file writes used by `WidgetSnapshotStore` and `WidgetProviderSwitcherStore`.
enum WidgetAppGroupFileIO {
    static func defaultContainerURL(for appGroupIdentifier: String) -> URL? {
        #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS)
            FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: appGroupIdentifier
            )
        #else
            nil
        #endif
    }

    static func readJSON<T: Decodable>(
        _ type: T.Type,
        from url: URL,
        maxBytes: Int,
        decoder: JSONDecoder
    ) -> T? {
        guard let data = BoundedFileReader.readData(at: url, maxBytes: maxBytes),
              !data.isEmpty,
              let decoded = try? decoder.decode(type, from: data) else { return nil }
        return decoded
    }

    static func writeAtomically(_ data: Data, to targetURL: URL) throws {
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
