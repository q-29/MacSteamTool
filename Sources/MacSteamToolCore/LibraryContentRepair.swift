import Foundation

public struct LibraryContentRepairResult: Sendable {
    public var appID: Int
    public var addedDepotIDs: [Int]
    public var backup: BackupRecord?
    public var content: [LibraryContentReport]
    public var scope: String
}

/// Repairs missing depot keys for the selected platform of an already enabled
/// base game. Existing keys, pins, subscriptions and unrelated configuration
/// are preserved; every write is backed up as one transaction.
public enum LibraryContentRepair {
    public static func repair(
        appID: Int,
        paths: AppPaths,
        sourceKeys: [Int: String],
        context: LibraryInstallContext? = nil,
        refreshKeys: (() async throws -> [Int: String])? = nil,
        appInfo: (Int) async throws -> AppInfo
    ) async throws -> LibraryContentRepairResult {
        let configBytes = try FileStore.read(paths.config)
        guard let configText = String(data: configBytes, encoding: .utf8) else {
            throw AppFailure("macSteam configuration is not UTF-8")
        }
        var config = try MacSteamConfig.parse(configText)
        guard config.topLevel.contains(appID) else {
            throw AppFailure("Enable this base game first")
        }
        let context = try context ?? LibraryInstallContext.read(appID: appID, paths: paths)
        let requirements = try await LibraryRequirements.load(appID, includeDLC: false, context: context, appInfo: appInfo)
        guard requirements.issues.isEmpty else {
            throw AppFailure("Content metadata unverified: " + requirements.issues.joined(separator: "; "))
        }
        guard !requirements.depotIDs.isEmpty else {
            throw AppFailure("No verified base game content for the selected platform")
        }

        let luaURL = paths.lua.appendingPathComponent("\(appID).lua")
        let luaBefore = FileStore.fm.fileExists(atPath: luaURL.path) ? try FileStore.read(luaURL) : nil
        let luaDocument = try luaBefore.map { data -> LuaDocument in
            guard let text = String(data: data, encoding: .utf8) else { throw AppFailure("Lua is not UTF-8") }
            let document = try LuaDocument.parse(text, suggestedID: appID)
            guard document.appID == appID else { throw AppFailure("Lua AppID mismatch") }
            return document
        }
        let luaEntries = Dictionary(grouping: luaDocument?.entries.filter { $0.key != nil } ?? [], by: \.id)
        var configKeys = config.keys[appID] ?? [:]
        var source = sourceKeys.filter { TextUtil.validKey($0.value) }
        var refreshed = false

        func missingDepots() throws -> [Int] {
            var conflicting: [Int] = []
            var missing: [Int] = []
            for depot in requirements.depotIDs.sorted() {
                let entries = luaEntries[depot] ?? []
                guard entries.count <= 1 else {
                    throw AppFailure("Conflicting Lua keys for Depot \(depot); configuration unchanged")
                }
                let configKey = configKeys[depot]
                let luaKey = entries.first?.key
                if let configKey, let luaKey, configKey != luaKey {
                    conflicting.append(depot)
                }
                if let existing = configKey ?? luaKey, !TextUtil.validKey(existing) {
                    conflicting.append(depot)
                }
                if configKey == nil || (luaDocument != nil && luaKey == nil) { missing.append(depot) }
            }
            guard conflicting.isEmpty else {
                throw AppFailure("Existing keys conflict for Depot \(Set(conflicting).sorted().map(String.init).joined(separator: ", ")); configuration unchanged")
            }
            return missing
        }

        var missing = try missingDepots()
        if missing.isEmpty {
            return LibraryContentRepairResult(appID: appID, addedDepotIDs: [], backup: nil,
                content: requirements.report(keys: configuredKeys(config: config, appID: appID)),
                scope: requirements.notes.first(where: { $0.hasPrefix("Content scope:") }) ?? "")
        }

        func selectedKeys(_ ids: [Int]) throws -> [Int: String] {
            var result: [Int: String] = [:]
            for depot in ids {
                let luaKey = luaEntries[depot]?.first?.key
                let candidates = [configKeys[depot], luaKey, source[depot]].compactMap { $0 }
                guard let key = candidates.first else { continue }
                guard candidates.allSatisfy({ $0.lowercased() == key.lowercased() }) else {
                    throw AppFailure("Depot \(depot) key sources disagree; configuration unchanged")
                }
                guard TextUtil.validKey(key) else {
                    throw AppFailure("Depot \(depot) key is invalid; configuration unchanged")
                }
                result[depot] = key.lowercased()
            }
            return result
        }

        var selected = try selectedKeys(missing)
        if selected.count < missing.count, let refreshKeys, !refreshed {
            refreshed = true
            if let fresh = try? await refreshKeys() {
                for (id, key) in fresh where TextUtil.validKey(key) { source[id] = key.lowercased() }
                selected = try selectedKeys(missing)
            }
        }
        let unavailable = missing.filter { selected[$0] == nil }
        guard unavailable.isEmpty else {
            throw AppFailure("Depot keys unavailable for \(unavailable.map(String.init).joined(separator: ", ")); refresh the key cache and retry. Configuration unchanged")
        }

        // Re-check after awaiting the optional refresh in case settings changed.
        guard FileStore.fm.fileExists(atPath: paths.config.path),
              try FileStore.read(paths.config) == configBytes else {
            throw AppFailure("Library files changed while repairing; retry")
        }
        if FileStore.fm.fileExists(atPath: luaURL.path) {
            guard try FileStore.read(luaURL) == luaBefore else {
                throw AppFailure("Library files changed while repairing; retry")
            }
        } else if luaBefore != nil {
            throw AppFailure("Library files changed while repairing; retry")
        }
        configKeys = config.keys[appID] ?? [:]
        missing = try missingDepots()
        guard !missing.isEmpty else {
            return LibraryContentRepairResult(appID: appID, addedDepotIDs: [], backup: nil,
                content: requirements.report(keys: configuredKeys(config: config, appID: appID)),
                scope: requirements.notes.first(where: { $0.hasPrefix("Content scope:") }) ?? "")
        }

        var changes: [(URL, Data?)] = []
        var expectations = [paths.config: FileStore.hash(configBytes)]
        for depot in missing {
            if config.keys[appID]?[depot] == nil {
                config.keys[appID, default: [:]][depot] = selected[depot]
            }
        }
        // Existing configurations may already exceed macSteam's group limits in
        // unrelated games; this repair only adds required keys to an existing
        // top-level group and must not block on unrelated configuration.
        let newConfig = Data(config.serialized().utf8)
        if newConfig != configBytes { changes.append((paths.config, newConfig)) }

        if var document = luaDocument, let luaBefore {
            let additions = missing.filter { luaEntries[$0] == nil }.compactMap { depot -> (Int, String)? in
                guard let key = selected[depot] else { return nil }
                return (depot, key)
            }
            if !additions.isEmpty {
                let lines = document.raw.components(separatedBy: "\n")
                guard let index = lines.firstIndex(where: { !TextUtil.matches("(?i)^\\s*addappid\\s*\\(\\s*\(appID)\\s*(?:,|\\))", $0).isEmpty }) else {
                    throw AppFailure("Main game declaration not found in Lua")
                }
                let cr = lines[index].hasSuffix("\r") ? "\r" : ""
                let inserted = additions.sorted { $0.0 < $1.0 }.map { "addappid(\($0.0), 1, \"\($0.1)\")" + cr }
                var updated = lines
                updated.insert(contentsOf: inserted, at: index + 1)
                document = try LuaDocument.parse(updated.joined(separator: "\n"), suggestedID: appID)
                let after = Data(document.raw.utf8)
                expectations[luaURL] = FileStore.hash(luaBefore)
                if after != luaBefore { changes.append((luaURL, after)) }
            }
        }
        guard !changes.isEmpty else {
            return LibraryContentRepairResult(appID: appID, addedDepotIDs: [], backup: nil,
                content: requirements.report(keys: configuredKeys(config: config, appID: appID)),
                scope: requirements.notes.first(where: { $0.hasPrefix("Content scope:") }) ?? "")
        }
        let backup = try FileTransaction(backupRoot: paths.backups).apply(
            changes,
            reason: "Repair game content keys · \(appID)",
            expectations: expectations
        )
        return LibraryContentRepairResult(
            appID: appID,
            addedDepotIDs: missing.sorted(),
            backup: backup,
            content: requirements.report(keys: configuredKeys(config: config, appID: appID)),
            scope: requirements.notes.first(where: { $0.hasPrefix("Content scope:") }) ?? ""
        )
    }

    private static func configuredKeys(config: MacSteamConfig, appID: Int) -> [Int: String] {
        config.keys[appID] ?? [:]
    }
}
