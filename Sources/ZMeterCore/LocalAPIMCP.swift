import Foundation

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
            return handleToolCall(id: resolvedID, params: params, state: state, now: now)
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
                "version": ZMeterCLIRunner.cliVersion
            ]
        ]
        return jsonRPCResult(id: id, result: result)
    }

    private static func handleToolCall(
        id: Any,
        params: [String: Any],
        state: LocalAPIStateSnapshot,
        now: Date
    ) -> LocalHTTPResponse {
        guard let name = params["name"] as? String, !name.isEmpty else {
            return jsonRPCError(id: id, code: -32602, message: "Missing required tool name.")
        }
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        let provider = arguments["provider"] as? String

        do {
            let encodedData: Data
            switch name {
            case "quota_status":
                let payload = LocalAPIRouter.buildQuotaPayload(state: state, provider: provider, now: now)
                encodedData = try LocalAPIRouter.encodeISO8601JSON(payload)
            case "usage_summary":
                let payload = LocalAPIRouter.buildUsagePayload(state: state, now: now)
                encodedData = try LocalAPIRouter.encodeISO8601JSON(payload)
            case "quota_history":
                let payload = LocalAPIRouter.buildHistoryPayload(state: state, provider: provider)
                encodedData = try LocalAPIRouter.encodeISO8601JSON(payload)
            case "provider_health":
                let payload = LocalAPIRouter.buildHealthPayload(state: state, now: now)
                encodedData = try LocalAPIRouter.encodeISO8601JSON(payload)
            default:
                return jsonRPCError(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            let text = String(bytes: encodedData, encoding: .utf8) ?? "{}"
            let result: [String: Any] = [
                "content": [
                    [
                        "type": "text",
                        "text": text
                    ]
                ],
                "isError": false
            ]
            return jsonRPCResult(id: id, result: result)
        } catch {
            return jsonRPCError(id: id, code: -32603, message: "Internal error encoding tool result.")
        }
    }

    private static func toolDefinitions() -> [[String: Any]] {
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

    private static func jsonRPCResult(id: Any, result: [String: Any]) -> LocalHTTPResponse {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
        return serializeEnvelope(envelope)
    }

    private static func jsonRPCError(id: Any, code: Int, message: String) -> LocalHTTPResponse {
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

    private static func serializeEnvelope(_ envelope: [String: Any]) -> LocalHTTPResponse {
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
