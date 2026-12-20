import Foundation
import CoreFoundation

/// Read-only library diagnostics exposed over MCP. The optional write tool is
/// only advertised when the user explicitly enables it in Settings.
public enum MCPTools {
    public struct Context: Sendable {
        public var paths: AppPaths
        public var allowWrites: Bool
        public var version: String
        public init(paths: AppPaths, allowWrites: Bool = false, version: String = "unknown") {
            self.paths = paths
            self.allowWrites = allowWrites
            self.version = version
        }
    }

    static let readAnnotations: [String: Any] = [
        "readOnlyHint": true, "destructiveHint": false, "openWorldHint": false,
    ]

    static let readTools: [[String: Any]] = [
        tool("get_status", "Get MacSteamTool status",
             "Report Steam, macSteam, notproton, compatibility and library health.",
             annotations: readAnnotations),
        tool("list_games", "List games",
             "List library games with enabled, installed, depot and warning state.",
             properties: [
                "query": ["type": "string", "description": "Optional name or AppID search."],
                "filter": ["type": "string", "enum": ["all", "enabled", "installed", "warnings"],
                           "description": "Optional result filter."],
             ],
             annotations: readAnnotations),
        tool("get_game", "Get game details",
             "Return full library, install, depot count and configuration details for one AppID.",
             properties: ["appID": ["type": "integer", "minimum": 1]],
             required: ["appID"],
             annotations: readAnnotations),
        tool("diagnose_game", "Diagnose game startup",
             "Inspect install completeness, prefix, depots and the latest bounded Player.log startup report.",
             properties: ["appID": ["type": "integer", "minimum": 1]],
             required: ["appID"],
             annotations: readAnnotations),
        tool("storage_report", "Report storage usage",
             "Measure caches, runtimes, backups and prefixes, including removable bytes.",
             annotations: readAnnotations),
        tool("list_backups", "List backups",
             "List recent configuration and library recovery points without exposing file contents.",
             properties: ["limit": ["type": "integer", "minimum": 1, "maximum": 100]],
             annotations: readAnnotations),
    ]

