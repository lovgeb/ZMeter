import Foundation

public extension LocalRuntimeCollector {
    internal func probeOllama(
        port: Int,
        now: Date
    ) async -> Result<LocalRuntimeSnapshot, LocalRuntimeStatusReason> {
        async let psTask = fetchLoopbackDetailed(port: port, path: "/api/ps")
        async let tagsTask = fetchLoopbackDetailed(port: port, path: "/api/tags")

        let psOutcome = await psTask
        guard case let .response(psData, psStatus) = psOutcome else {
            return .failure(Self.statusReason(for: psOutcome))
        }
        guard (200 ... 299).contains(psStatus) else {
            return .failure(.httpError(statusCode: psStatus))
        }
        guard Self.isValidJSONObject(psData) else {
            return .failure(.invalidResponse)
        }

        let loadedModels = Self.parseOllamaRunningModels(from: psData)
        var availableCount = loadedModels.count
        if case let .response(tagsData, tagsStatus) = await tagsTask,
           (200 ... 299).contains(tagsStatus)
        {
            availableCount = max(availableCount, Self.parseOllamaTagsCount(from: tagsData))
        }

        return .success(LocalRuntimeSnapshot(
            kind: .ollama,
            port: port,
            isRunning: true,
            statusReason: .running,
            loadedModels: loadedModels,
            availableModelCount: availableCount,
            dailyTokens: 0,
            lastPolledAt: now
        ))
    }

    internal func probeLMStudio(
        port: Int,
        now: Date,
        dailyTokens preloadedDailyTokens: Int? = nil
    ) async -> Result<LocalRuntimeSnapshot, LocalRuntimeStatusReason> {
        let loadedModels: [LocalRuntimeModel]
        let availableCount: Int

        let primaryOutcome = await fetchLoopbackDetailed(port: port, path: "/api/v0/models")
        switch primaryOutcome {
        case let .response(v0Data, v0Status) where (200 ... 299).contains(v0Status):
            guard Self.isValidJSONObject(v0Data) else {
                return .failure(.invalidResponse)
            }
            let parsed = Self.parseLMStudioV0Models(from: v0Data)
            loadedModels = parsed.loaded
            availableCount = parsed.availableCount
        case .response:
            let fallbackOutcome = await fetchLoopbackDetailed(port: port, path: "/v1/models")
            if case let .response(v1Data, v1Status) = fallbackOutcome, (200 ... 299).contains(v1Status) {
                guard Self.isValidJSONObject(v1Data) else {
                    return .failure(.invalidResponse)
                }
                let parsed = Self.parseOpenAIModels(from: v1Data)
                loadedModels = parsed
                availableCount = parsed.count
            } else {
                return .failure(Self.preferredFailureReason(primary: primaryOutcome, fallback: fallbackOutcome))
            }
        case .timedOut, .connectionFailed, .invalidResponse:
            return .failure(Self.statusReason(for: primaryOutcome))
        }

        let dailyTokens: Int = if let preloadedDailyTokens {
            preloadedDailyTokens
        } else {
            await readDailyTokens(for: .lmstudio, now: now)
        }
        return .success(LocalRuntimeSnapshot(
            kind: .lmstudio,
            port: port,
            isRunning: true,
            statusReason: .running,
            loadedModels: loadedModels,
            availableModelCount: availableCount,
            dailyTokens: dailyTokens,
            lastPolledAt: now
        ))
    }

    internal func probeOMLX(
        port: Int,
        now: Date,
        dailyTokens preloadedDailyTokens: Int? = nil
    ) async -> Result<LocalRuntimeSnapshot, LocalRuntimeStatusReason> {
        let loadedModels: [LocalRuntimeModel]
        let availableCount: Int

        let primaryOutcome = await fetchLoopbackDetailed(port: port, path: "/status")
        switch primaryOutcome {
        case let .response(statusData, statusCode) where (200 ... 299).contains(statusCode):
            guard Self.isValidJSONObject(statusData) else {
                return .failure(.invalidResponse)
            }
            let parsed = Self.parseOMLXStatus(from: statusData)
            loadedModels = parsed.loaded
            availableCount = parsed.availableCount
        case .response:
            let fallbackOutcome = await fetchLoopbackDetailed(port: port, path: "/v1/models")
            if case let .response(v1Data, v1Code) = fallbackOutcome, (200 ... 299).contains(v1Code) {
                guard Self.isValidJSONObject(v1Data) else {
                    return .failure(.invalidResponse)
                }
                let parsed = Self.parseOpenAIModels(from: v1Data)
                loadedModels = parsed
                availableCount = parsed.count
            } else {
                return .failure(Self.preferredFailureReason(primary: primaryOutcome, fallback: fallbackOutcome))
            }
        case .timedOut, .connectionFailed, .invalidResponse:
            return .failure(Self.statusReason(for: primaryOutcome))
        }

        let dailyTokens: Int = if let preloadedDailyTokens {
            preloadedDailyTokens
        } else {
            await readDailyTokens(for: .omlx, now: now)
        }
        return .success(LocalRuntimeSnapshot(
            kind: .omlx,
            port: port,
            isRunning: true,
            statusReason: .running,
            loadedModels: loadedModels,
            availableModelCount: availableCount,
            dailyTokens: dailyTokens,
            lastPolledAt: now
        ))
    }

    internal static func isValidJSONObject(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }

