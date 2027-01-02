import Foundation

extension ProviderCredentialRegistry {
    static func resolveLocalConfigCredential(
        for descriptor: ProviderCredentialDescriptor,
        localConfigURL: URL,
        cursorStateDBURL: URL?,
        kiroDatabaseURL: URL?,
        ghAuthTokenProvider: (() -> String?)?
    ) -> String? {
        if descriptor.supportsLocalZCodeConfig, let localKey = readLocalZCodeAPIKey(at: localConfigURL) {
            return localKey
        }
        if descriptor.supportsLocalGHCLI,
           let rawToken = ghAuthTokenProvider?()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawToken.isEmpty
        {
            return rawToken
        }
        if descriptor.supportsLocalCursorState,
           let dbURL = cursorStateDBURL,
           let localToken = CursorLocalTokenReader.readAccessToken(at: dbURL)
        {
            return localToken
        }
        if descriptor.supportsLocalKiroState,
           let dbURL = kiroDatabaseURL,
           let localToken = KiroLocalTokenReader.readAccessToken(at: dbURL)
        {
            return localToken
        }
        return nil
    }

    private static func readLocalZCodeAPIKey(at localConfigURL: URL) -> String? {
        let maxBytes = BoundedFileReader.maxLocalConfigBytes
        guard let data = BoundedFileReader.readData(at: localConfigURL, maxBytes: maxBytes),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = json["model"] as? [String: Any], let main = model["main"] as? [String: Any],
              let rawKey = main["apiKey"] as? String else { return nil }
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
