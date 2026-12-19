import Foundation
import Testing
@testable import MacSteamToolCore

@Suite struct LibraryContentRepairTests {
    let appKey = String(repeating: "ab", count: 32)
    let windowsKey = String(repeating: "cd", count: 32)
    let macKey = String(repeating: "ef", count: 32)

    func hitmanInfo() -> AppInfo {
        AppInfo(id: 1659040, dictionary: [
            "common": ["name": "HITMAN World of Assassination", "oslist": "macos,windows"],
            "depots": [
                "1659041": ["config": ["oslist": "windows"], "manifests": ["public": ["gid": "3267375352663361340"]]],
                "1659042": ["config": ["oslist": "macos"], "manifests": ["public": ["gid": "5694338805647336622"]]],
                "branches": ["public": ["buildid": "1"]]
            ],
            "extended": ["listofdlc": ""]
        ])
    }

    func configText(keys: String, extra: String = "") -> String {
        "HideWhatsNew: no\n\nApps:\n  - 1659040  # HITMAN World of Assassination\n\nDepotKeys:\n\(keys)\(extra)\nUnrelatedSetting: keep\n"
    }

    @Test func repairsMissingMacDepotKeyForConfigOnlyGame() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(home: root)
        let original = Data(configText(keys: "  1659040:\n    1659040: \(appKey)\n").utf8)
        try FileStore.write(original, to: paths.config)
        let info = hitmanInfo()

        let result = try await LibraryContentRepair.repair(
            appID: 1659040, paths: paths,
            sourceKeys: [1659040: appKey, 1659041: windowsKey, 1659042: macKey],
            appInfo: { id in
                guard id == info.id else { throw AppFailure("Unexpected metadata request") }
                return info
            }
        )

        #expect(result.addedDepotIDs == [1659042])
        #expect(result.scope.contains("macos"))
        #expect(result.content.flatMap(\.depots).map(\.id) == [1659042])
        #expect(result.content.allSatisfy { $0.missingDepots.isEmpty })
        let record = try #require(result.backup)
        #expect(record.files.count == 1)
        let parsed = try MacSteamConfig.parse(FileStore.text(paths.config))
        #expect(parsed.keys[1659040] == [1659040: appKey, 1659042: macKey])
        #expect(parsed.keys[1659040]?[1659041] == nil)
        #expect(parsed.unknown.joined().contains("UnrelatedSetting: keep"))
        #expect(parsed.serialized().contains("UnrelatedSetting: keep"))
        #expect(AutomaticCompatibility.assess(info: info, available: Set(parsed.keys[1659040]!.keys)) == .nativeAvailable)
        let check = try await LibraryContentChecker.check(
            appID: 1659040, includeDLC: false, context: .init(platform: .macos),
            keys: parsed.keys[1659040] ?? [:], appInfo: { _ in info }
        )
        #expect(check.complete)

        let second = try await LibraryContentRepair.repair(
            appID: 1659040, paths: paths, sourceKeys: [:], appInfo: { _ in info }
        )
        #expect(second.addedDepotIDs.isEmpty)
        #expect(second.backup == nil)
        #expect(FileTransaction(backupRoot: paths.backups).records().count == 1)

