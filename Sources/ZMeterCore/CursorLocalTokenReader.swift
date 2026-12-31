import Foundation

/// Reads Cursor's local access token from `state.vscdb` via `ReadOnlySQLite` with
/// WAL-safe scratch-copy fallback. Never prompts macOS Keychain for safe-storage decryption.
public enum CursorLocalTokenReader {
    public enum ReadResult: Equatable, Sendable {
        case token(String)
        case encrypted
        case missing
        case unreadable
    }

    public static let sensitiveValueKey = "provider.cursor.local-token"
    public static let accessTokenItemKey = "cursorAuth/accessToken"
    private static let encryptedPrefixes = ["cursor-safe-storage:v1", "v10", "v11"]

    public static var defaultStateDBURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    }

    /// Reads `cursorAuth/accessToken` from Cursor's `ItemTable`, registering any resolved token
    /// with `ZMeterLogger` and returning `.encrypted` for `cursor-safe-storage:v1` entries.
    public static func readAccessTokenResult(
        at dbURL: URL = defaultStateDBURL,
        logger: ZMeterLogger = .shared
    ) -> ReadResult {
        let dbPath = dbURL.path(percentEncoded: false)
        do {
            let rawValue: String? = try ReadOnlySQLite.withDatabase(
                at: dbPath,
                tempPrefix: "cursor-state",
                logger: logger
            ) { database in
                var found: String?
                try database.query(
                    "SELECT value FROM ItemTable WHERE key = '\(accessTokenItemKey)' LIMIT 1"
                ) { stmt in
                    if found == nil {
                        found = ReadOnlySQLite.text(stmt, 0)
                    }
                }
                return found
            }
            return classifyStoredValue(rawValue)
        } catch let error as ReadOnlySQLite.SQLiteError where error == .notFound {
            return .missing
        } catch {
            return .unreadable
        }
    }

    public static func readAccessToken(
        at dbURL: URL = defaultStateDBURL,
        logger: ZMeterLogger = .shared
    ) -> String? {
        guard case let .token(value) = readAccessTokenResult(at: dbURL, logger: logger) else {
            return nil
        }
        return value
    }

    /// Extracts the Cursor user ID (e.g. `user_01...`) from a plain JWT's `sub` claim when available.
    public static func extractUserID(fromJWT token: String) -> String? {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3,
              let payloadData = decodeBase64URL(String(segments[1])),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let sub = (json["sub"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sub.isEmpty else { return nil }
        let userID: String = if let pipeIndex = sub.lastIndex(of: "|") {
            String(sub[sub.index(after: pipeIndex)...])
        } else {
            sub
        }
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(";"),
              !trimmed.contains("\r"),
              !trimmed.contains("\n") else { return nil }
        return trimmed
    }

    static func classifyStoredValue(_ rawValue: String?) -> ReadResult {
        guard let rawValue else { return .missing }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .missing }

        if isEncryptedStorageValue(trimmed) {
            return .encrypted
        }

        let unwrapped = unwrapJSONStringIfNeeded(trimmed)
        if isEncryptedStorageValue(unwrapped) {
            return .encrypted
        }

        let cleaned = unwrapped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              !cleaned.contains("\n"),
              !cleaned.contains("\r") else { return .unreadable }

        ZMeterLogger.registerSensitiveValue(cleaned, forKey: sensitiveValueKey)
        return .token(cleaned)
    }

    private static func isEncryptedStorageValue(_ value: String) -> Bool {
        let lower = value.lowercased()
        if encryptedPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        if value.hasPrefix("{"),
           let data = value.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let type = json["type"] as? String,
           type.caseInsensitiveCompare("Buffer") == .orderedSame
        {
            return true
        }
        return false
    }

    private static func unwrapJSONStringIfNeeded(_ value: String) -> String {
        guard value.hasPrefix("\""), value.hasSuffix("\""),
              let data = value.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(String.self, from: data) else { return value }
        return decoded
    }

    private static func decodeBase64URL(_ input: String) -> Data? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }
}
