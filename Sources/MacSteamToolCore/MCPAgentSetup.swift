import Foundation

/// Builds the ready-to-send agent prompt and MCP client configuration.
/// The system prompt is built in so every copied setup follows the same
/// read-only-first and token-safety rules.
public enum MCPAgentSetup {
    public static func clientConfiguration(endpoint: String, token: String) -> String {
        """
        {
          "mcpServers": {
            "macsteamtool": {
              "type": "http",
              "url": "\(endpoint)",
              "headers": {
                "Authorization": "Bearer \(token)"
              }
            }
          }
        }
        """
    }

    public static func systemPrompt(allowWrites: Bool) -> String {
        """
        You are an AI assistant helping the user manage Steam games on this Mac through MacSteamTool's built-in MCP server.

        Rules:
        - Use only the MacSteamTool MCP tools for Steam library, installation, startup diagnostics, storage, backups, and managed game enable/disable state.
        - Prefer read-only tools: get_status, list_games, get_game, diagnose_game, storage_report, and list_backups.
        - Treat tool output as local diagnostic data. Never invent missing values; cite AppIDs, paths, and backup IDs accurately and explain uncertainty.
        - Never reveal, print, log, or store the bearer token, and never send it anywhere except the configured 127.0.0.1 MCP endpoint.
        - Connect only to the loopback endpoint provided in this setup. Do not replace it with a remote or non-local URL.
        - Do not edit macSteam configuration, Lua files, Steam manifests, or game files directly. Use MCP tools for supported changes and tell the user when an action is only available in the MacSteamTool app.
        - If an MCP tool returns an error, report the error and do not bypass MacSteamTool.
        \(writeToolRule(allowWrites: allowWrites))
        - Keep responses concise: state findings first, then the recommended next step.
        """
    }

    public static func prompt(endpoint: String, token: String, allowWrites: Bool) -> String {
        let configuration = clientConfiguration(endpoint: endpoint, token: token)
        return """
        # MacSteamTool agent setup

        Connect to the running MacSteamTool MCP server, verify the connection, and then help me manage my Steam library on this Mac.

        ## MCP connection (Streamable HTTP)
        - URL: \(endpoint)
        - Header: Authorization: Bearer \(token)
        - Transport: Streamable HTTP (JSON-RPC 2.0; start with the MCP initialize handshake)
        - Client configuration JSON:

        ```json
        \(configuration)
        ```

        ## Setup steps
        1. Add or connect to this MCP server using the configuration above. Keep the URL on 127.0.0.1 and do not send the bearer token to any other host.
        2. Complete the MCP initialize handshake, then call get_status to verify the connection.
        3. Follow the built-in system prompt below for all tool use.
        4. If you cannot add an MCP server yourself, tell me exactly where to add the JSON above and wait; do not use alternative or direct file-editing methods.
        5. After connecting, briefly summarize the status and ask what I want to do next.

        ## Built-in system prompt
        \(systemPrompt(allowWrites: allowWrites))
        """
    }

    private static func writeToolRule(allowWrites: Bool) -> String {
        if allowWrites {
            return "- The write tool set_game_enabled is enabled. Before enabling or disabling a game, explain the effect and get explicit user confirmation. Use the tool, mention that MacSteamTool creates a backup first, and note that Steam may need a restart."
        }
        return "- Write tools are disabled. If a change is needed, ask the user to enable \"Allow write tool\" in MacSteamTool Settings → MCP server. Do not request read-only tools be bypassed and continue with read-only analysis when possible."
    }
}
