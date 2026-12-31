import Foundation

/// Supported local LLM runtimes monitored over macOS loopback endpoints.
public enum LocalRuntimeKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case ollama
    case lmstudio
    case omlx

    public var id: String { rawValue }

    public var defaultPort: Int {
        switch self {
        case .ollama: 11434
        case .lmstudio: 1234
        case .omlx: 8000
        }
    }

    public var displayName: String {
        AgentNaming.displayName(for: rawValue)
    }

    public func sanitizePort(_ value: Int?) -> Int {
        let validRange = QuotaDisplaySettings.minLocalAPIPort ... QuotaDisplaySettings.maxLocalAPIPort
        guard let value, validRange.contains(value) else {
            return defaultPort
        }
        return value
    }
}

/// One model currently loaded in memory by a local LLM runtime.
public struct LocalRuntimeModel: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let memoryBytes: Int64?
    public let vramBytes: Int64?
    public let contextLength: Int?
    public let quantization: String?
    public let parameterSize: String?

    public init(
        id: String? = nil,
        name: String,
        memoryBytes: Int64? = nil,
        vramBytes: Int64? = nil,
        contextLength: Int? = nil,
        quantization: String? = nil,
        parameterSize: String? = nil
    ) {
        self.id = id ?? name
        self.name = name
        self.memoryBytes = memoryBytes.flatMap { $0 > 0 ? $0 : nil }
        self.vramBytes = vramBytes.flatMap { $0 > 0 ? $0 : nil }
        self.contextLength = contextLength.flatMap { $0 > 0 ? $0 : nil }
        self.quantization = quantization?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.parameterSize = parameterSize?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    /// Best-available memory footprint in bytes (prefers VRAM when reported, otherwise total RAM).
    public var effectiveMemoryBytes: Int64? {
        if let vramBytes, vramBytes > 0 {
            return vramBytes
        }
        return memoryBytes
    }

    public var usesVRAM: Bool {
        (vramBytes ?? 0) > 0
    }
}

/// Point-in-time telemetry snapshot for a single local LLM runtime.
public struct LocalRuntimeSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: String { kind.rawValue }
    public let kind: LocalRuntimeKind
    public let port: Int
    public let isRunning: Bool
    public let loadedModels: [LocalRuntimeModel]
    public let availableModelCount: Int
    public let dailyTokens: Int
    public let lastPolledAt: Date

    public init(
        kind: LocalRuntimeKind,
        port: Int? = nil,
        isRunning: Bool,
        loadedModels: [LocalRuntimeModel] = [],
        availableModelCount: Int = 0,
        dailyTokens: Int = 0,
        lastPolledAt: Date = Date()
    ) {
        self.kind = kind
        self.port = kind.sanitizePort(port)
        self.isRunning = isRunning
        self.loadedModels = loadedModels
        self.availableModelCount = max(0, availableModelCount)
        self.dailyTokens = max(0, dailyTokens)
        self.lastPolledAt = lastPolledAt
    }

    public var totalMemoryBytes: Int64 {
        loadedModels.reduce(Int64(0)) { partial, model in
            SafeNumerics.addingSaturating(partial, model.effectiveMemoryBytes ?? 0)
        }
    }

    /// True when the runtime is live with at least one loaded model or recorded daily tokens.
    public var isActive: Bool {
        isRunning && (!loadedModels.isEmpty || dailyTokens > 0)
    }
}

/// User overrides for enabling/disabling local runtimes and customizing loopback ports.
public struct LocalRuntimeSettings: Codable, Equatable, Sendable {
    public var enabledOverrides: [String: Bool]
    public var portOverrides: [String: Int]

    public static let `default` = LocalRuntimeSettings()

    public init(
        enabledOverrides: [String: Bool] = [:],
        portOverrides: [String: Int] = [:]
    ) {
        self.enabledOverrides = Self.sanitizeEnabledOverrides(enabledOverrides)
        self.portOverrides = Self.sanitizePortOverrides(portOverrides)
    }

    public func isEnabled(for kind: LocalRuntimeKind, isInstalled: Bool) -> Bool {
        enabledOverrides[kind.rawValue] ?? isInstalled
    }

    public func isExplicitlyEnabled(_ kind: LocalRuntimeKind) -> Bool {
        enabledOverrides[kind.rawValue] == true
    }

    public func port(for kind: LocalRuntimeKind) -> Int {
        portOverrides[kind.rawValue] ?? kind.defaultPort
    }

    public func hasCustomPort(for kind: LocalRuntimeKind) -> Bool {
        guard let override = portOverrides[kind.rawValue] else { return false }
        return override != kind.defaultPort
    }

    public mutating func setEnabled(_ enabled: Bool?, for kind: LocalRuntimeKind) {
        if let enabled {
            enabledOverrides[kind.rawValue] = enabled
        } else {
            enabledOverrides.removeValue(forKey: kind.rawValue)
        }
    }

    @discardableResult
    public mutating func setPort(_ port: Int?, for kind: LocalRuntimeKind) -> Bool {
        guard let port else {
            portOverrides.removeValue(forKey: kind.rawValue)
            return true
        }
        guard (QuotaDisplaySettings.minLocalAPIPort ... QuotaDisplaySettings.maxLocalAPIPort).contains(port) else {
            return false
        }
        if port == kind.defaultPort {
            portOverrides.removeValue(forKey: kind.rawValue)
        } else {
            portOverrides[kind.rawValue] = port
        }
        return true
    }

    public var sanitized: LocalRuntimeSettings {
        LocalRuntimeSettings(
            enabledOverrides: enabledOverrides,
            portOverrides: portOverrides
        )
    }

    private static func sanitizeEnabledOverrides(_ raw: [String: Bool]) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for (rawKey, enabled) in raw {
            let normalized = ProviderCatalog.normalizeProviderKey(rawKey)
            guard LocalRuntimeKind(rawValue: normalized) != nil else { continue }
            result[normalized] = enabled
        }
        return result
    }

    private static func sanitizePortOverrides(_ raw: [String: Int]) -> [String: Int] {
        var result: [String: Int] = [:]
        let validRange = QuotaDisplaySettings.minLocalAPIPort ... QuotaDisplaySettings.maxLocalAPIPort
        for (rawKey, port) in raw {
            let normalized = ProviderCatalog.normalizeProviderKey(rawKey)
            guard let kind = LocalRuntimeKind(rawValue: normalized),
                  validRange.contains(port),
                  port != kind.defaultPort else { continue }
            result[normalized] = port
        }
        return result
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
