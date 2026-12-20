import Foundation

public struct LibraryContentBulkItem: Identifiable, Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case ready
        case current
        case skipped
    }

    public let appID: Int
    public let name: String
    public let status: Status
    /// Required base-game depots that would be added. Empty for current and skipped games.
    public let missingDepotIDs: [Int]
    public let reason: String
    public let scope: String

    public var id: Int { appID }
}

public struct LibraryContentBulkUpdate: Identifiable, Equatable, Sendable {
    public let appID: Int
    public let name: String
    public let addedDepotIDs: [Int]

    public var id: Int { appID }
}

public struct LibraryContentBulkResult: Sendable {
    public let repaired: [LibraryContentBulkUpdate]
    public let skipped: [LibraryContentBulkItem]
    public let currentCount: Int
    public let backup: BackupRecord?
}

public struct LibraryContentBulkPreview: Sendable {
    public let items: [LibraryContentBulkItem]

    public var ready: [LibraryContentBulkItem] { items.filter { $0.status == .ready } }
    public var current: [LibraryContentBulkItem] { items.filter { $0.status == .current } }
    public var skipped: [LibraryContentBulkItem] { items.filter { $0.status == .skipped } }

    let configHash: String
    let expectedFiles: [URL: String]
    let plans: [LibraryContentBulkPlan]
}

struct LibraryContentBulkPlan: Sendable {
    let appID: Int
    let name: String
    let missingDepotIDs: [Int]
    let selectedKeys: [Int: String]
    let addToConfig: [Int]
    let addToLua: [Int]
    let scope: String
}