    static let writeTools: [[String: Any]] = [
        tool("set_game_enabled", "Enable or disable a game",
             "Enable or disable a managed game in macSteam. Creates a backup before writing.",
             properties: [
                "appID": ["type": "integer", "minimum": 1],
                "enabled": ["type": "boolean"],
             ],
             required: ["appID", "enabled"],
             annotations: ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": false]),
    ]

    public static func definitions(allowWrites: Bool) -> [[String: Any]] {
        allowWrites ? readTools + writeTools : readTools
    }

    public static func call(name: String, arguments: [String: Any], context: Context) throws -> String {
        switch name {
        case "get_status":
            return try json(status(context))
        case "list_games":
            return try json(listGames(arguments, context: context))
        case "get_game":
            return try json(try gameDetails(arguments, context: context))
        case "diagnose_game":
            return try json(try diagnose(arguments, context: context))
        case "storage_report":
            return try json(storage(context))
        case "list_backups":
            return try json(try backups(arguments, context: context))
        case "set_game_enabled":
            guard context.allowWrites else { throw AppFailure("Write tools are disabled. Enable them in MacSteamTool Settings.") }
            return try json(try setEnabled(arguments, context: context))
        default:
            throw AppFailure("Unknown tool: \(name)")
        }
    }

    private static func tool(_ name: String, _ title: String, _ description: String,
                             properties: [String: Any] = [:], required: [String] = [],
                             annotations: [String: Any] = [:]) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties,
                                     "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        var result: [String: Any] = ["name": name, "title": title, "description": description,
                                     "inputSchema": schema]
        if !annotations.isEmpty { result["annotations"] = annotations }
        return result
    }

    private static func json(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    private static func string(_ arguments: [String: Any], _ key: String) -> String? {
        guard let value = arguments[key] as? String else { return nil }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func integer(_ arguments: [String: Any], _ key: String) throws -> Int? {
        guard let raw = arguments[key] else { return nil }
        if let text = raw as? String {
            guard let number = Int(text) else { throw AppFailure("Argument \(key) must be an integer") }
            return number
        }
        guard let number = raw as? NSNumber, !isJSONBoolean(raw) else {
            throw AppFailure("Argument \(key) must be an integer")
        }
        var decimal = number.decimalValue
        var rounded = Decimal()
        NSDecimalRound(&rounded, &decimal, 0, .plain)
        guard rounded == decimal, decimal >= Decimal(Int.min), decimal <= Decimal(Int.max) else {
            throw AppFailure("Argument \(key) must be an integer")
        }
        return NSDecimalNumber(decimal: decimal).intValue
    }

    private static func boolean(_ arguments: [String: Any], _ key: String) throws -> Bool? {
        guard let raw = arguments[key] else { return nil }
        if let number = raw as? NSNumber, isJSONBoolean(number) { return number.boolValue }
        if let text = raw as? String {
            if text.lowercased() == "true" { return true }
            if text.lowercased() == "false" { return false }
        }
        throw AppFailure("Argument \(key) must be a boolean")
    }

    private static func isJSONBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func appID(_ arguments: [String: Any]) throws -> Int {
        guard let id = try integer(arguments, "appID"), id > 0 else {
            throw AppFailure("Argument appID is required and must be a positive integer")
        }
        return id
    }

    private static func games(_ context: Context) throws -> [Game] {
        try SteamLibrary.games(context.paths)
    }

    private static func status(_ context: Context) -> [String: Any] {
        let runtime = RuntimeStatus.read(context.paths)
        let library = (try? games(context)) ?? []
        return [
            "serverVersion": context.version,
            "steamInstalled": runtime.steamInstalled,
            "steamBuild": runtime.build,
            "steamRunning": SteamProcesses.isRunning,
            "macSteamVersion": runtime.macSteamVersion,
            "notProtonVersion": runtime.notProtonVersion,
            "configExists": runtime.configExists,
            "injectedLibraries": runtime.injectedLibraries,
            "missingLibraries": runtime.missingLibraries,
            "bothInjected": runtime.bothInjected,
            "macSteamLoaded": runtime.macSteamLoaded,
            "notProtonLoaded": runtime.notProtonLoaded,
            "manifestPinsLoaded": runtime.manifestPinsLoaded,
            "runtimeWarnings": runtime.runtimeWarnings,
            "prefixCount": runtime.prefixCount,
            "gameCount": library.count,
            "enabledGameCount": library.filter(\.enabled).count,
            "installedGameCount": library.filter { $0.installed != nil }.count,
            "warningGameCount": library.filter { !$0.warnings.isEmpty }.count,
            "writeToolsEnabled": context.allowWrites,
        ]
    }

    private static func summary(_ game: Game) -> [String: Any] {
        var result: [String: Any] = [
            "appID": game.id,
            "name": game.name,
            "enabled": game.enabled,
            "installed": game.installed != nil,
            "source": game.source,
            "depotCount": game.depotCount,
            "dlcIDs": game.dlcIDs,
            "warnings": game.warnings,
        ]
        if let installed = game.installed {
            result["buildID"] = installed.buildID
            result["installPath"] = installed.folder.path
            result["installedBytes"] = installed.bytes
        }
        return result
    }

    private static func full(_ game: Game, context: Context) -> [String: Any] {
        var result = summary(game)
        result["luaPath"] = game.luaURL?.path ?? NSNull()
        let config = try? MacSteamConfig.parse(FileStore.text(context.paths.config))
        result["inConfig"] = config?.topLevel.contains(game.id) ?? false
        result["configuredDepotCount"] = config?.keys[game.id]?.count ?? 0
        if let installed = game.installed {
            result["installation"] = [
                "library": installed.library.path,
                "folder": installed.folder.path,
                "buildID": installed.buildID,
                "bytes": installed.bytes,
                "depots": Dictionary(uniqueKeysWithValues: installed.depots.map { (String($0.key), $0.value) }),
                "prefix": installed.prefix?.path ?? NSNull(),
            ]
        }
        return result
    }

    private static func listGames(_ arguments: [String: Any], context: Context) throws -> [String: Any] {
        let filter = string(arguments, "filter") ?? "all"
        guard ["all", "enabled", "installed", "warnings"].contains(filter) else {
            throw AppFailure("Argument filter must be all, enabled, installed or warnings")
        }
        let query = (string(arguments, "query") ?? "").lowercased()
        let result = try games(context).filter { game in
            guard query.isEmpty || game.name.lowercased().contains(query) || String(game.id).contains(query) else { return false }
            switch filter {
            case "enabled": return game.enabled
            case "installed": return game.installed != nil
            case "warnings": return !game.warnings.isEmpty
            default: return true
            }
        }
        return ["count": result.count, "games": result.map(summary)]
    }

    private static func gameDetails(_ arguments: [String: Any], context: Context) throws -> [String: Any] {
        let id = try appID(arguments)
        guard let game = try games(context).first(where: { $0.id == id }) else {
            throw AppFailure("AppID \(id) is not in the MacSteamTool library")
        }
        return full(game, context: context)
    }

    private static func diagnose(_ arguments: [String: Any], context: Context) throws -> [String: Any] {
        let id = try appID(arguments)
        guard let game = try games(context).first(where: { $0.id == id }) else {
            throw AppFailure("AppID \(id) is not in the MacSteamTool library")
        }
        var result = full(game, context: context)
        guard let installed = game.installed else {
            result["diagnosis"] = "not installed in any Steam library"
            result["startupStatus"] = "unavailable"
            return result
        }
        let report = GameStartupDiagnostics.inspect(installed)
        var startup: [String: Any] = [
            "status": report.status.rawValue,
            "observations": report.observations,
            "log": report.log?.path ?? NSNull(),
            "modifiedAt": report.modifiedAt.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
        ]
        startup["installFolderExists"] = FileStore.fm.fileExists(atPath: installed.folder.path)
        startup["prefixExists"] = installed.prefix != nil
        startup["installedDepotCount"] = installed.depots.count
        result["startup"] = startup
        result["diagnosis"] = report.status == .unavailable
            ? "No bounded startup log was found for the installed game."
            : "Startup status: \(report.status.rawValue)"
        return result
    }

    private static func storage(_ context: Context) -> [String: Any] {
        let report = StorageReport.scan(paths: context.paths)
        return [
            "totalBytes": report.totalBytes,
            "removableBytes": report.removableBytes,
            "categories": report.categories.map { category in
                [
                    "id": category.id.rawValue,
                    "bytes": category.bytes,
                    "removableBytes": category.removableBytes,
                    "items": category.items.map { item in
                        [
                            "id": item.id,
                            "kind": item.kind.rawValue,
                            "name": item.name,
                            "detail": item.detail,
                            "path": item.path.path,
                            "bytes": item.bytes,
                            "files": item.files,
                            "removable": item.removable,
                            "active": item.active,
                            "backupCount": item.backupCount ?? NSNull(),
                        ] as [String: Any]
                    },
                ] as [String: Any]
            },
        ]
    }

    private static func backups(_ arguments: [String: Any], context: Context) throws -> [String: Any] {
        let limit = min(max(try integer(arguments, "limit") ?? 20, 1), 100)
        let records = FileTransaction(backupRoot: context.paths.backups).records()
        return [
            "count": min(records.count, limit),
            "total": records.count,
            "backups": records.prefix(limit).map { record in
                [
                    "id": record.id,
                    "date": ISO8601DateFormatter().string(from: record.date),
                    "reason": record.reason,
                    "fileCount": record.files.count,
                    "libraryAppIDs": record.libraryAppIDs ?? [],
                ] as [String: Any]
            },
        ]
    }

    private static func setEnabled(_ arguments: [String: Any], context: Context) throws -> [String: Any] {
        let id = try appID(arguments)
        guard let enabled = try boolean(arguments, "enabled") else {
            throw AppFailure("Argument enabled is required")
        }
        guard let game = try games(context).first(where: { $0.id == id }), game.source != "Steam" else {
            throw AppFailure("AppID \(id) is not a managed MacSteamTool game")
        }
        let changed = game.enabled != enabled
        if changed {
            try LibraryService(paths: context.paths).setEnabled(game, enabled: enabled)
        }
        let updated = try games(context).first { $0.id == id }
        return [
            "appID": id,
            "name": game.name,
            "enabled": updated?.enabled ?? enabled,
            "changed": changed,
            "restartSteamRecommended": changed,
        ]
    }
}
