import Foundation
import Testing
@testable import MacSteamToolCore

@Suite(.serialized) struct MCPTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("MCPTests-\(UUID().uuidString)")
    let key = String(repeating: "cd", count: 32)

    struct Fixture {
        let root: URL
        let paths: AppPaths
        let key: String
        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    func fixture() throws -> Fixture {
        let paths = AppPaths(home: root)
        var config = MacSteamConfig()
        config.apps = [480]
        config.names[480] = "Spacewar"
        config.keys[480] = [481: key]
        try FileStore.write(Data(config.serialized().utf8), to: paths.config)
        try FileStore.write(Data("addappid(480)\naddappid(481,1,\"\(key)\")\n".utf8),
                            to: paths.lua.appendingPathComponent("480.lua"))
        let acf = """
        "AppState"
        {
            "appid"    "480"
            "name"    "Spacewar"
            "installdir"    "Spacewar"
            "buildid"    "12345"
            "SizeOnDisk"    "2048"
            "InstalledDepots"
            {
                "481"
                {
                    "manifest"    "999"
                }
            }
        }
        """
        try FileStore.write(Data(acf.utf8), to: paths.steam.appendingPathComponent("steamapps/appmanifest_480.acf"))
        let folder = paths.steam.appendingPathComponent("steamapps/common/Spacewar")
        try FileStore.mkdir(folder)
        try FileStore.write(Data("game".utf8), to: folder.appendingPathComponent("Spacewar.app/Contents/Resources/Data/app.info"))
        return Fixture(root: root, paths: paths, key: key)
    }

    func json(_ data: Data?) -> [String: Any] {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    func rpc(_ method: String, id: Int = 1, params: [String: Any] = [:], context: MCPTools.Context) throws -> Data {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let body = try JSONSerialization.data(withJSONObject: request)
        let result = MCPProtocol.handle(body, context: context)
        #expect(result.status == 200)
        return result.body ?? Data()
    }

    func toolText(_ response: Data) throws -> String {
        let result = json(response)["result"] as? [String: Any] ?? [:]
        let content = result["content"] as? [[String: Any]] ?? []
        return content.first?["text"] as? String ?? ""
    }

    @Test func protocolNegotiatesAndExposesReadOnlyTools() throws {
        let fixture = try fixture()
        defer { fixture.cleanup() }
        let context = MCPTools.Context(paths: fixture.paths, allowWrites: false, version: "1.2.3")

        let initialize = json(try rpc("initialize", params: ["protocolVersion": "2025-06-18",
                                                           "capabilities": [:],
                                                           "clientInfo": ["name": "test", "version": "1"]], context: context))
        let initResult = initialize["result"] as? [String: Any] ?? [:]
        #expect(initResult["protocolVersion"] as? String == "2025-06-18")
        #expect((initResult["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect((initResult["serverInfo"] as? [String: Any])?["version"] as? String == "1.2.3")

        let unknownVersion = json(try rpc("initialize", params: ["protocolVersion": "1999-01-01"], context: context))
        #expect((unknownVersion["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-11-25")

        let list = json(try rpc("tools/list", context: context))
        let names = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        #expect(Set(names) == ["get_status", "list_games", "get_game", "diagnose_game", "storage_report", "list_backups"])
        #expect(!names.contains("set_game_enabled"))

        let gamesResponse = try rpc("tools/call", params: ["name": "list_games", "arguments": ["filter": "installed"]], context: context)
        let gamesText = try toolText(gamesResponse)
        #expect(!gamesText.contains(fixture.key))
        let games = json(Data(gamesText.utf8))["games"] as? [[String: Any]] ?? []
        #expect(games.count == 1)
        #expect(games.first?["appID"] as? Int == 480)
        #expect(games.first?["installed"] as? Bool == true)
        #expect(games.first?["enabled"] as? Bool == true)

        let gameText = try toolText(try rpc("tools/call", params: ["name": "get_game", "arguments": ["appID": 480]], context: context))
        let game = json(Data(gameText.utf8))
        #expect(game["name"] as? String == "Spacewar")
        #expect((game["installation"] as? [String: Any])?["buildID"] as? String == "12345")
        #expect(!gameText.contains(fixture.key))

        let diagnose = json(Data(try toolText(try rpc("tools/call", params: ["name": "diagnose_game", "arguments": ["appID": 480]], context: context)).utf8))
        #expect((diagnose["startup"] as? [String: Any])?["prefixExists"] as? Bool == false)
        #expect((diagnose["startup"] as? [String: Any])?["status"] as? String == "unavailable")

        let statusText = try toolText(try rpc("tools/call", params: ["name": "get_status"], context: context))
        let status = json(Data(statusText.utf8))
        #expect(status["gameCount"] as? Int == 1)
        #expect(status["enabledGameCount"] as? Int == 1)
        #expect(status["writeToolsEnabled"] as? Bool == false)

        let storage = json(Data(try toolText(try rpc("tools/call", params: ["name": "storage_report"], context: context)).utf8))
        #expect((storage["categories"] as? [[String: Any]])?.count == 4)
        let backups = json(Data(try toolText(try rpc("tools/call", params: ["name": "list_backups"], context: context)).utf8))
        #expect(backups["total"] as? Int == 0)

        let unknown = json(try rpc("tools/call", params: ["name": "set_game_enabled", "arguments": ["appID": 480, "enabled": false]], context: context))
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32602)

        let notification = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        let notificationResult = MCPProtocol.handle(notification, context: context)
        #expect(notificationResult.status == 202)
        #expect(notificationResult.body == nil)

        let invalid = MCPProtocol.handle(Data("{".utf8), context: context)
        #expect(invalid.status == 400)
        #expect((json(invalid.body)["error"] as? [String: Any])?["code"] as? Int == -32700)
    }

    @Test func writeToolRequiresOptInAndBacksUp() throws {
        let fixture = try fixture()
        defer { fixture.cleanup() }
        let readContext = MCPTools.Context(paths: fixture.paths, allowWrites: false, version: "1")
        #expect(throws: (any Error).self) {
            _ = try MCPTools.call(name: "set_game_enabled", arguments: ["appID": 480, "enabled": false], context: readContext)
        }

        let writeContext = MCPTools.Context(paths: fixture.paths, allowWrites: true, version: "1")
        let list = json(try rpc("tools/list", context: writeContext))
        let names = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        #expect(names.contains("set_game_enabled"))

        let disabledResponse = try rpc("tools/call", params: [
            "name": "set_game_enabled",
            "arguments": ["appID": 480, "enabled": false],
        ], context: writeContext)
        #expect(((json(disabledResponse)["result"] as? [String: Any])?["isError"] as? Bool) == false)
        let disabled = json(Data(try toolText(disabledResponse).utf8))
        #expect(disabled["changed"] as? Bool == true)
        #expect(disabled["enabled"] as? Bool == false)
        #expect(!FileStore.fm.fileExists(atPath: fixture.paths.lua.appendingPathComponent("480.lua").path))
        #expect(FileStore.fm.fileExists(atPath: fixture.paths.disabled.appendingPathComponent("480.lua").path))
        #expect(FileTransaction(backupRoot: fixture.paths.backups).records().count == 1)

        let config = try MacSteamConfig.parse(FileStore.text(fixture.paths.config))
        #expect(!config.topLevel.contains(480))

        let enabledResponse = try rpc("tools/call", params: [
            "name": "set_game_enabled",
            "arguments": ["appID": 480, "enabled": true],
        ], context: writeContext)
        let enabled = json(Data(try toolText(enabledResponse).utf8))
        #expect(enabled["enabled"] as? Bool == true)
        #expect(try MacSteamConfig.parse(FileStore.text(fixture.paths.config)).topLevel.contains(480))
        #expect(FileStore.fm.fileExists(atPath: fixture.paths.lua.appendingPathComponent("480.lua").path))
    }

    @Test func preferencesReadOldSettingsWithoutMCPFields() throws {
        let encoded = try JSONEncoder().encode(Preferences())
        var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for key in ["mcpEnabled", "mcpPort", "mcpAllowWrites"] { object.removeValue(forKey: key) }
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let preferences = try JSONDecoder().decode(Preferences.self, from: legacy)
        #expect(preferences.mcpEnabled == nil)
        #expect(preferences.mcpPort == nil)
        #expect(preferences.mcpAllowWrites == nil)
        #expect(Preferences.defaultMCPPort == 48765)
    }

    @Test func tokenStoreUsesOwnerOnlyPermissionsAndRotates() throws {
        let fixture = try fixture()
        defer { fixture.cleanup() }
        let path = MCPTokenStore.path(fixture.paths)
        let first = try MCPTokenStore.loadOrCreate(paths: fixture.paths)
        #expect(MCPTokenStore.valid(first))
        #expect(try MCPTokenStore.loadOrCreate(paths: fixture.paths) == first)
        let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let rotated = try MCPTokenStore.rotate(paths: fixture.paths)
        #expect(rotated != first)
        #expect(try MCPTokenStore.loadOrCreate(paths: fixture.paths) == rotated)

        try FileStore.write(Data("short".utf8), to: path)
        let regenerated = try MCPTokenStore.loadOrCreate(paths: fixture.paths)
        #expect(regenerated != "short")
        #expect(MCPTokenStore.valid(regenerated))
    }

    @Test func httpTransportAuthenticatesValidatesAndRestarts() async throws {
        let fixture = try fixture()
        defer { fixture.cleanup() }
        let token = MCPTokenStore.generate()
        let context = MCPTools.Context(paths: fixture.paths, allowWrites: false, version: "1")
        let server = MCPServer(context: context, port: 0, token: token)
        let port = try server.start()
        defer { server.stop() }
        #expect(port > 0)
        let url = URL(string: "http://127.0.0.1:\(port)/mcp")!

        func request(_ method: String = "POST", headers: [String: String] = [:], body: [String: Any]? = nil) async throws -> (Int, Data) {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = 5
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }

        let initialize: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-11-25", "capabilities": [:],
                       "clientInfo": ["name": "test", "version": "1"]],
        ]
        let goodHeaders = [
            "Authorization": "Bearer \(token)",
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        ]

        let (missingStatus, _) = try await request(headers: ["Content-Type": "application/json"], body: initialize)
        #expect(missingStatus == 401)
        let (badTokenStatus, _) = try await request(headers: [
            "Authorization": "Bearer wrong", "Content-Type": "application/json",
        ], body: initialize)
        #expect(badTokenStatus == 401)
        let (badOriginStatus, _) = try await request(headers: goodHeaders.merging(["Origin": "https://evil.example"]) { $1 }, body: initialize)
        #expect(badOriginStatus == 403)
        let (getStatus, _) = try await request("GET", headers: ["Authorization": "Bearer \(token)"])
        #expect(getStatus == 405)

        let (initStatus, initData) = try await request(headers: goodHeaders, body: initialize)
        #expect(initStatus == 200)
        #expect((json(initData)["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-11-25")

        let (listStatus, listData) = try await request(headers: goodHeaders, body: [
            "jsonrpc": "2.0", "id": 2, "method": "tools/list",
        ])
        #expect(listStatus == 200)
        #expect(((json(listData)["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.count == 6)

        let notification: [String: Any] = ["jsonrpc": "2.0", "method": "notifications/initialized"]
        let (notificationStatus, notificationData) = try await request(headers: goodHeaders, body: notification)
        #expect(notificationStatus == 202)
        #expect(notificationData.isEmpty)

        let (badVersionStatus, _) = try await request(headers: goodHeaders.merging(["MCP-Protocol-Version": "1999-01-01"]) { $1 }, body: initialize)
        #expect(badVersionStatus == 400)

        let (_, errorData) = try await request(headers: goodHeaders, body: [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "unknown"],
        ])
        #expect((json(errorData)["error"] as? [String: Any])?["code"] as? Int == -32602)

        server.stop()
        let restarted = MCPServer(context: context, port: Int(port), token: token)
        let rebound = try restarted.start()
        #expect(rebound == port)
        restarted.stop()
    }

    @Test func agentSetupPromptIncludesConnectionAndBuiltInSystemPrompt() throws {
        let endpoint = "http://127.0.0.1:48765/mcp"
        let token = key
        let readOnly = MCPAgentSetup.prompt(endpoint: endpoint, token: token, allowWrites: false)
        #expect(readOnly.contains("URL: \(endpoint)"))
        #expect(readOnly.contains("Authorization: Bearer \(token)"))
        #expect(readOnly.contains(MCPAgentSetup.systemPrompt(allowWrites: false)))
        #expect(readOnly.contains("get_status"))
        #expect(readOnly.contains("Write tools are disabled"))
        #expect(!MCPAgentSetup.systemPrompt(allowWrites: false).contains("set_game_enabled"))

        let writableSystemPrompt = MCPAgentSetup.systemPrompt(allowWrites: true)
        #expect(writableSystemPrompt.contains("set_game_enabled"))
        #expect(writableSystemPrompt.contains("explicit user confirmation"))
        #expect(writableSystemPrompt.contains("backup"))
        let writable = MCPAgentSetup.prompt(endpoint: endpoint, token: token, allowWrites: true)
        #expect(writable.contains(writableSystemPrompt))
        #expect(!writable.contains("Write tools are disabled"))

        let configuration = MCPAgentSetup.clientConfiguration(endpoint: endpoint, token: token)
        #expect(readOnly.contains(configuration))
        let object = json(Data(configuration.utf8))
        let server = (object["mcpServers"] as? [String: Any])?["macsteamtool"] as? [String: Any]
        #expect(server?["type"] as? String == "http")
        #expect(server?["url"] as? String == endpoint)
        #expect(((server?["headers"] as? [String: Any])?["Authorization"] as? String) == "Bearer \(token)")
    }

    @Test func rejectsCoercedArgumentsAndInvalidParamsShape() throws {
        let fixture = try fixture()
        defer { fixture.cleanup() }
        let context = MCPTools.Context(paths: fixture.paths, allowWrites: true, version: "1")
        let configBefore = try FileStore.read(fixture.paths.config)

        func toolError(_ name: String, _ arguments: [String: Any]) throws -> String {
            let response = try rpc("tools/call", params: ["name": name, "arguments": arguments], context: context)
            let result = json(response)["result"] as? [String: Any] ?? [:]
            #expect(result["isError"] as? Bool == true)
            return try toolText(response)
        }

        #expect(try toolError("set_game_enabled", ["appID": true, "enabled": false]).contains("appID"))
        #expect(try toolError("set_game_enabled", ["appID": 480.5, "enabled": false]).contains("appID"))
        #expect(try toolError("set_game_enabled", ["appID": 480, "enabled": 1]).contains("boolean"))
        #expect(try toolError("set_game_enabled", ["appID": 480, "enabled": "maybe"]).contains("boolean"))
        #expect(try toolError("list_backups", ["limit": 1.5]).contains("limit"))
        #expect(try toolError("list_backups", ["limit": true]).contains("limit"))
        #expect(try FileStore.read(fixture.paths.config) == configBefore)
        #expect(FileTransaction(backupRoot: fixture.paths.backups).records().isEmpty)

        let stringID = try toolText(try rpc("tools/call", params: [
            "name": "get_game", "arguments": ["appID": "480"],
        ], context: context))
        #expect(json(Data(stringID.utf8))["appID"] as? Int == 480)

        let arrayParams = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 7, "method": "tools/list", "params": [1],
        ])
        let invalid = MCPProtocol.handle(arrayParams, context: context)
        #expect(invalid.status == 200)
        #expect((json(invalid.body)["error"] as? [String: Any])?["code"] as? Int == -32602)

        let nullParams = Data(#"{"jsonrpc":"2.0","id":8,"method":"tools/list","params":null}"#.utf8)
        let invalidNull = MCPProtocol.handle(nullParams, context: context)
        #expect(invalidNull.status == 200)
        #expect((json(invalidNull.body)["error"] as? [String: Any])?["code"] as? Int == -32602)

        let notification = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "method": "tools/list", "params": [1],
        ])
        let notified = MCPProtocol.handle(notification, context: context)
        #expect(notified.status == 202)
        #expect(notified.body == nil)
    }
}
