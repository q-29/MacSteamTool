import Foundation

public struct AutomaticLibraryResult: Sendable {
    public var files: [ImportFile]
    public var warnings: [String]
    public var complete: Bool
    public var skippedDLC: Set<Int> = []
    public var notes: [String] = []
    public var content: [LibraryContentReport] = []
}

/// Resolves content before any library writes. A successful download alone is not
/// evidence of completeness: every requested app and depot must be accounted for.
public enum AutomaticLibraryImport {
    public typealias RemoteSource = (name: String, fetch: () async throws -> [ImportFile])

    public static func resolve(
        appID: Int, includeDLC: Bool, excludingDLC: Set<Int> = [], skipUnavailableDLC: Bool = false, context: LibraryInstallContext = .init(),
        appInfo: (Int) async throws -> AppInfo,
        cachedKeys: () async throws -> [Int: String],
        steamCachedKeys: ((Set<Int>) async throws -> [Int: String])? = nil,
        refreshKeys: () async throws -> [Int: String],
        remote: @escaping () async throws -> [ImportFile],
        remoteFallback: (() async throws -> [ImportFile])? = nil,
        remoteFallbacks: [RemoteSource] = [],
        contentUpdate: ([LibraryContentReport]) async -> Void = { _ in },
        progress: (String) async -> Void = { _ in }
    ) async throws -> AutomaticLibraryResult {
        try Task.checkCancellation()
        guard TextUtil.validID(String(appID)) != nil else { throw AppFailure("Invalid AppID") }
        await progress("Checking game content…")
        var requirements: LibraryRequirements?
        var failures: [String] = []
        do { requirements = try await LibraryRequirements.load(appID, includeDLC: includeDLC, context: context, excludingDLC: excludingDLC, appInfo: appInfo, progress: progress) }
        catch { try Task.checkCancellation(); if error is CancellationError { throw error }; failures.append("Could not verify content: \(error.localizedDescription)"); await progress(failures.last!) }

        func report(_ result: AutomaticLibraryResult, stage: String) async {
            await contentUpdate(result.content)
            let depots = result.content.flatMap(\.depots)
            await progress("\(stage): \(result.content.count) items · \(depots.filter(\.hasKey).count)/\(depots.count) depots keyed")
            for item in result.content where !item.missingDepots.isEmpty || !item.metadataKnown || !item.issues.isEmpty {
                var details: [String] = []
                if !item.metadataKnown { details.append("Content metadata unverified") }
                if !item.issues.isEmpty { details.append(item.issues.joined(separator: "; ")) }
                if !item.missingDepots.isEmpty { details.append("Missing depot keys \(item.missingDepots.map(String.init).joined(separator: ", "))") }
                await progress("\(item.isMain ? "Main game" : "DLC") \(item.name) · AppID \(item.id): " + details.joined(separator: " · "))
            }
        }
        func skipUnavailableOptionalDLC(_ requirements: LibraryRequirements, keys: [Int: String], remote: LuaDocument?) async throws -> AutomaticLibraryResult? {
            guard skipUnavailableDLC, includeDLC, let main = requirements.apps.first else { return nil }
            let skipped = Set(requirements.report(keys: keys, remote: remote).filter(\.isUnavailableOptionalDLC).map(\.id)).intersection(main.dlc)
            guard !skipped.isEmpty else { return nil }
            let known = Dictionary(requirements.apps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let scoped: LibraryRequirements
            do {
                scoped = try await LibraryRequirements.load(appID, includeDLC: true, context: context,
                    excludingDLC: excludingDLC.union(skipped), appInfo: { id in
                        if let info = known[id] { return info }
                        return try await appInfo(id)
                    }, progress: { _ in })
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                return nil
            }
            var reduced = scoped.result(keys: keys, remote: remote)
            if reduced.complete || (reduced.warnings == [LuaDocument.versionPinNotice] && !scoped.depotIDs.isEmpty) {
                reduced.skippedDLC = skipped
                await report(reduced, stage: "Check after skipping unavailable optional DLC")
                return reduced
            }
            return nil
        }
        func skipIfFullyKeyed(_ requirements: LibraryRequirements, _ keys: [Int: String]) async throws -> AutomaticLibraryResult? {
            let valid = Set(keys.filter { TextUtil.validKey($0.value) }.keys)
            guard requirements.depotIDs.isSubset(of: valid) else { return nil }
            return try await skipUnavailableOptionalDLC(requirements, keys: keys, remote: nil)
        }
        var keys: [Int: String] = [:]
        if let requirements {
            do { keys = try await cachedKeys() }
            catch { try Task.checkCancellation(); if error is CancellationError { throw error }; await progress("Local key cache unavailable: \(error.localizedDescription)") }
            var candidate = requirements.result(keys: keys)
            await report(candidate, stage: "Local cache check")
            if candidate.complete { return candidate }
            if let skipped = try await skipIfFullyKeyed(requirements, keys) { return skipped }

            let missing = requirements.depotIDs.subtracting(keys.filter { TextUtil.validKey($0.value) }.keys)
            if let steamCachedKeys, !missing.isEmpty {
                await progress("Checking Steam's local depot cache…")
                do {
                    let local = try await steamCachedKeys(missing)
                    try Task.checkCancellation()
                    for (id, key) in local where missing.contains(id) && TextUtil.validKey(key) {
                        keys[id] = key.lowercased()
                    }
                    candidate = requirements.result(keys: keys)
                    await report(candidate, stage: "Steam local depot cache")
                    if candidate.complete { return candidate }
                    if let skipped = try await skipIfFullyKeyed(requirements, keys) { return skipped }
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    await progress("Steam local cache unavailable: \(error.localizedDescription)")
                }
            }

            await progress("Updating library data…")
            do {
                let refreshed = try await refreshKeys()
                // Retain cached keys that a temporarily smaller response omits.
                keys.merge(refreshed) { _, fresh in fresh }
            } catch { try Task.checkCancellation(); if error is CancellationError { throw error }; failures.append("Key refresh failed: \(error.localizedDescription)"); await progress(failures.last!) }
            candidate = requirements.result(keys: keys)
            await report(candidate, stage: "Check after key refresh")
            if candidate.complete { return candidate }
            if let skipped = try await skipIfFullyKeyed(requirements, keys) { return skipped }
        }

        var sources: [RemoteSource] = [("Remote ZIP", remote)]
        if let remoteFallback { sources.append(("GitHub", remoteFallback)) }
        var remoteResult: AutomaticLibraryResult?
        var remoteDocument: LuaDocument?
        for source in sources + remoteFallbacks {
            try Task.checkCancellation()
            await progress("Trying source · \(source.name)")
            do {
                let files = try await source.fetch()
                try Task.checkCancellation()
                guard files.count == 1, let file = files.first, file.name.lowercased().hasSuffix(".lua"),
                      let text = String(data: file.data, encoding: .utf8) else {
                    throw AppFailure("Alternate source must provide one matching Lua")
                }
                let document = try LuaDocument.parse(text, suggestedID: appID)
                guard document.entries.first?.id == appID else { throw AppFailure("Alternate source game mismatch") }
                await progress("Parsed Lua for AppID \(appID): \(document.dlcIDs.count) DLCs · \(document.depots.count) depot key entries")
                var remoteKeys: [Int: String] = [:]
                for entry in document.depots {
                    if let old = remoteKeys[entry.id], old != entry.key { throw AppFailure("Conflicting remote keys for depot \(entry.id)") }
                    remoteKeys[entry.id] = entry.key
                }
                // Depot keys should agree across sources; never silently choose a
                // different key when combining complementary packages.
                let relevant = requirements.map { $0.depotIDs.union($0.requested) } ?? Set(remoteKeys.keys)
                for (id, key) in remoteKeys where relevant.contains(id) {
                    if let old = keys[id], old != key { throw AppFailure("Sources disagree on depot \(id)") }
                }
                keys.merge(remoteKeys) { old, _ in old }
                if let requirements {
                    var result = requirements.result(keys: keys, remote: document)
                    await report(result, stage: source.name)
                    if result.complete { return result }
                    if result.warnings == [LuaDocument.versionPinNotice], !requirements.depotIDs.isEmpty {
                        return result
                    }
                    result.warnings += failures
                    remoteResult = result
                    remoteDocument = document
                    continue
                }
                // Without metadata, keep the first valid package for explicit review.
                let scoped = includeDLC ? text : mainOnly(document)
                remoteResult = AutomaticLibraryResult(files: [ImportFile(name: "\(appID).lua", data: Data(scoped.utf8))], warnings: failures + document.warnings, complete: false)
                break
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                let failure = "\(source.name): \(error.localizedDescription)"
                failures.append(failure)
                await progress(failure)
            }
        }
        try Task.checkCancellation()
        if let requirements, let skipped = try await skipUnavailableOptionalDLC(requirements, keys: keys, remote: remoteDocument) {
            return skipped
        }
        if var result = remoteResult {
            result.warnings = Array(Set(result.warnings + failures)).sorted()
            return result
        }
        if let requirements {
            var candidate = requirements.result(keys: keys)
            if !requirements.depotIDs.isDisjoint(with: keys.keys) || requirements.depotIDs.isEmpty {
                candidate.warnings += failures
                candidate.complete = false
                return candidate
            }
            failures = candidate.warnings + failures
        }
        throw AppFailure((["Import incomplete; library unchanged"] + failures).joined(separator: "\n"))
    }

    private static func mainOnly(_ doc: LuaDocument) -> String {
        var text = "addappid(\(doc.appID)) -- \(TextUtil.cleanLine(doc.name))\n"
        let depots = doc.depots.filter { $0.owner == doc.appID }
        for depot in depots { text += "addappid(\(depot.id), 1, \"\(depot.key!)\")\n" }
        if let token = doc.tokens[doc.appID] { text += "addtoken(\(doc.appID), \"\(token)\")\n" }
        for pin in doc.pins where depots.contains(where: { $0.id == pin.depot }) {
            text += "\(pin.active ? "" : "-- ")setManifestid(\(pin.depot), \"\(pin.manifest)\", 0)\n"
        }
        return text
    }
}
