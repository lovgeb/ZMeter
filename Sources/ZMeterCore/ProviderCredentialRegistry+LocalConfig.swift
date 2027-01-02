import Foundation

extension ProviderCredentialRegistry {
    struct LocalConfigSources {
        let localConfigURL: URL
        let cursorStateDBURL: URL?
        let kiroDatabaseURL: URL?
        let ghAuthTokenProvider: (() -> String?)?
        let ampSecretsURL: URL?
    }

    static func resolveLocalConfigCredential(
        for descriptor: ProviderCredentialDescriptor,
        sources: LocalConfigSources
    ) -> String? {
        if descriptor.supportsLocalZCodeConfig, let localKey = readLocalZCodeAPIKey(at: sources.localConfigURL) {
            return localKey
        }
        if descriptor.supportsLocalGHCLI,
           let rawToken = sources.ghAuthTokenProvider?()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawToken.isEmpty
        {
            return rawToken
        }
        if descriptor.supportsLocalCursorState,
           let dbURL = sources.cursorStateDBURL,
           let localToken = CursorLocalTokenReader.readAccessToken(at: dbURL)
        {
            return localToken
        }
        if descriptor.supportsLocalKiroState,
           let dbURL = sources.kiroDatabaseURL,
           let localToken = KiroLocalTokenReader.readAccessToken(at: dbURL)
        {
            return localToken
        }
        if descriptor.supportsLocalAmpSecrets,
           let secretsURL = sources.ampSecretsURL,
           let ampKey = AmpLocalSecretsReader.readAPIKey(at: secretsURL)
        {
            return ampKey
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
