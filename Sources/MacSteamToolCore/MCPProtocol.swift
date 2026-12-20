import Foundation

public struct MCPHTTPResult: Sendable {
    public var status: Int
    public var body: Data?
    public init(status: Int, body: Data? = nil) { self.status = status; self.body = body }
}

/// Minimal JSON-RPC 2.0 dispatcher for the MCP tools capability. It is kept
/// separate from the HTTP transport so protocol behavior can be tested without
/// opening a socket.
public enum MCPProtocol {
    public static let latestVersion = "2025-11-25"
    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]

    public static func handle(_ data: Data, context: MCPTools.Context) -> MCPHTTPResult {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return errorResponse(id: NSNull(), code: -32700, message: "Parse error", status: 400)
        }
        guard let request = object as? [String: Any], !(object is [Any]) else {
            return errorResponse(id: NSNull(), code: -32600, message: "Invalid Request", status: 400)
        }
        let hasID = request.keys.contains("id")
        let id = request["id"] ?? NSNull()
        guard request["jsonrpc"] as? String == "2.0" else {
            return errorResponse(id: id, code: -32600, message: "Invalid Request: jsonrpc must be 2.0")
        }
        if request["result"] != nil || request["error"] != nil, request["method"] == nil {
            return MCPHTTPResult(status: 202)
        }
        guard let method = request["method"] as? String, !method.isEmpty else {
            return errorResponse(id: id, code: -32600, message: "Invalid Request: missing method")
        }
        if !hasID {
            // Notifications never receive a JSON-RPC response.
            return MCPHTTPResult(status: 202)
        }
        let params: [String: Any]
        if let raw = request["params"] {
            guard let object = raw as? [String: Any] else {
                return errorResponse(id: id, code: -32602, message: "Invalid params: params must be an object")
            }
            params = object
        } else {
            params = [:]
        }

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? latestVersion
            let negotiated = supportedVersions.contains(requested) ? requested : latestVersion
            return result(id: id, [
                "protocolVersion": negotiated,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "MacSteamTool", "title": "MacSteamTool", "version": context.version],
                "instructions": "MacSteamTool exposes read-only Steam library and compatibility diagnostics. "
                    + (context.allowWrites ? "Write tools are enabled." : "Write tools are disabled."),
            ])
        case "ping":
            return result(id: id, [:])
        case "tools/list":
            return result(id: id, ["tools": MCPTools.definitions(allowWrites: context.allowWrites)])
        case "tools/call":
            guard let name = params["name"] as? String, !name.isEmpty else {
                return errorResponse(id: id, code: -32602, message: "Invalid params: tool name is required")
            }
            let arguments: [String: Any]
            if let raw = params["arguments"] {
                guard let object = raw as? [String: Any] else {
                    return errorResponse(id: id, code: -32602, message: "Invalid params: arguments must be an object")
                }
                arguments = object
            } else {
                arguments = [:]
            }
            let known = MCPTools.definitions(allowWrites: context.allowWrites).compactMap { $0["name"] as? String }
            guard known.contains(name) else {
                return errorResponse(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            do {
                let text = try MCPTools.call(name: name, arguments: arguments, context: context)
                return result(id: id, ["content": [["type": "text", "text": text]], "isError": false])
            } catch {
                return result(id: id, ["content": [["type": "text", "text": "Error: \(error.localizedDescription)"]], "isError": true])
            }
        default:
            return errorResponse(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    public static func versionAllowed(_ value: String) -> Bool {
        supportedVersions.contains(value)
    }

    private static func result(id: Any, _ value: Any) -> MCPHTTPResult {
        response(["jsonrpc": "2.0", "id": id, "result": value])
    }

    private static func errorResponse(id: Any, code: Int, message: String, status: Int = 200) -> MCPHTTPResult {
        response(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]], status: status)
    }

    private static func response(_ object: [String: Any], status: Int = 200) -> MCPHTTPResult {
        do {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            return MCPHTTPResult(status: status, body: data)
        } catch {
            let fallback = Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#.utf8)
            return MCPHTTPResult(status: 500, body: fallback)
        }
    }
}
