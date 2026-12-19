import Foundation
import Testing
@testable import MacSteamToolCore

@Suite struct ConfigCompatibilityTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ConfigCompatibility-\(UUID().uuidString)")
    var paths: AppPaths { AppPaths(home: root) }
    var service: LibraryService { LibraryService(paths: paths) }
    let key = String(repeating: "ab", count: 32)

    func oversized(_ appID: Int = 255710, count: Int = 88) -> MacSteamConfig {
        var config = MacSteamConfig()
        config.apps = [appID]
        config.names[appID] = "Existing oversized game"
        for index in 0..<count {
            config.keys[appID, default: [:]][appID + 1000 + index] = key
        }
        return config
    }

    func write(_ config: MacSteamConfig) throws {
        try FileStore.write(Data(config.serialized().utf8), to: paths.config)
    }

    func lua(_ text: String, to id: Int) throws {
        try FileStore.write(Data(text.utf8), to: paths.lua.appendingPathComponent("\(id).lua"))
    }

    @Test func unrelatedOversizedGroupDoesNotBlockImportButGrowthIsRejected() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let existing = oversized()
        try write(existing)

        let good = "addappid(480) -- Valid game\naddappid(481,1,\"\(key)\")\n"
        try service.perform(service.plan([ImportFile(name: "480.lua", data: Data(good.utf8))]))
        let imported = try service.configSnapshot().0
        #expect(imported.topLevel.contains(480))
        #expect(imported.keys[480]?[481] == key)
        #expect(imported.keys[255710]?.count == 88)
        #expect(existing.keys[255710]?.count == 88)

        let afterGood = try FileStore.read(paths.config)
        let growsExisting = "addappid(255710) -- Oversized\naddappid(999999,1,\"\(key)\")\n"
        #expect(throws: (any Error).self) {
            try service.perform(service.plan([ImportFile(name: "255710.lua", data: Data(growsExisting.utf8))]))
        }
        #expect(try FileStore.read(paths.config) == afterGood)

        let newGroup = "addappid(490) -- Too many keys\n" + (0..<65).map {
            "addappid(\(491 + $0),1,\"\(key)\")\n"
        }.joined()
        #expect(throws: (any Error).self) {
            try service.perform(service.plan([ImportFile(name: "490.lua", data: Data(newGroup.utf8))]))
        }
        #expect(try FileStore.read(paths.config) == afterGood)
        #expect(throws: (any Error).self) { try existing.validate() }
        try existing.validate(preserving: existing)
    }

    @Test func strictValidationStillRejectsOversizedConfiguration() throws {
        var config = oversized()
        #expect(throws: (any Error).self) { try config.validate() }
        try config.validate(preserving: config)
        config.keys[255710]?[999999] = key
        #expect(throws: (any Error).self) { try config.validate(preserving: oversized()) }
    }

    @Test func workshopRepairWorksWithUnrelatedOversizedGroupAndRefusesGrowth() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var config = oversized()
        config.apps.append(480)
        config.names[480] = "Workshop game"
        try write(config)
        try lua("addappid(480) -- Workshop game\n", to: 480)
        try FileStore.write(Data("{\"480\":\"\(key)\"}".utf8), to: paths.cache.appendingPathComponent("depotkeys.json"))

        let backup = try #require(try WorkshopKeys.repair(appID: 480, paths: paths))
        let repaired = try service.configSnapshot().0
        #expect(repaired.keys[480]?[480] == key)
        #expect(repaired.keys[255710]?.count == 88)
        #expect(try FileStore.text(paths.lua.appendingPathComponent("480.lua")).contains("addappid(480, 1, \"\(key)\")"))
        #expect(backup.files.contains { $0.original == paths.config.standardizedFileURL.path })

        var crowded = MacSteamConfig()
        crowded.apps = [580]
        for index in 0..<65 {
            crowded.keys[580, default: [:]][580 + 1000 + index] = key
        }
        try write(crowded)
        try lua("addappid(580) -- Crowded\n", to: 580)
        try FileStore.write(Data("{\"580\":\"\(key)\"}".utf8), to: paths.cache.appendingPathComponent("depotkeys.json"))
        let before = try FileStore.read(paths.config)
        #expect(throws: (any Error).self) { _ = try WorkshopKeys.repair(appID: 580, paths: paths) }
        #expect(try FileStore.read(paths.config) == before)
    }

    @Test func restoreAndPinSyncPreserveUnrelatedOversizedGroup() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try service.perform(service.plan([ImportFile(name: "480.lua", data: Data("addappid(480) -- Game\naddappid(481,1,\"\(key)\")\n".utf8))]))
        let game = try #require(try SteamLibrary.games(paths).first { $0.id == 480 })
        try service.remove(game)
        let backup = try #require(FileTransaction(backupRoot: paths.backups).records().first { $0.libraryAppIDs == [480] })

        let existing = oversized()
        try write(existing)
        try service.restoreBackup(backup)
        let restored = try service.configSnapshot().0
        #expect(restored.topLevel.contains(480))
        #expect(restored.keys[480]?[481] == key)
        #expect(restored.keys[255710]?.count == 88)

        var withPin = restored
        withPin.apps.append(480)
        withPin.names[480] = "Game"
        try write(withPin)
        try lua("addappid(480) -- Game\naddappid(481,1,\"\(key)\")\nsetManifestid(481, '456', 0)\n", to: 480)
        try service.synchronizeManifestPins()
        let synced = try service.configSnapshot().0
        #expect(synced.manifestPins[480]?[481] == "456")
        #expect(synced.keys[255710]?.count == 88)
    }
}
