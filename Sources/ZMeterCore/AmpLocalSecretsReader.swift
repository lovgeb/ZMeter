import Foundation

/// Reads Amp's local API key from `~/.local/share/amp/secrets.json` using bounded file I/O.
public enum AmpLocalSecretsReader {
    public static var defaultSecretsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".local/share/amp/secrets.json")
    }

    /// Reads an Amp API key from `secretsURL` and registers any resolved secret with `ZMeterLogger`.
    public static func readAPIKey(at secretsURL: URL = defaultSecretsURL) -> String? {
        guard let data = BoundedFileReader.readData(
                  at: secretsURL,
                  maxBytes: BoundedFileReader.maxLocalConfigBytes,
                  followSymlinks: false
              ),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = extractAPIKey(from: json) else { return nil }
        ZMeterLogger.registerSensitiveValue(token, forKey: KeychainStore.providerAccount(for: "amp"))
        return token
    }

    private static func extractAPIKey(from json: [String: Any]) -> String? {
        let preferredKeys = [
            "apiKey@https://ampcode.com/",
            "apiKey@https://ampcode.com",
            "apiKey",
            "api_key",
            "accessToken",
            "access_token",
            "token"
        ]
        for key in preferredKeys {
            if let value = extractTokenString(from: json[key]) {
                return value
            }
        }
        let matchingKeys = json.keys.sorted().filter { key in
            let lowered = key.lowercased()
            return lowered.hasPrefix("apikey@https://ampcode.com")
                || lowered.hasPrefix("apikey@ampcode.com")
        }
        for key in matchingKeys {
            if let value = extractTokenString(from: json[key]) {
                return value
            }
        }
        return nil
    }

    private static func extractTokenString(from rawValue: Any?) -> String? {
        if let stringValue = rawValue as? String {
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let nested = rawValue as? [String: Any] {
            for key in ["apiKey", "api_key", "accessToken", "access_token", "token"] {
                if let value = nested[key] as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        return trimmed
                    }
                }
            }
        }
        return nil
    }
}
