import Foundation
import Testing
@testable import MacSteamToolCore

@Suite struct LibraryContentBulkRepairTests {
    let appKey = String(repeating: "ab", count: 32)
    let windowsKey = String(repeating: "cd", count: 32)
    let macKey = String(repeating: "ef", count: 32)

    func info(_ id: Int, name: String, depot: Int) -> AppInfo {
        AppInfo(id: id, dictionary: [
            "common": ["name": name, "oslist": "macos"],
            "depots": [
                String(depot): ["config": ["oslist": "macos"], "manifests": ["public": ["gid": "\(id + depot)"]]],
                "branches": ["public": ["buildid": "1"]]
            ],
            "extended": ["listofdlc": ""]
        ])
    }

    @Test func previewGroupsEnabledGamesAndAppliesReadyRepairsInOneBackup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(home: root)
        let configText = """
        HideWhatsNew: no

        Apps:
          - 1001  # Ready Config
          - 2002  # Ready Config And Lua
          - 3003  # Current Game
          - 4004  # Conflict Game
          - 5005  # Metadata Failure
          - 6006  # Missing Source Key
          - 8008  # Invalid Lua Game

        DepotKeys:
          1001:
            1001: \(appKey)
          2002:
            2002: \(appKey)
          3003:
            3003: \(appKey)
            3004: \(macKey)
          4004:
            4004: \(appKey)
            4005: \(windowsKey)
          5005:
            5005: \(appKey)
          6006:
            6006: \(appKey)
          8008:
            8008: \(appKey)

        UnrelatedSetting: keep
        """
        let originalConfig = Data(configText.utf8)
        let lua2002 = paths.lua.appendingPathComponent("2002.lua")
        let lua3003 = paths.lua.appendingPathComponent("3003.lua")
        let lua4004 = paths.lua.appendingPathComponent("4004.lua")
        let lua8008 = paths.lua.appendingPathComponent("8008.lua")
        let disabledLua = paths.disabled.appendingPathComponent("7007.lua")
        let original2002 = Data("addappid(2002) -- Ready Config And Lua\n-- keep this comment\nsetManifestid(2003, \"200342\", 0)\n".utf8)
        let original3003 = Data("addappid(3003) -- Current Game\naddappid(3004, 1, \"\(macKey)\")\n".utf8)
        let original4004 = Data("addappid(4004) -- Conflict Game\naddappid(4005, 1, \"\(macKey)\")\n".utf8)
        let original8008 = Data("not a valid lua file\n".utf8)
        let originalDisabled = Data("addappid(7007)\n".utf8)

        try FileStore.write(originalConfig, to: paths.config)
        try FileStore.write(original2002, to: lua2002)
        try FileStore.write(original3003, to: lua3003)
        try FileStore.write(original4004, to: lua4004)
        try FileStore.write(original8008, to: lua8008)
        try FileStore.write(originalDisabled, to: disabledLua)

        let sourceKeys: [Int: String] = [1002: macKey, 2003: macKey, 3004: macKey, 4005: macKey, 5006: macKey]
        let infos: [Int: AppInfo] = [
            1001: info(1001, name: "Ready Config", depot: 1002),
            2002: info(2002, name: "Ready Config And Lua", depot: 2003),
            3003: info(3003, name: "Current Game", depot: 3004),
            4004: info(4004, name: "Conflict Game", depot: 4005),
            6006: info(6006, name: "Missing Source Key", depot: 6007),
            8008: info(8008, name: "Invalid Lua Game", depot: 8009)
        ]
        let appInfo: (Int) async throws -> AppInfo = { id in
            if id == 5005 { throw AppFailure("Metadata offline") }
            guard let item = infos[id] else { throw AppFailure("Unexpected metadata request for \(id)") }
            return item
        }

        let preview = try await LibraryContentBulkRepair.preview(paths: paths, sourceKeys: sourceKeys, appInfo: appInfo)
        #expect(preview.items.count == 7)
        #expect(preview.ready.map(\.appID) == [1001, 2002])
        #expect(preview.current.map(\.appID) == [3003])
        #expect(preview.skipped.map(\.appID) == [4004, 5005, 6006, 8008])
        #expect(preview.ready.first { $0.appID == 1001 }?.missingDepotIDs == [1002])
        #expect(preview.ready.first { $0.appID == 2002 }?.missingDepotIDs == [2003])
        #expect(preview.skipped.first { $0.appID == 4004 }?.reason.contains("conflict") == true)
        #expect(preview.skipped.first { $0.appID == 5005 }?.reason.contains("Metadata offline") == true)
        #expect(preview.skipped.first { $0.appID == 6006 }?.reason.contains("6007") == true)
        #expect(preview.skipped.first { $0.appID == 8008 }?.reason.contains("Lua") == true)
        #expect(try FileStore.read(paths.config) == originalConfig)
        #expect(try FileStore.read(lua2002) == original2002)
        #expect(try FileStore.read(lua4004) == original4004)
        #expect(try FileStore.read(lua8008) == original8008)
        #expect(try FileStore.read(disabledLua) == originalDisabled)
        #expect(FileTransaction(backupRoot: paths.backups).records().isEmpty)