    internal static func statusReason(for outcome: LocalRuntimeTransportOutcome) -> LocalRuntimeStatusReason {
        switch outcome {
        case let .response(_, statusCode):
            (200 ... 299).contains(statusCode) ? .invalidResponse : .httpError(statusCode: statusCode)
        case .timedOut:
            .timedOut
        case .connectionFailed:
            .stopped
        case .invalidResponse:
            .invalidResponse
        }
    }

    internal static func preferredFailureReason(
        primary: LocalRuntimeTransportOutcome,
        fallback: LocalRuntimeTransportOutcome
    ) -> LocalRuntimeStatusReason {
        let fallbackReason = statusReason(for: fallback)
        if fallbackReason != .stopped {
            return fallbackReason
        }
        return statusReason(for: primary)
    }

    // MARK: - JSON Parsers

    static func parseOllamaRunningModels(from data: Data) -> [LocalRuntimeModel] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["models"] as? [[String: Any]] else { return [] }

        return rows.compactMap { row in
            let name = (row["name"] as? String) ?? (row["model"] as? String)
            guard let modelName = name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !modelName.isEmpty else { return nil }
            let details = row["details"] as? [String: Any]
            return LocalRuntimeModel(
                name: modelName,
                memoryBytes: int64Value(row["size"]),
                vramBytes: int64Value(row["size_vram"]),
                contextLength: intValue(row["context_length"]),
                quantization: details?["quantization_level"] as? String,
                parameterSize: details?["parameter_size"] as? String
            )
        }
    }

    static func parseOllamaTagsCount(from data: Data) -> Int {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["models"] as? [[String: Any]] else { return 0 }
        return rows.count
    }

    static func parseLMStudioV0Models(
        from data: Data
    ) -> (loaded: [LocalRuntimeModel], availableCount: Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return ([], 0) }

        var loaded: [LocalRuntimeModel] = []
        for row in rows {
            let state = (row["state"] as? String)?.lowercased()
            if let state, state != "loaded" { continue }
            guard let rawID = row["id"] as? String else { continue }
            let modelName = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !modelName.isEmpty else { continue }
            let context = intValue(row["loaded_context_length"]) ?? intValue(row["max_context_length"])
            let memory = int64Value(row["memory_bytes"]) ?? int64Value(row["size_bytes"])
            let vram = int64Value(row["vram_bytes"])
            loaded.append(LocalRuntimeModel(
                name: modelName,
                memoryBytes: memory,
                vramBytes: vram,
                contextLength: context,
                quantization: row["quantization"] as? String
            ))
        }
        return (loaded, rows.count)
    }

    static func parseOMLXStatus(
        from data: Data
    ) -> (loaded: [LocalRuntimeModel], availableCount: Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], 0)
        }
        let rows = (root["models"] as? [[String: Any]])
            ?? (root["loaded_models"] as? [[String: Any]])
            ?? (root["data"] as? [[String: Any]])
            ?? []
        var loaded: [LocalRuntimeModel] = []
        for row in rows {
            if let isLoaded = row["loaded"] as? Bool, !isLoaded { continue }
            if let state = (row["state"] as? String)?.lowercased(), state == "unloaded" || state == "not-loaded" {
                continue
            }
            let rawName = (row["id"] as? String) ?? (row["name"] as? String) ?? (row["model"] as? String)
            guard let name = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                continue
            }
            let memory = int64Value(row["memory_bytes"])
                ?? int64Value(row["ram_bytes"])
                ?? int64Value(row["size_bytes"])
                ?? megabytesToBytes(row["memory_mb"])
            let vram = int64Value(row["vram_bytes"]) ?? megabytesToBytes(row["vram_mb"])
            let context = intValue(row["context_length"]) ?? intValue(row["max_context_length"])
            loaded.append(LocalRuntimeModel(
                name: name,
                memoryBytes: memory,
                vramBytes: vram,
                contextLength: context,
                quantization: row["quantization"] as? String
            ))
        }
        let available = intValue(root["available_models"]) ?? max(rows.count, loaded.count)
        return (loaded, available)
    }

    static func parseOpenAIModels(from data: Data) -> [LocalRuntimeModel] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return [] }

        return rows.compactMap { row in
            guard let rawID = row["id"] as? String else { return nil }
            let modelName = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !modelName.isEmpty else { return nil }
            return LocalRuntimeModel(
                name: modelName,
                memoryBytes: int64Value(row["memory_bytes"]) ?? int64Value(row["size_bytes"]),
                vramBytes: int64Value(row["vram_bytes"]),
                contextLength: intValue(row["context_length"]) ?? intValue(row["max_context_length"]),
                quantization: row["quantization"] as? String
            )
        }
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let intVal = raw as? Int { return intVal }
        if let number = raw as? NSNumber { return number.intValue }
        return nil
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        if let int64Val = raw as? Int64 { return int64Val }
        if let intVal = raw as? Int { return Int64(intVal) }
        if let number = raw as? NSNumber { return number.int64Value }
        return nil
    }

    private static func megabytesToBytes(_ raw: Any?) -> Int64? {
        guard let number = raw as? NSNumber else { return nil }
        let value = number.doubleValue
        guard value.isFinite, value > 0 else { return nil }
        let scaled = value * 1_048_576.0
        if !scaled.isFinite || scaled <= 0 { return nil }
        guard let bytes = SafeNumerics.safeRoundedInt64(scaled), bytes > 0 else { return nil }
        return bytes
    }
}
