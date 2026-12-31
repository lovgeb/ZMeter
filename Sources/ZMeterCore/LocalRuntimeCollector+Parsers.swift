import Foundation

public extension LocalRuntimeCollector {
    internal func probeOllama(port: Int, now: Date) async -> LocalRuntimeSnapshot? {
        guard let (psData, psStatus) = await fetchLoopback(port: port, path: "/api/ps"),
              (200 ... 299).contains(psStatus) else { return nil }

        let loadedModels = Self.parseOllamaRunningModels(from: psData)
        var availableCount = loadedModels.count
        if let (tagsData, tagsStatus) = await fetchLoopback(port: port, path: "/api/tags"),
           (200 ... 299).contains(tagsStatus)
        {
            availableCount = max(availableCount, Self.parseOllamaTagsCount(from: tagsData))
        }

        return LocalRuntimeSnapshot(
            kind: .ollama,
            port: port,
            isRunning: true,
            loadedModels: loadedModels,
            availableModelCount: availableCount,
            dailyTokens: 0,
            lastPolledAt: now
        )
    }

    internal func probeLMStudio(port: Int, now: Date) async -> LocalRuntimeSnapshot? {
        let loadedModels: [LocalRuntimeModel]
        let availableCount: Int

        if let (v0Data, v0Status) = await fetchLoopback(port: port, path: "/api/v0/models"),
           (200 ... 299).contains(v0Status)
        {
            let parsed = Self.parseLMStudioV0Models(from: v0Data)
            loadedModels = parsed.loaded
            availableCount = parsed.availableCount
        } else if let (v1Data, v1Status) = await fetchLoopback(port: port, path: "/v1/models"),
                  (200 ... 299).contains(v1Status)
        {
            let parsed = Self.parseOpenAIModels(from: v1Data)
            loadedModels = parsed
            availableCount = parsed.count
        } else {
            return nil
        }

        let dailyTokens = await readDailyTokens(for: .lmstudio, now: now)
        return LocalRuntimeSnapshot(
            kind: .lmstudio,
            port: port,
            isRunning: true,
            loadedModels: loadedModels,
            availableModelCount: availableCount,
            dailyTokens: dailyTokens,
            lastPolledAt: now
        )
    }

    internal func probeOMLX(port: Int, now: Date) async -> LocalRuntimeSnapshot? {
        let loadedModels: [LocalRuntimeModel]
        let availableCount: Int

        if let (statusData, statusCode) = await fetchLoopback(port: port, path: "/status"),
           (200 ... 299).contains(statusCode)
        {
            let parsed = Self.parseOMLXStatus(from: statusData)
            loadedModels = parsed.loaded
            availableCount = parsed.availableCount
        } else if let (v1Data, v1Code) = await fetchLoopback(port: port, path: "/v1/models"),
                  (200 ... 299).contains(v1Code)
        {
            let parsed = Self.parseOpenAIModels(from: v1Data)
            loadedModels = parsed
            availableCount = parsed.count
        } else {
            return nil
        }

        let dailyTokens = await readDailyTokens(for: .omlx, now: now)
        return LocalRuntimeSnapshot(
            kind: .omlx,
            port: port,
            isRunning: true,
            loadedModels: loadedModels,
            availableModelCount: availableCount,
            dailyTokens: dailyTokens,
            lastPolledAt: now
        )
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
