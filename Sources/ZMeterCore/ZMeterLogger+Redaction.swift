import Foundation

extension ZMeterLogger {
    private static let secretsLock = NSLock()
    private static let cachedEnvironmentSecrets: Set<String> = {
        let env = ProcessInfo.processInfo.environment
        var secrets = Set<String>()
        for key in ProviderCredentialRegistry.allEnvironmentVariables {
            if let value = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), value.count >= 4 {
                secrets.insert(value)
            }
        }
        for (key, rawValue) in env where key.hasPrefix("ZMETER_") && !nonSecretZMeterEnvKeys.contains(key) {
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count >= 4 {
                secrets.insert(value)
            }
        }
        return secrets
    }()

    private static var registeredSensitiveValuesByKey: [String: String] = [:]
    private static var cachedSortedSecrets: [String] = cachedEnvironmentSecrets.sorted { $0.count > $1.count }

    /// Registers or clears an in-memory sensitive value under a logical key (for example,
    /// `KeychainStore.glmAccount`). Passing `nil` or a value shorter than 4 characters clears the slot.
    public static func registerSensitiveValue(_ value: String?, forKey key: String) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.flatMap { $0.count >= 4 ? $0 : nil }
        secretsLock.lock()
        defer { secretsLock.unlock() }
        guard registeredSensitiveValuesByKey[key] != normalized else { return }
        if let normalized {
            registeredSensitiveValuesByKey[key] = normalized
        } else {
            registeredSensitiveValuesByKey.removeValue(forKey: key)
        }
        var combined = cachedEnvironmentSecrets
        combined.formUnion(registeredSensitiveValuesByKey.values)
        cachedSortedSecrets = combined.sorted { $0.count > $1.count }
    }

    private static func baseSortedSecrets() -> [String] {
        secretsLock.lock()
        defer { secretsLock.unlock() }
        return cachedSortedSecrets
    }

    private static let nonSecretZMeterEnvKeys: Set<String> = [
        "ZMETER_DEBUG",
        "ZMETER_WINDOW",
        "ZMETER_LANG",
        "ZMETER_SETTINGS",
        "ZMETER_SETUP",
        "ZMETER_UNCLIPPED",
        "ZMETER_AGENT",
        "ZMETER_SUBS",
        "ZMETER_EXPORT_TEST"
    ]

    private static let envKeyRegex = #/
        (?i)\b(
            GLM_API_KEY|ZAI_API_KEY|ANTHROPIC_API_KEY|OPENAI_API_KEY|
            GOOGLE_API_KEY|GEMINI_API_KEY|GITHUB_TOKEN|COPILOT_API_KEY|
            MOONSHOT_API_KEY|KIMI_API_KEY|MINIMAX_API_KEY|OPENCODE_API_KEY|
            CURSOR_API_KEY|
            ZMETER_(?!
                AGENT\b|DEBUG\b|EXPORT_TEST\b|LANG\b|SETTINGS\b|
                SETUP\b|SUBS\b|UNCLIPPED\b|WINDOW\b
            )[A-Z0-9_]+
        )(\s*[:=]\s*["']?)([^\s"',\x3B\}]+)(["']?)
    /#

    private static let bearerHeaderRegex = #/(?i)(Authorization\s*:\s*Bearer\s+)[^\s"',\x3B\}]+/#
    private static let bearerTokenRegex = #/(?i)\b(Bearer\s+)[A-Za-z0-9\-._~+/]+=*/#
    private static let cookieHeaderRegex = #/(?i)(Cookie\s*:\s*)[^\r\n]+/#
    private static let sessionKeyRegex = #/(?i)\b(session[_-]?key\s*=\s*)[^\s"',\x3B\}]+/#
    private static let secretFieldRegex = #/
        (?i)("?(?:
            api[_-]?key|access[_-]?token|refresh[_-]?token|oauth[_-]?token|
            id[_-]?token|client[_-]?secret|auth[_-]?token|token|secret
        )"?\s*[:=]\s*"?)([^\s"',\x3B\}]+)("?)
    /#
    private static let tokenPrefixRegex = #/
        \b(?:
            sk-[A-Za-z0-9_\-]{12,}|
            gh[pousr]_[A-Za-z0-9_]{12,}|
            AIza[A-Za-z0-9_\-]{16,}|
            ya29\.[A-Za-z0-9_\-\.]{16,}|
            eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}
        )\b
    /#
    private static let macUserPathRegex = #//Users/[^/\s"']+/#
    private static let linuxUserPathRegex = #//home/[^/\s"']+/#

    struct RedactionSnapshot: Sendable {
        let sortedSecrets: [String]
        let normalizedHomePath: String?
    }

    public static func redact(
        _ input: String,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
        extraSecrets: [String] = []
    ) -> String {
        guard !input.isEmpty else { return input }
        let snapshot = makeRedactionSnapshot(homePath: homePath, extraSecrets: extraSecrets)
        return redact(input, using: snapshot)
    }

    static func makeRedactionSnapshot(
        homePath: String,
        extraSecrets: [String] = []
    ) -> RedactionSnapshot {
        let baseSecrets = baseSortedSecrets()
        let sortedSecrets: [String]
        if extraSecrets.isEmpty {
            sortedSecrets = baseSecrets
        } else {
            var secretSet = Set(baseSecrets)
            for rawSecret in extraSecrets {
                let trimmed = rawSecret.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count >= 4 {
                    secretSet.insert(trimmed)
                }
            }
            sortedSecrets = secretSet.sorted { $0.count > $1.count }
        }
        let normalized = normalizeHomePath(homePath)
        let effectiveHomePath = (!homePath.isEmpty && normalized != "/") ? normalized : nil
        return RedactionSnapshot(sortedSecrets: sortedSecrets, normalizedHomePath: effectiveHomePath)
    }

    static func redact(_ input: String, using snapshot: RedactionSnapshot) -> String {
        guard !input.isEmpty else { return input }
        var result = input

        // 1. Strip registered active secrets, live environment API keys, and caller-supplied secrets.
        for secret in snapshot.sortedSecrets {
            result = result.replacingOccurrences(of: secret, with: "[REDACTED]")
        }

        // 2. Strip named API key env assignments.
        result = result.replacing(envKeyRegex) { "\($0.output.1)\($0.output.2)[REDACTED]\($0.output.4)" }

        // 3. Strip Bearer / Authorization and Cookie / sessionKey headers.
        result = result.replacing(bearerHeaderRegex) { "\($0.output.1)[REDACTED]" }
        result = result.replacing(bearerTokenRegex) { "\($0.output.1)[REDACTED]" }
        result = result.replacing(cookieHeaderRegex) { "\($0.output.1)[REDACTED]" }
        result = result.replacing(sessionKeyRegex) { "\($0.output.1)[REDACTED]" }

        // 4. Strip JSON / key-value secret fields.
        result = result.replacing(secretFieldRegex) { "\($0.output.1)[REDACTED]\($0.output.3)" }

        // 5. Strip known API key / OAuth / JWT token formats.
        result = result.replacing(tokenPrefixRegex, with: "[REDACTED]")

        // 6. Strip home directory path and macOS/Linux usernames.
        if let normalizedHomePath = snapshot.normalizedHomePath {
            result = result.replacingOccurrences(of: normalizedHomePath, with: "~")
        }
        result = result.replacing(macUserPathRegex, with: "/Users/<redacted>")
        result = result.replacing(linuxUserPathRegex, with: "/home/<redacted>")

        return result
    }

    static func normalizeHomePath(_ path: String) -> String {
        var normalized = path
        while normalized.count > 1, normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }
}