/// Checks every enabled managed base game without writing, then applies all safe
/// missing-key additions in one backed-up transaction.
public enum LibraryContentBulkRepair {
    public static func preview(
        paths: AppPaths,
        sourceKeys: [Int: String],
        appInfo: (Int) async throws -> AppInfo,
        progress: (String) async -> Void = { _ in }
    ) async throws -> LibraryContentBulkPreview {
        guard FileStore.fm.fileExists(atPath: paths.config.path) else {
            return LibraryContentBulkPreview(items: [], configHash: "missing", expectedFiles: [:], plans: [])
        }
        let configBytes = try FileStore.read(paths.config)
        guard let configText = String(data: configBytes, encoding: .utf8) else {
            throw AppFailure("macSteam configuration is not UTF-8")
        }
        let config = try MacSteamConfig.parse(configText)
        let configHash = FileStore.hash(configBytes)
        let source = sourceKeys.filter { TextUtil.validKey($0.value) }.mapValues { $0.lowercased() }
        let appIDs = config.topLevel
        guard !appIDs.isEmpty else {
            return LibraryContentBulkPreview(items: [], configHash: configHash,
                                             expectedFiles: [paths.config: configHash], plans: [])
        }

        var items: [LibraryContentBulkItem] = []
        var plans: [LibraryContentBulkPlan] = []
        var expectedFiles: [URL: String] = [paths.config: configHash]

        for (index, appID) in appIDs.enumerated() {
            try Task.checkCancellation()
            let luaURL = paths.lua.appendingPathComponent("\(appID).lua")
            let luaBefore = FileStore.fm.fileExists(atPath: luaURL.path) ? try FileStore.read(luaURL) : nil
            expectedFiles[luaURL] = luaBefore.map(FileStore.hash) ?? "missing"
            var name = config.names[appID].flatMap { $0.isEmpty ? nil : $0 } ?? "App \(appID)"
            await progress("Checking \(name) · \(index + 1)/\(appIDs.count)")

            let context: LibraryInstallContext
            do {
                context = try LibraryInstallContext.read(appID: appID, paths: paths)
            } catch {
                if error is CancellationError { throw error }
                items.append(skipped(appID: appID, name: name, reason: error.localizedDescription))
                continue
            }

            let requirements: LibraryRequirements
            do {
                requirements = try await LibraryRequirements.load(
                    appID, includeDLC: false, context: context, appInfo: appInfo,
                    progress: { message in await progress(message) }
                )
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                items.append(skipped(appID: appID, name: name, reason: "Metadata unavailable: \(error.localizedDescription)"))
                continue
            }
            try Task.checkCancellation()
            if config.names[appID]?.isEmpty != false, let fetched = requirements.apps.first?.name, !fetched.isEmpty {
                name = fetched
            }
            let scope = requirements.notes.first(where: { $0.hasPrefix("Content scope:") }) ?? ""
            guard requirements.issues.isEmpty else {
                items.append(skipped(appID: appID, name: name,
                    reason: "Content metadata unverified: " + requirements.issues.joined(separator: "; "), scope: scope))
                continue
            }
            guard !requirements.depotIDs.isEmpty else {
                items.append(skipped(appID: appID, name: name,
                    reason: "No verified base game content for the selected platform", scope: scope))
                continue
            }

            let luaDocument: LuaDocument?
            do {
                if let luaBefore {
                    guard let luaText = String(data: luaBefore, encoding: .utf8) else {
                        throw AppFailure("Lua is not UTF-8")
                    }
                    let document = try LuaDocument.parse(luaText, suggestedID: appID)
                    guard document.appID == appID else { throw AppFailure("Lua AppID mismatch") }
                    luaDocument = document
                } else {
                    luaDocument = nil
                }
            } catch {
                if error is CancellationError { throw error }
                items.append(skipped(appID: appID, name: name, reason: "Invalid Lua: \(error.localizedDescription)", scope: scope))
                continue
            }

            let luaEntries = Dictionary(grouping: luaDocument?.entries.filter { $0.key != nil } ?? [], by: \.id)
            let configKeys = config.keys[appID] ?? [:]
            var conflicting: Set<Int> = []
            var missing: [Int] = []
            for depot in requirements.depotIDs.sorted() {
                let entries = luaEntries[depot] ?? []
                if entries.count > 1 { conflicting.insert(depot); continue }
                let configKey = configKeys[depot]
                let luaKey = entries.first?.key
                if let configKey, let luaKey, configKey != luaKey { conflicting.insert(depot) }
                if let existing = configKey ?? luaKey, !TextUtil.validKey(existing) { conflicting.insert(depot) }
                if configKey == nil || (luaDocument != nil && luaKey == nil) { missing.append(depot) }
            }
            guard conflicting.isEmpty else {
                let list = conflicting.sorted().map(String.init).joined(separator: ", ")
                items.append(skipped(appID: appID, name: name,
                    reason: "Existing keys conflict for Depot \(list); configuration unchanged", scope: scope))
                continue
            }
            guard !missing.isEmpty else {
                items.append(LibraryContentBulkItem(
                    appID: appID, name: name, status: .current, missingDepotIDs: [], reason: "", scope: scope))
                continue
            }

            var selected: [Int: String] = [:]
            var addToConfig: [Int] = []
            var addToLua: [Int] = []
            var disagreeing: [Int] = []
            var unavailable: [Int] = []
            for depot in missing.sorted() {
                let configKey = configKeys[depot]
                let luaKey = luaEntries[depot]?.first?.key
                let candidates = [configKey, luaKey, source[depot]].compactMap { $0 }.map { $0.lowercased() }
                guard let key = candidates.first else {
                    unavailable.append(depot)
                    continue
                }
                guard candidates.allSatisfy({ $0 == key }) else {
                    disagreeing.append(depot)
                    continue
                }
                guard TextUtil.validKey(key) else {
                    unavailable.append(depot)
                    continue
                }
                selected[depot] = key
                if configKey == nil { addToConfig.append(depot) }
                if luaDocument != nil && luaKey == nil { addToLua.append(depot) }
            }
            guard disagreeing.isEmpty else {
                let list = disagreeing.sorted().map(String.init).joined(separator: ", ")
                items.append(skipped(appID: appID, name: name,
                    reason: "Depot key sources disagree for Depot \(list); configuration unchanged", scope: scope))
                continue
            }
            guard unavailable.isEmpty else {
                let list = unavailable.sorted().map(String.init).joined(separator: ", ")
                items.append(skipped(appID: appID, name: name,
                    reason: "Depot keys unavailable for \(list) in the local key cache", scope: scope))
                continue
            }

            let missingSorted = missing.sorted()
            plans.append(LibraryContentBulkPlan(
                appID: appID, name: name, missingDepotIDs: missingSorted,
                selectedKeys: selected, addToConfig: addToConfig.sorted(),
                addToLua: addToLua.sorted(), scope: scope))
            items.append(LibraryContentBulkItem(
                appID: appID, name: name, status: .ready, missingDepotIDs: missingSorted, reason: "", scope: scope))
        }

        return LibraryContentBulkPreview(items: items, configHash: configHash,
                                         expectedFiles: expectedFiles, plans: plans)
    }

