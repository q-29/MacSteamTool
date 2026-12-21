import Foundation

struct LibraryRequirements {
    struct Content { var owner: Int; var depot: Depot }
    var appID: Int
    var context: LibraryInstallContext
    var apps: [AppInfo]
    var requested: [Int]
    var content: [Content]
    var issues: [String]
    var notes: [String]
    var depotIDs: Set<Int> { Set(content.map { $0.depot.id }) }

    static func load(_ id: Int, includeDLC: Bool, context: LibraryInstallContext, excludingDLC: Set<Int> = [], appInfo: (Int) async throws -> AppInfo, progress: (String) async -> Void = { _ in }) async throws -> Self {
        await progress("Fetching main game metadata for AppID \(id)…")
        let main = try await appInfo(id)
        await progress("Main game: \(main.name) · AppID \(id)")
        guard main.id == id else { throw AppFailure("Game metadata mismatch") }
        let excluded = excludingDLC.intersection(main.dlc).subtracting([id])
        var context = context
        if context.platform == .automatic {
            let primary = main.depots.filter {
                $0.dlc == nil && !main.dlc.contains($0.id) && manifest($0, branch: context.branch) != nil &&
                ($0.architecture == nil || $0.architecture == "" || $0.architecture == "all" || $0.architecture == context.architecture)
            }
            let native = primary.contains { matches($0.os, "macos") && (main.platforms.contains("macos") || values($0.os).contains("macos")) }
            let windows = primary.contains { matches($0.os, "windows") && (main.platforms.contains("windows") || values($0.os).contains("windows")) }
            let sharedOnly = main.depots.isEmpty && !(main.sharedDepots ?? []).isEmpty
            if native || (sharedOnly && main.platforms.contains("macos")) { context.platform = .macos }
            else if windows || (sharedOnly && main.platforms.contains("windows")) { context.platform = .windows }
            else { throw AppFailure("No verifiable macOS or Windows content for the selected branch") }
        }
        var result = Self(appID: id, context: context, apps: [main], requested: [id], content: [], issues: [], notes: [])
        if !main.platforms.contains(context.platform.rawValue) &&
            !main.depots.contains(where: { values($0.os).contains(context.platform.rawValue) && manifest($0, branch: context.branch) != nil }) {
            result.issues.append("Selected runtime platform support is unverified")
        }
        var cache: [Int: AppInfo] = [id: main]
        var index = 0
        while index < result.apps.count {
            try Task.checkCancellation()
            let app = result.apps[index]; index += 1
            let all = app.depots + (app.sharedDepots ?? [])
            if all.isEmpty && app.declaresDepots != true && app.appType?.lowercased() != "dlc" {
                result.issues.append("AppID \(app.id) content metadata incomplete")
            }
            for var depot in all where (includeDLC || (depot.dlc == nil && !app.dlc.contains(depot.id))) && !excluded.contains(depot.dlc ?? depot.id) {
                // A known platform mismatch is enough to exclude a shared depot
                // without fetching irrelevant Windows prerequisites on macOS.
                guard matches(depot.os, context.platform.rawValue) else { continue }
                if (app.sharedDepots ?? []).contains(where: { $0.id == depot.id }), depot.sourceApp == nil {
                    result.issues.append("Depot \(depot.id) shared source is unknown")
                    continue
                }
                var source = app
                var visited: Set<Int> = [app.id]
                var resolved = true
                while let sourceID = depot.sourceApp {
                    guard visited.insert(sourceID).inserted else {
                        result.issues.append("Depot \(depot.id) shared source cycle"); resolved = false; break
                    }
                    do {
                        if cache[sourceID] == nil {
                            await progress("Fetching shared source AppID \(sourceID) · Depot \(depot.id)…")
                            let fetched = try await appInfo(sourceID)
                            guard fetched.id == sourceID else { throw AppFailure("Shared source AppID mismatch") }
                            cache[sourceID] = fetched
                        }
                        source = cache[sourceID]!
                        guard let original = (source.depots + (source.sharedDepots ?? [])).first(where: { $0.id == depot.id }) else {
                            // A few shared sources (for example restricted Config apps)
                            // return no depot metadata at all. Accept the manifest that
                            // the requesting app publishes for this depot when present.
                            if source.depots.isEmpty, (source.sharedDepots ?? []).isEmpty, source.declaresDepots != true,
                               let value = manifest(depot, branch: context.branch) {
                                depot.manifest = value
                                result.notes.append("Depot \(depot.id) uses AppID \(app.id) manifest; shared source AppID \(sourceID) has no depot metadata")
                                break
                            }
                            throw AppFailure("Depot missing from shared source")
                        }
                        // The owner stays the requesting app/DLC; mounting
                        // restrictions and manifests come from the source app.
                        let ownerDLC = depot.dlc
                        depot = original
                        depot.dlc = ownerDLC ?? original.dlc
                    } catch {
                        try Task.checkCancellation(); if error is CancellationError { throw error }
                        result.issues.append("Depot \(depot.id) shared content unverified: \(error.localizedDescription)")
                        resolved = false; break
                    }
                }
                guard resolved, matches(depot.os, context.platform.rawValue) else { continue }
                if let arch = depot.architecture, !arch.isEmpty && arch != "all" {
                    if ["32", "64"].contains(arch) { if arch != context.architecture { continue } }
                    else { result.issues.append("Depot \(depot.id) architecture condition unverified") }
                }
                if let language = depot.language, !language.isEmpty && language.lowercased() != "all" {
                    if let selected = context.language { if !matches(language, selected) { continue } }
                    else { result.issues.append("Depot \(depot.id) game content language must be verified") }
                }
                if let value = manifest(depot, branch: context.branch) { depot.manifest = value }
                else if depot.branchManifests?[context.branch] != nil {
                    result.issues.append("Depot \(depot.id) selected branch manifest is invalid")
                }
                else if depot.encryptedBranches?.contains(context.branch) == true {
                    result.issues.append("Depot \(depot.id) selected branch manifest is restricted")
                } else if depot.branchManifests != nil, source.branches?.contains(context.branch) == true {
                    result.notes.append("Depot \(depot.id) has no published content on the selected branch")
                    continue
                } else {
                    result.issues.append("Depot \(depot.id) selected branch content unverified")
                }
                result.content.append(Content(owner: depot.dlc ?? app.id, depot: depot))
            }
            guard includeDLC else { continue }
            for child in app.dlc where !result.requested.contains(child) && !excluded.contains(child) {
                guard result.requested.count < 2048 else { throw AppFailure("Too many DLC entries to verify") }
                result.requested.append(child)
                do {
                    await progress("Fetching DLC AppID \(child)…")
                    let info = try await appInfo(child)
                    await progress("DLC: \(info.name) · AppID \(child)")
                    guard info.id == child else { throw AppFailure("DLC metadata mismatch") }
                    cache[child] = info; result.apps.append(info)
                } catch {
                    try Task.checkCancellation(); if error is CancellationError { throw error }
                    result.issues.append("DLC \(child) could not be verified: \(error.localizedDescription)")
                }
            }
        }
        if !result.content.contains(where: { $0.owner == id && (UInt64($0.depot.manifest) ?? 0) > 0 }) {
            result.issues.append("No verified base game content for the selected platform and branch")
        }
        for child in excluded.sorted() { result.notes.append("Optional DLC \(child) excluded; its additional content will be unavailable") }
        result.notes.insert("Content scope: \(context.platform.rawValue) · \(context.architecture)-bit · \(context.branch)", at: 0)
        return result
    }

