import Foundation

/// Validation failures for user-supplied runtime environment variable bindings.
public enum ProviderEnvVarValidationError: Error, Equatable, Hashable, Sendable {
    case invalidFormat
    case reservedSystemVariable(String)
    case conflictsWithBuiltInProvider(variable: String, providerKey: String)
    case conflictsWithCustomProvider(variable: String, providerKey: String)

    public func localizedMessage(
        customProviders: [CustomProviderEntry] = [],
        chinese: Bool = prefersChinese
    ) -> String {
        switch self {
        case .invalidFormat:
            return L("Use uppercase letters, digits, and underscores (e.g. MY_API_KEY)", chinese: chinese)
        case let .reservedSystemVariable(variable):
            return String(
                format: L("%@ is a reserved system variable and cannot be used", chinese: chinese),
                variable
            )
        case let .conflictsWithBuiltInProvider(variable, providerKey):
            let owner = ProviderCatalog.displayName(for: providerKey, chinese: chinese)
            return String(
                format: L("%@ is already used by %@", chinese: chinese),
                variable,
                owner
            )
        case let .conflictsWithCustomProvider(variable, providerKey):
            let owner = ProviderCatalog.displayName(
                for: providerKey,
                customProviders: customProviders,
                chinese: chinese
            )
            return String(
                format: L("%@ is already assigned to %@", chinese: chinese),
                variable,
                owner
            )
        }
    }
}

/// Validates and sanitizes optional runtime environment variable names for custom and unmapped providers.
public enum ProviderEnvironmentVariableValidator {
    public static let reservedExactNames: Set<String> = [
        "PATH",
        "HOME",
        "SHELL",
        "USER",
        "TMPDIR"
    ]

    public static let reservedPrefixes: [String] = [
        "DYLD_",
        "LD_"
    ]

    /// Checks whether `candidate` matches `^[A-Z][A-Z0-9_]*$`.
    public static func isValidSyntax(_ candidate: String) -> Bool {
        let scalars = candidate.unicodeScalars
        guard let first = scalars.first, isASCIIUppercase(first) else {
            return false
        }
        return scalars.dropFirst().allSatisfy { scalar in
            isASCIIUppercase(scalar) || isASCIIDigit(scalar) || scalar == "_"
        }
    }

    /// Returns `true` if `candidate` is a reserved system environment variable (`PATH`, `HOME`,
    /// `SHELL`, `USER`, `TMPDIR`, `DYLD_*`, `LD_*`).
    public static func isReservedSystemVariable(_ candidate: String) -> Bool {
        let upper = candidate.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.isEmpty else { return false }
        if reservedExactNames.contains(upper) {
            return true
        }
        return reservedPrefixes.contains { upper.hasPrefix($0) }
    }

    /// Returns the canonical provider key of a built-in or mapped catalog provider that already
    /// claims `envVar`, or `nil` if unclaimed.
    public static func builtInProviderKey(claiming envVar: String) -> String? {
        for descriptor in ProviderCredentialRegistry.builtInProviders
            where descriptor.environmentVariables.contains(envVar)
        {
            return descriptor.canonicalKey
        }
        for providerKey in ProviderCredentialRegistry.extraProviderEnvironmentVariables.keys.sorted() {
            if let vars = ProviderCredentialRegistry.extraProviderEnvironmentVariables[providerKey],
               vars.contains(envVar)
            {
                return providerKey
            }
        }
        return nil
    }

    /// Validates a non-empty environment variable binding for `rawProviderKey`, checking syntax,
    /// reserved system names, built-in/mapped conflicts, and conflicts with other custom bindings.
    public static func validate(
        _ raw: String,
        forProvider rawProviderKey: String,
        existingCustomBindings: [String: String] = [:]
    ) -> Result<String, ProviderEnvVarValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidSyntax(trimmed) else {
            return .failure(.invalidFormat)
        }
        if isReservedSystemVariable(trimmed) {
            return .failure(.reservedSystemVariable(trimmed))
        }
        if let ownerKey = builtInProviderKey(claiming: trimmed) {
            return .failure(.conflictsWithBuiltInProvider(variable: trimmed, providerKey: ownerKey))
        }
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        for otherRawKey in existingCustomBindings.keys.sorted() {
            let otherKey = ProviderCatalog.normalizeProviderKey(otherRawKey)
            guard !otherKey.isEmpty, otherKey != targetKey else { continue }
            if existingCustomBindings[otherRawKey] == trimmed {
                return .failure(.conflictsWithCustomProvider(variable: trimmed, providerKey: otherKey))
            }
        }
        return .success(trimmed)
    }

    /// Sanitizes an optional persisted environment variable name, returning `nil` if empty,
    /// malformed, reserved, or conflicting with a built-in/mapped provider variable.
    public static func sanitize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidSyntax(trimmed),
              !isReservedSystemVariable(trimmed),
              builtInProviderKey(claiming: trimmed) == nil else { return nil }
        return trimmed
    }

    /// Produces a readable placeholder such as `e.g. OLLAMA_API_KEY` for a provider key.
    public static func suggestedPlaceholder(for rawProviderKey: String, chinese: Bool = prefersChinese) -> String {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        var stem = ""
        var previousWasUnderscore = false
        for scalar in key.uppercased().unicodeScalars {
            if isASCIIUppercase(scalar) || isASCIIDigit(scalar) {
                stem.unicodeScalars.append(scalar)
                previousWasUnderscore = false
            } else if !stem.isEmpty, !previousWasUnderscore {
                stem.append("_")
                previousWasUnderscore = true
            }
        }
        while stem.hasSuffix("_") {
            stem.removeLast()
        }
        let example = if let first = stem.unicodeScalars.first, isASCIIUppercase(first) {
            "\(stem)_API_KEY"
        } else {
            "MY_GATEWAY_API_KEY"
        }
        return String(format: L("e.g. %@", chinese: chinese), example)
    }

    private static func isASCIIUppercase(_ scalar: Unicode.Scalar) -> Bool {
        (0x41 ... 0x5A).contains(scalar.value)
    }

    private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        (0x30 ... 0x39).contains(scalar.value)
    }
}