        let result = try LibraryContentBulkRepair.apply(preview, paths: paths)
        #expect(result.repaired.map(\.appID) == [1001, 2002])
        #expect(result.repaired.first { $0.appID == 1001 }?.addedDepotIDs == [1002])
        #expect(result.repaired.first { $0.appID == 2002 }?.addedDepotIDs == [2003])
        #expect(result.currentCount == 1)
        #expect(result.skipped.map(\.appID) == [4004, 5005, 6006, 8008])
        let record = try #require(result.backup)
        #expect(record.reason.contains("2 games"))
        #expect(record.files.count == 2)
        #expect(FileTransaction(backupRoot: paths.backups).records().count == 1)

        let repairedConfig = try MacSteamConfig.parse(FileStore.text(paths.config))
        #expect(repairedConfig.keys[1001] == [1001: appKey, 1002: macKey])
        #expect(repairedConfig.keys[2002] == [2002: appKey, 2003: macKey])
        #expect(repairedConfig.keys[3003] == [3003: appKey, 3004: macKey])
        #expect(repairedConfig.keys[4004] == [4004: appKey, 4005: windowsKey])
        #expect(repairedConfig.keys[5005] == [5005: appKey])
        #expect(repairedConfig.keys[6006] == [6006: appKey])
        #expect(repairedConfig.keys[8008] == [8008: appKey])
        #expect(repairedConfig.keys[7007] == nil)
        #expect(repairedConfig.unknown.joined().contains("UnrelatedSetting: keep"))

        let repaired2002 = try FileStore.text(lua2002)
        let reparsed2002 = try LuaDocument.parse(repaired2002, suggestedID: 2002)
        #expect(reparsed2002.depots.first { $0.id == 2003 }?.key == macKey)
        #expect(repaired2002.contains("-- keep this comment"))
        #expect(repaired2002.contains("setManifestid(2003, \"200342\", 0)"))
        #expect(try FileStore.read(lua3003) == original3003)
        #expect(try FileStore.read(lua4004) == original4004)
        #expect(try FileStore.read(lua8008) == original8008)
        #expect(try FileStore.read(disabledLua) == originalDisabled)

        let afterConfig = try FileStore.read(paths.config)
        let afterLua = try FileStore.read(lua2002)
        let secondPreview = try await LibraryContentBulkRepair.preview(paths: paths, sourceKeys: sourceKeys, appInfo: appInfo)
        #expect(secondPreview.ready.isEmpty)
        #expect(secondPreview.current.map(\.appID) == [1001, 2002, 3003])
        #expect(secondPreview.skipped.map(\.appID) == [4004, 5005, 6006, 8008])
        let second = try LibraryContentBulkRepair.apply(secondPreview, paths: paths)
        #expect(second.repaired.isEmpty)
        #expect(second.backup == nil)
        #expect(second.currentCount == 3)
        #expect(second.skipped.count == 4)
        #expect(FileTransaction(backupRoot: paths.backups).records().count == 1)
        #expect(try FileStore.read(paths.config) == afterConfig)
        #expect(try FileStore.read(lua2002) == afterLua)

