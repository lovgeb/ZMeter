import Foundation

private enum JSONRPCID: Encodable, Sendable {
    case string(String)
    case integer(Int64)
    case number(Double)
    case null

    init(raw: Any) {
        if let string = raw as? String {
            self = .string(string)
        } else if let number = raw as? NSNumber {
            if type(of: number) == type(of: NSNumber(value: true)) {
                self = .null
            } else if number.doubleValue.rounded(.towardZero) == number.doubleValue,
                      let intValue = Int64(exactly: number.doubleValue)
            {
                self = .integer(intValue)
            } else {
                self = .number(number.doubleValue)
            }
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value):
            try container.encode(value)
        case let .integer(value):
            try container.encode(value)
        case let .number(value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

private struct MCPToolCallTextContent: Encodable, Sendable {
    let type = "text"
    let text: String
}

private struct MCPToolCallResult: Encodable, Sendable {
    let content: [MCPToolCallTextContent]
    let isError: Bool
}

private struct JSONRPCResultEnvelope<Result: Encodable>: Encodable {
    let jsonrpc = "2.0"
    let id: JSONRPCID
    let result: Result
}

private struct MCPRequestContext {
    let state: LocalAPIStateSnapshot
    let revision: Int?
    let cache: LocalAPIResponseCache?
    let now: Date
}

/// Stateless Streamable HTTP MCP JSON-RPC 2.0 handler served at `POST /mcp`.
public enum LocalAPIMCPHandler {
    public static let defaultProtocolVersion = "2024-11-05"
    private static let supportedProtocolVersions: Set<String> = ["2024-11-05", "2025-03-26"]

    private static let readOnlyAnnotations: [String: Bool] = [
        "readOnlyHint": true,
        "destructiveHint": false,
        "idempotentHint": true,
        "openWorldHint": false
    ]

    public static func handle(
        body: Data,
        state: LocalAPIStateSnapshot,
        revision: Int? = nil,
        cache: LocalAPIResponseCache? = nil,
        now: Date = Date()
    ) -> LocalHTTPResponse {
        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(with: body, options: [])
        } catch {
            return jsonRPCError(id: NSNull(), code: -32700, message: "Parse error")
        }
        guard let payload = rawObject as? [String: Any] else {
            return jsonRPCError(id: NSNull(), code: -32600, message: "Invalid Request")
        }
        let isValidVersion = payload["jsonrpc"] as? String == "2.0"
        guard isValidVersion, let method = payload["method"] as? String, !method.isEmpty else {
            return jsonRPCError(id: NSNull(), code: -32600, message: "Invalid Request")
        }

        let requestID = payload["id"]
        let params = payload["params"] as? [String: Any] ?? [:]

        // JSON-RPC notifications omit `id` and expect 202 Accepted with no body.
        if requestID == nil || method.hasPrefix("notifications/") {
            return LocalHTTPResponse.accepted()
        }
        let resolvedID = requestID ?? NSNull()

        switch method {
        case "initialize":
            return handleInitialize(id: resolvedID, params: params)
        case "ping":
            return jsonRPCResult(id: resolvedID, result: [String: Any]())
        case "tools/list":
            return jsonRPCResult(id: resolvedID, result: ["tools": toolDefinitions()])
        case "tools/call":
            let context = MCPRequestContext(state: state, revision: revision, cache: cache, now: now)
            return handleToolCall(id: resolvedID, params: params, context: context)
        default:
            return jsonRPCError(id: resolvedID, code: -32601, message: "Method not found: \(method)")
        }
    }

    private static func handleInitialize(id: Any, params: [String: Any]) -> LocalHTTPResponse {
        let requestedVersion = params["protocolVersion"] as? String
        let negotiatedVersion: String = if let requestedVersion, supportedProtocolVersions.contains(requestedVersion) {
            requestedVersion
        } else {
            defaultProtocolVersion
        }
        let result: [String: Any] = [
            "protocolVersion": negotiatedVersion,
            "capabilities": [
                "tools": [String: Any]()
            ],
            "serverInfo": [
                "name": "zmeter",
                "version": ZMeterAppInfo.version
            ]
        ]
        return jsonRPCResult(id: id, result: result)
    }

    private static func handleToolCall(
        id: Any,
        params: [String: Any],
        context: MCPRequestContext
    ) -> LocalHTTPResponse {
        guard let name = params["name"] as? String, !name.isEmpty else {
            return jsonRPCError(id: id, code: -32602, message: "Missing required tool name.")
        }
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        let provider = arguments["provider"] as? String

        do {
            guard let text = try resolveToolPayloadText(
                name: name,
                provider: provider,
                context: context
            ) else {
                return jsonRPCError(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            let envelope = JSONRPCResultEnvelope(
                id: JSONRPCID(raw: id),
                result: MCPToolCallResult(
                    content: [MCPToolCallTextContent(text: text)],
                    isError: false
                )
            )
            return encodeEnvelope(envelope)
        } catch {
            return jsonRPCError(id: id, code: -32603, message: "Internal error encoding tool result.")
        }
    }

    private static func resolveToolPayloadText(
        name: String,
        provider: String?,
        context: MCPRequestContext
    ) throws -> String? {
        guard let routePath = toolRoutePath(for: name) else { return nil }

        let queryItems: [String: String] = provider.map { ["provider": $0] } ?? [:]
        let cacheKey = LocalAPIRouter.makeCacheKey(
            routePath: routePath,
            queryItems: queryItems,
            state: context.state,
            revision: context.revision,
            now: context.now
        )
        if let cache = context.cache, let cacheKey, let cachedText = cache.text(for: cacheKey) {
            return cachedText
        }

        let encodedData: Data
        switch name {
        case "quota_status":
            let payload = LocalAPIRouter.buildQuotaPayload(
                state: context.state,
                provider: provider,
                now: context.now
            )
            encodedData = try LocalAPIRouter.encodeISO8601JSON(payload)
        case "usage_summary":
            let payload = LocalAPIRouter.buildUsagePayload(state: context.state, now: context.now)
            encodedData = try LocalAPIRouter.encodeISO8601JSON(payload)
        case "quota_history":
            let payload = LocalAPIRouter.buildHistoryPayload(state: context.state, provider: provider)
            encodedData = try LocalAPIRouter.encodeISO8601JSON(payload)
        default:
            let payload = LocalAPIRouter.buildHealthPayload(state: context.state, now: context.now)
            encodedData = try LocalAPIRouter.encodeISO8601JSON(payload)
        }

        let text = String(bytes: encodedData, encoding: .utf8) ?? "{}"
        if let cache = context.cache, let cacheKey {
            cache.store(encodedData, for: cacheKey, utf8Text: text)
        }
        return text
    }

    private static func toolRoutePath(for name: String) -> String? {
        switch name {
        case "quota_status":
            "/v1/quota"
        case "usage_summary":
            "/v1/usage"
        case "quota_history":
            "/v1/history"
        case "provider_health":
            "/v1/health"
        default:
            nil
        }
    }

    private static func encodeEnvelope(_ envelope: some Encodable) -> LocalHTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(envelope) else {
            return LocalHTTPResponse.error(
                statusCode: 500,
                reasonPhrase: "Internal Server Error",
                message: "Failed to serialize JSON-RPC response."
            )
        }
        return LocalHTTPResponse.json(body: data)
    }
}

private extension LocalAPIMCPHandler {
    static func toolDefinitions() -> [[String: Any]] {
        let providerProperty: [String: Any] = [
            "type": "string",
            "description": "Optional canonical provider key filter (for example: claude, codex, z.ai)."
        ]
        let emptySchema: [String: Any] = [
            "type": "object",
            "properties": [String: Any](),
            "additionalProperties": false
        ]
        let providerSchema: [String: Any] = [
            "type": "object",
            "properties": ["provider": providerProperty],
            "additionalProperties": false
        ]
        return [
            [
                "name": "quota_status",
                "description": "Return read-only provider quota windows, remaining percentages, and reset times.",
                "inputSchema": providerSchema,
                "annotations": readOnlyAnnotations
            ],
            [
                "name": "usage_summary",
                "description": "Return merged token usage totals across today, week, month, and all-time buckets.",
                "inputSchema": emptySchema,
                "annotations": readOnlyAnnotations
            ],
            [
                "name": "quota_history",
                "description": "Return local quota burndown history samples for tracked provider windows.",
                "inputSchema": providerSchema,
                "annotations": readOnlyAnnotations
            ],
            [
                "name": "provider_health",
                "description": "Return quota source health and upstream provider service status incidents.",
                "inputSchema": emptySchema,
                "annotations": readOnlyAnnotations
            ]
        ]
    }

    static func jsonRPCResult(id: Any, result: [String: Any]) -> LocalHTTPResponse {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
        return serializeEnvelope(envelope)
    }

    static func jsonRPCError(id: Any, code: Int, message: String) -> LocalHTTPResponse {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ]
        return serializeEnvelope(envelope)
    }

    static func serializeEnvelope(_ envelope: [String: Any]) -> LocalHTTPResponse {
        guard let data = try? JSONSerialization.data(
            withJSONObject: envelope,
            options: [.sortedKeys]
        ) else {
            return LocalHTTPResponse.error(
                statusCode: 500,
                reasonPhrase: "Internal Server Error",
                message: "Failed to serialize JSON-RPC response."
            )
        }
        return LocalHTTPResponse.json(body: data)
    }
}
