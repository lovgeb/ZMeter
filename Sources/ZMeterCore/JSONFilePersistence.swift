import Foundation

/// Shared ISO-8601 JSON codec factories and atomic file persistence helpers
/// used by `QuotaHistoryStore`, `SnapshotCache`, and `WidgetSnapshotStore`.
public enum JSONFilePersistence {
    public static func makeISO8601Encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func makeISO8601Decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func writeAtomically(
        _ value: some Encodable,
        to url: URL,
        encoder: JSONEncoder = makeISO8601Encoder()
    ) throws {
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path(percentEncoded: false)) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }

    public static func writeAsync(
        _ value: some Encodable & Sendable,
        to url: URL,
        on queue: DispatchQueue,
        failureMessagePrefix: String,
        logCategory: String
    ) {
        queue.async {
            do {
                try writeAtomically(value, to: url)
            } catch {
                ZMeterLogger.shared.warning(
                    "\(failureMessagePrefix): \(error.localizedDescription)",
                    category: logCategory,
                    stage: "write"
                )
            }
        }
    }
}