        try FileTransaction(backupRoot: paths.backups).restore(record, allowedRoots: [paths.macSteam, paths.lua])
        #expect(try FileStore.read(paths.config) == originalConfig)
        #expect(try FileStore.read(lua2002) == original2002)
        #expect(try FileStore.read(lua3003) == original3003)
        #expect(try FileStore.read(lua4004) == original4004)
    }

    @Test func luaOnlyRepairDoesNotRewriteConfigBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(home: root)
        let configText = """
        HideWhatsNew: no

        # preserve this exact configuration text

        Apps:
          - 9001  # Lua Only Fixture

        DepotKeys:
          9001:
            9001: \(appKey.uppercased())
            9002: \(macKey.uppercased())

        UnrelatedSetting: keep
        """
        let originalConfig = Data(configText.utf8)
        let lua = paths.lua.appendingPathComponent("9001.lua")
        let luaText = "addappid(9001) -- Lua Only Fixture\n-- keep this Lua comment\nsetManifestid(9002, \"9002\", 0)\n"
        let originalLua = Data(luaText.utf8)
        try FileStore.write(originalConfig, to: paths.config)
        try FileStore.write(originalLua, to: lua)
        let fixtureInfo = info(9001, name: "Lua Only Fixture", depot: 9002)

        let preview = try await LibraryContentBulkRepair.preview(
            paths: paths, sourceKeys: [:], appInfo: { id in
                guard id == fixtureInfo.id else { throw AppFailure("Unexpected metadata request") }
                return fixtureInfo
            }
        )
        #expect(preview.ready.map(\.appID) == [9001])
        #expect(preview.ready.first?.missingDepotIDs == [9002])
        #expect(try FileStore.read(paths.config) == originalConfig)
        #expect(try FileStore.read(lua) == originalLua)

        let result = try LibraryContentBulkRepair.apply(preview, paths: paths)
        #expect(result.repaired.map(\.appID) == [9001])
        #expect(result.repaired.first?.addedDepotIDs == [9002])
        let record = try #require(result.backup)
        #expect(record.files.count == 1)
        #expect(try FileStore.read(paths.config) == originalConfig)
        let repairedLua = try FileStore.text(lua)
        let reparsed = try LuaDocument.parse(repairedLua, suggestedID: 9001)
        #expect(reparsed.depots.first { $0.id == 9002 }?.key == macKey)
        #expect(repairedLua.contains("-- keep this Lua comment"))
        #expect(repairedLua.contains("setManifestid(9002, \"9002\", 0)"))
        #expect(reparsed.pins.contains { $0.depot == 9002 && $0.manifest == "9002" })
    }

    @Test func applyRejectsConfigOrLuaChangesSincePreviewWithoutWriting() async throws {
        var roots: [URL] = []
        defer { for root in roots { try? FileManager.default.removeItem(at: root) } }
        for changed in ["config", "lua"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            roots.append(root)
            let paths = AppPaths(home: root)
            let originalConfig = Data("HideWhatsNew: no\n\nApps:\n  - 9101  # Stale Fixture\n\nDepotKeys:\n  9101:\n    9101: \(appKey)\n".utf8)
            let lua = paths.lua.appendingPathComponent("9101.lua")
            let originalLua = Data("addappid(9101) -- Stale Fixture\n".utf8)
            try FileStore.write(originalConfig, to: paths.config)
            try FileStore.write(originalLua, to: lua)
            let fixtureInfo = info(9101, name: "Stale Fixture", depot: 9102)
            let appInfo: (Int) async throws -> AppInfo = { _ in fixtureInfo }

            let preview = try await LibraryContentBulkRepair.preview(paths: paths, sourceKeys: [9102: macKey], appInfo: appInfo)
            #expect(preview.ready.map(\.appID) == [9101])

            let configAfterEdit: Data
            let luaAfterEdit: Data
            if changed == "config" {
                configAfterEdit = originalConfig + Data("\nEditedSetting: keep\n".utf8)
                try FileStore.write(configAfterEdit, to: paths.config)
                luaAfterEdit = originalLua
            } else {
                configAfterEdit = originalConfig
                luaAfterEdit = originalLua + Data("-- edited outside preview\n".utf8)
                try FileStore.write(luaAfterEdit, to: lua)
            }

            do {
                _ = try LibraryContentBulkRepair.apply(preview, paths: paths)
                Issue.record("apply should reject stale \(changed) files")
            } catch {
                #expect(error.localizedDescription.contains("changed since preview"))
            }
            #expect(try FileStore.read(paths.config) == configAfterEdit)
            #expect(try FileStore.read(lua) == luaAfterEdit)
            #expect(FileTransaction(backupRoot: paths.backups).records().isEmpty)

            let fresh = try await LibraryContentBulkRepair.preview(paths: paths, sourceKeys: [9102: macKey], appInfo: appInfo)
            #expect(fresh.ready.map(\.appID) == [9101])
            let applied = try LibraryContentBulkRepair.apply(fresh, paths: paths)
            #expect(applied.repaired.map(\.appID) == [9101])
            #expect(applied.backup != nil)
            let repairedConfig = try MacSteamConfig.parse(FileStore.text(paths.config))
            #expect(repairedConfig.keys[9101] == [9101: appKey, 9102: macKey])
            let repairedLua = try FileStore.text(lua)
            let reparsed = try LuaDocument.parse(repairedLua, suggestedID: 9101)
            #expect(reparsed.depots.first { $0.id == 9102 }?.key == macKey)
            if changed == "config" {
                #expect(try FileStore.text(paths.config).contains("EditedSetting: keep"))
                #expect(repairedLua.contains("addappid(9102, 1, \"\(macKey)\")"))
            } else {
                #expect(repairedLua.contains("-- edited outside preview"))
            }
        }
    }
}