    public static func apply(_ preview: LibraryContentBulkPreview, paths: AppPaths) throws -> LibraryContentBulkResult {
        let skipped = preview.skipped
        let currentCount = preview.current.count
        guard !preview.plans.isEmpty else {
            return LibraryContentBulkResult(repaired: [], skipped: skipped,
                                            currentCount: currentCount, backup: nil)
        }

        for (url, expected) in preview.expectedFiles {
            let actual = FileStore.fm.fileExists(atPath: url.path) ? FileStore.hash(try FileStore.read(url)) : "missing"
            guard actual == expected else {
                throw AppFailure("Library files changed since preview; generate a new preview and retry")
            }
        }

        let configBytes = try FileStore.read(paths.config)
        guard FileStore.hash(configBytes) == preview.configHash else {
            throw AppFailure("Library files changed since preview; generate a new preview and retry")
        }
        guard let configText = String(data: configBytes, encoding: .utf8) else {
            throw AppFailure("macSteam configuration is not UTF-8")
        }
        var config = try MacSteamConfig.parse(configText)
        var configMutated = false
        var changes: [(URL, Data?)] = []
        var updates: [LibraryContentBulkUpdate] = []

        for plan in preview.plans.sorted(by: { $0.appID < $1.appID }) {
            guard config.topLevel.contains(plan.appID) else {
                throw AppFailure("Library files changed since preview; generate a new preview and retry")
            }
            for depot in plan.addToConfig {
                guard let key = plan.selectedKeys[depot] else {
                    throw AppFailure("Missing planned key for Depot \(depot); generate a new preview and retry")
                }
                guard config.keys[plan.appID]?[depot] == nil else {
                    throw AppFailure("Library files changed since preview; generate a new preview and retry")
                }
                config.keys[plan.appID, default: [:]][depot] = key
                configMutated = true
            }

            if !plan.addToLua.isEmpty {
                let luaURL = paths.lua.appendingPathComponent("\(plan.appID).lua")
                let luaBytes = try FileStore.read(luaURL)
                guard let luaText = String(data: luaBytes, encoding: .utf8) else {
                    throw AppFailure("Lua is not UTF-8")
                }
                var document = try LuaDocument.parse(luaText, suggestedID: plan.appID)
                guard document.appID == plan.appID else { throw AppFailure("Lua AppID mismatch") }
                let keyedEntries = Dictionary(grouping: document.entries.filter { $0.key != nil }, by: \.id)
                var additions: [(Int, String)] = []
                for depot in plan.addToLua {
                    guard (keyedEntries[depot] ?? []).isEmpty else {
                        throw AppFailure("Library files changed since preview; generate a new preview and retry")
                    }
                    guard let key = plan.selectedKeys[depot] else {
                        throw AppFailure("Missing planned key for Depot \(depot); generate a new preview and retry")
                    }
                    additions.append((depot, key))
                }
                let lines = document.raw.components(separatedBy: "\n")
                guard let index = lines.firstIndex(where: {
                    !TextUtil.matches("(?i)^\\s*addappid\\s*\\(\\s*\(plan.appID)\\s*(?:,|\\))", $0).isEmpty
                }) else {
                    throw AppFailure("Main game declaration not found in Lua for AppID \(plan.appID)")
                }
                let cr = lines[index].hasSuffix("\r") ? "\r" : ""
                let inserted = additions.sorted { $0.0 < $1.0 }
                    .map { "addappid(\($0.0), 1, \"\($0.1)\")" + cr }
                var updated = lines
                updated.insert(contentsOf: inserted, at: index + 1)
                document = try LuaDocument.parse(updated.joined(separator: "\n"), suggestedID: plan.appID)
                let after = Data(document.raw.utf8)
                if after != luaBytes { changes.append((luaURL, after)) }
            }

            updates.append(LibraryContentBulkUpdate(
                appID: plan.appID, name: plan.name, addedDepotIDs: plan.missingDepotIDs))
        }

        if configMutated {
            let newConfig = Data(config.serialized().utf8)
            if newConfig != configBytes { changes.insert((paths.config, newConfig), at: 0) }
        }
        guard !changes.isEmpty else {
            return LibraryContentBulkResult(repaired: [], skipped: skipped,
                                            currentCount: currentCount, backup: nil)
        }

        let backup = try FileTransaction(backupRoot: paths.backups).apply(
            changes,
            reason: "Repair game content keys · \(preview.plans.count) games",
            expectations: preview.expectedFiles
        )
        return LibraryContentBulkResult(repaired: updates, skipped: skipped,
                                        currentCount: currentCount, backup: backup)
    }

    private static func skipped(appID: Int, name: String, reason: String, scope: String = "") -> LibraryContentBulkItem {
        LibraryContentBulkItem(appID: appID, name: name, status: .skipped,
                               missingDepotIDs: [], reason: reason, scope: scope)
    }
}