    static func values(_ text: String) -> Set<String> {
        Set(text.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }
    static func matches(_ filter: String, _ target: String) -> Bool {
        let list = values(filter)
        return list.isEmpty || list.contains("all") || list.contains(target.lowercased())
    }
    static func manifest(_ depot: Depot, branch: String) -> String? {
        let value = depot.branchManifests?[branch] ?? (branch == "public" ? depot.manifest : nil)
        guard let value, (UInt64(value) ?? 0) > 0 else { return nil }
        return value
    }

    func report(keys: [Int: String], remote: LuaDocument? = nil) -> [LibraryContentReport] {
        let owners = requested + Set(content.map(\.owner)).subtracting(requested).sorted()
        return owners.map { id in
            let info = apps.first { $0.id == id }
            var seen = Set<Int>()
            let depots = content.filter { $0.owner == id && seen.insert($0.depot.id).inserted }.map {
                LibraryDepotReport(id: $0.depot.id, platform: $0.depot.os,
                    language: $0.depot.language, hasKey: keys[$0.depot.id].map(TextUtil.validKey) == true)
            }.sorted { $0.id < $1.id }
            let ids = Set([id] + depots.map(\.id))
            let related = issues.filter { issue in
                let mentioned = Set(TextUtil.matches(#"(?:AppID|DLC|Depot) (\d+)"#, issue).compactMap { Int($0[1]) })
                return !ids.isDisjoint(with: mentioned) || (id == appID && mentioned.isEmpty)
            }
            let name = info?.name
            let remoteName = remote?.entries.first { $0.id == id && !$0.name.isEmpty }?.name
            let displayName = (name == nil || name == "App \(id)") ? (remoteName ?? "Name unverified") : name!
            return LibraryContentReport(id: id, name: displayName,
                isMain: id == appID, issues: related, metadataKnown: info != nil, depots: depots)
        }
    }

    func result(keys: [Int: String], remote: LuaDocument? = nil) -> AutomaticLibraryResult {
        let validKeys = keys.filter { TextUtil.validKey($0.value) }
        let missing = depotIDs.subtracting(validKeys.keys).sorted()
        var warnings = issues + missing.map { "Depot \($0) missing depot key" }
        var text = "-- MacSteamTool / automatic library import\n-- \(context.platform.rawValue), \(context.architecture)-bit, branch: \(TextUtil.cleanLine(context.branch))\n"
        var writtenDepots = Set<Int>()
        for id in requested {
            let info = apps.first { $0.id == id }
            guard info != nil || remote?.entries.contains(where: { $0.id == id && $0.key == nil }) == true else { continue }
            text += "\naddappid(\(id)) -- \(TextUtil.cleanLine(info?.name ?? "DLC \(id)"))\n"
            if let key = validKeys[id] { text += "addappid(\(id), 1, \"\(key)\")\n"; writtenDepots.insert(id) }
            var owned = Set(content.filter { $0.owner == id }.map { $0.depot.id })
            if info == nil { owned.formUnion(remote?.depots.filter { $0.owner == id }.map(\.id) ?? []) }
            for depot in owned.sorted() {
                if let key = validKeys[depot] { text += "addappid(\(depot), 1, \"\(key)\")\n"; writtenDepots.insert(depot) }
            }
            if let token = remote?.tokens[id] { text += "addtoken(\(id), \"\(token)\")\n" }
        }
        for pin in remote?.pins ?? [] where writtenDepots.contains(pin.depot) {
            text += "\(pin.active ? "" : "-- ")setManifestid(\(pin.depot), \"\(pin.manifest)\", 0)\n"
        }
        // Parse the scoped document to report only retained tokens and pins.
        warnings += (try? LuaDocument.parse(text, suggestedID: appID).warnings) ?? []
        warnings += remote?.warnings.filter { $0.hasPrefix("Unconverted statement") } ?? []
        warnings = Array(Set(warnings)).sorted()
        return AutomaticLibraryResult(files: [ImportFile(name: "\(appID).lua", data: Data(text.utf8))], warnings: warnings, complete: warnings.isEmpty, notes: notes, content: report(keys: keys, remote: remote))
    }
}

/// Read-only content verification used for authorized repairs and diagnostics.
/// It deliberately checks only metadata and the supplied key map; it never
/// reaches for an alternate package source.
public struct LibraryContentCheck: Equatable, Sendable {
    public let missingDepotIDs: [Int]
    public let issues: [String]
    public let scope: String
    public let content: [LibraryContentReport]

    public var complete: Bool { missingDepotIDs.isEmpty && issues.isEmpty }

    public init(missingDepotIDs: [Int], issues: [String], scope: String, content: [LibraryContentReport] = []) {
        self.missingDepotIDs = missingDepotIDs
        self.issues = issues
        self.scope = scope
        self.content = content
    }
}

public enum LibraryContentChecker {
    public static func check(
        appID: Int,
        includeDLC: Bool,
        excludingDLC: Set<Int> = [],
        context: LibraryInstallContext,
        keys: [Int: String],
        appInfo: @Sendable (Int) async throws -> AppInfo
    ) async throws -> LibraryContentCheck {
        let requirements = try await LibraryRequirements.load(appID, includeDLC: includeDLC, context: context, excludingDLC: excludingDLC, appInfo: appInfo)
        let validKeys = keys.filter { TextUtil.validKey($0.value) }
        let missing = requirements.depotIDs.subtracting(validKeys.keys).sorted()
        let scope = requirements.notes.first(where: { $0.hasPrefix("Content scope:") }) ?? ""
        return LibraryContentCheck(missingDepotIDs: missing, issues: requirements.issues, scope: scope, content: requirements.report(keys: keys))
    }
}