        try FileTransaction(backupRoot: paths.backups).restore(record, allowedRoots: [paths.macSteam, paths.lua])
        #expect(try FileStore.read(paths.config) == original)
    }

    @Test func repairsExistingLuaAndConfigWhilePreservingPinsCommentsAndOtherGroups() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(home: root), lua = paths.lua.appendingPathComponent("1659040.lua")
        let luaText = "addappid(1659040) -- HITMAN World of Assassination\n-- keep this comment\nsetManifestid(1659042, \"5694338805647336622\", 0)\n"
        let originalLua = Data(luaText.utf8)
        var originalConfig = MacSteamConfig()
        try originalConfig.merge(LuaDocument.parse(luaText))
        originalConfig.keys[1659040] = [1659040: appKey]
        originalConfig.keys[490] = [491: windowsKey]
        originalConfig.unknown = ["UnrelatedSetting: keep"]
        let originalConfigData = Data(originalConfig.serialized().utf8)
        try FileStore.write(originalConfigData, to: paths.config)
        try FileStore.write(originalLua, to: lua)

        let result = try await LibraryContentRepair.repair(
            appID: 1659040, paths: paths, sourceKeys: [1659042: macKey],
            appInfo: { _ in hitmanInfo() }
        )

        #expect(result.addedDepotIDs == [1659042])
        let record = try #require(result.backup)
        #expect(record.files.count == 2)
        let repairedConfig = try MacSteamConfig.parse(FileStore.text(paths.config))
        #expect(repairedConfig.keys[1659040] == [1659040: appKey, 1659042: macKey])
        #expect(repairedConfig.keys[490] == [491: windowsKey])
        #expect(repairedConfig.manifestPins[1659040] == [1659042: "5694338805647336622"])
        #expect(repairedConfig.unknown.joined().contains("UnrelatedSetting: keep"))
        #expect(repairedConfig.serialized().contains("UnrelatedSetting: keep"))
        let repairedLua = try FileStore.text(lua)
        let reparsed = try LuaDocument.parse(repairedLua, suggestedID: 1659040)
        #expect(reparsed.depots.first { $0.id == 1659042 }?.key == macKey)
        #expect(reparsed.depots.first { $0.id == 1659040 }?.key == nil)
        #expect(repairedLua.contains("-- keep this comment"))
        #expect(repairedLua.contains("setManifestid(1659042, \"5694338805647336622\", 0)"))
        let second = try await LibraryContentRepair.repair(appID: 1659040, paths: paths, sourceKeys: [:], appInfo: { _ in hitmanInfo() })
        #expect(second.backup == nil)

        try FileTransaction(backupRoot: paths.backups).restore(record, allowedRoots: [paths.macSteam, paths.lua])
        #expect(try FileStore.read(paths.config) == originalConfigData)
        #expect(try FileStore.read(lua) == originalLua)
    }

    @Test func repairsConfigWhenLuaAlreadyContainsMisattributedDepotKey() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(home: root), lua = paths.lua.appendingPathComponent("1659040.lua")
        let luaText = "addappid(1659040) -- HITMAN World of Assassination\naddappid(1829580) -- DLC\naddappid(1659042, 1, \"\(macKey)\")\n"
        let originalLua = Data(luaText.utf8)
        var config = MacSteamConfig()
        try config.merge(LuaDocument.parse(luaText))
        try FileStore.write(Data(config.serialized().utf8), to: paths.config)
        try FileStore.write(originalLua, to: lua)

        let result = try await LibraryContentRepair.repair(
            appID: 1659040, paths: paths, sourceKeys: [:], appInfo: { _ in hitmanInfo() }
        )

        #expect(result.addedDepotIDs == [1659042])
        #expect(try #require(result.backup).files.count == 1)
        #expect(try FileStore.read(lua) == originalLua)
        let parsed = try MacSteamConfig.parse(FileStore.text(paths.config))
        #expect(parsed.keys[1659040] == [1659042: macKey])
        #expect(parsed.keys[1829580] == [1659042: macKey])
        #expect(parsed.children(1659040) == [1829580])
        let second = try await LibraryContentRepair.repair(appID: 1659040, paths: paths, sourceKeys: [:], appInfo: { _ in hitmanInfo() })
        #expect(second.backup == nil)
    }

    @Test func explicitWindowsContextRepairsWindowsDepotOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(home: root)
        try FileStore.write(Data(configText(keys: "  1659040:\n    1659040: \(appKey)\n").utf8), to: paths.config)

        let result = try await LibraryContentRepair.repair(
            appID: 1659040, paths: paths,
            sourceKeys: [1659041: windowsKey, 1659042: macKey],
            context: .init(platform: .windows),
            appInfo: { _ in hitmanInfo() }
        )

        #expect(result.addedDepotIDs == [1659041])
        #expect(result.scope.contains("windows"))
        let parsed = try MacSteamConfig.parse(FileStore.text(paths.config))
        #expect(parsed.keys[1659040] == [1659040: appKey, 1659041: windowsKey])
    }

    @Test func refreshesKeysOnceThenWritesAndFailsCleanlyWhenStillUnavailable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(home: root)
        let config = Data(configText(keys: "  1659040:\n    1659040: \(appKey)\n").utf8)
        try FileStore.write(config, to: paths.config)

        var refreshCalls = 0
        let repaired = try await LibraryContentRepair.repair(
            appID: 1659040, paths: paths, sourceKeys: [:],
            refreshKeys: {
                refreshCalls += 1
                return [1659042: macKey]
            }, appInfo: { _ in hitmanInfo() }
        )
        #expect(refreshCalls == 1)
        #expect(repaired.addedDepotIDs == [1659042])
        #expect(try MacSteamConfig.parse(FileStore.text(paths.config)).keys[1659040]?[1659042] == macKey)

        let otherRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let otherPaths = AppPaths(home: otherRoot)
        try FileStore.write(config, to: otherPaths.config)
        refreshCalls = 0
        await #expect(throws: (any Error).self) {
            try await LibraryContentRepair.repair(
                appID: 1659040, paths: otherPaths, sourceKeys: [:],
                refreshKeys: {
                    refreshCalls += 1
                    return [:]
                }, appInfo: { _ in hitmanInfo() }
            )
        }
        #expect(refreshCalls == 1)
        #expect(try FileStore.read(otherPaths.config) == config)
        #expect(FileTransaction(backupRoot: otherPaths.backups).records().isEmpty)
    }

    @Test func conflictingOrUnavailableKeysAndDisabledGamesNeverWrite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(home: root), lua = paths.lua.appendingPathComponent("1659040.lua")
        let config = Data(configText(keys: "  1659040:\n    1659040: \(appKey)\n    1659042: \(macKey)\n").utf8)
        let luaData = Data("addappid(1659040) -- HITMAN World of Assassination\naddappid(1659042, 1, \"\(windowsKey)\")\n".utf8)
        try FileStore.write(config, to: paths.config)
        try FileStore.write(luaData, to: lua)
        await #expect(throws: (any Error).self) {
            try await LibraryContentRepair.repair(appID: 1659040, paths: paths, sourceKeys: [1659042: macKey], appInfo: { _ in hitmanInfo() })
        }
        #expect(try FileStore.read(paths.config) == config)
        #expect(try FileStore.read(lua) == luaData)
        #expect(FileTransaction(backupRoot: paths.backups).records().isEmpty)

        let cleanRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cleanRoot) }
        let cleanPaths = AppPaths(home: cleanRoot)
        let cleanConfig = Data(configText(keys: "  1659040:\n    1659040: \(appKey)\n").utf8)
        try FileStore.write(cleanConfig, to: cleanPaths.config)
        await #expect(throws: (any Error).self) {
            try await LibraryContentRepair.repair(appID: 1659040, paths: cleanPaths, sourceKeys: [:], appInfo: { _ in hitmanInfo() })
        }
        #expect(try FileStore.read(cleanPaths.config) == cleanConfig)
        #expect(FileTransaction(backupRoot: cleanPaths.backups).records().isEmpty)

        let disabledRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: disabledRoot) }
        let disabledPaths = AppPaths(home: disabledRoot)
        let disabledConfig = Data("HideWhatsNew: no\n\nApps:\n  - 490  # Other\n".utf8)
        try FileStore.write(disabledConfig, to: disabledPaths.config)
        await #expect(throws: (any Error).self) {
            try await LibraryContentRepair.repair(appID: 1659040, paths: disabledPaths, sourceKeys: [1659042: macKey], appInfo: { _ in hitmanInfo() })
        }
        #expect(try FileStore.read(disabledPaths.config) == disabledConfig)
        #expect(FileTransaction(backupRoot: disabledPaths.backups).records().isEmpty)
    }
}
