import Foundation
import Testing
@testable import MacSteamToolCore

@Suite struct BackupRetentionTests {
    private var now: Date { Date() }

    private func fixture() throws -> URL {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("BackupRetention-\(UUID().uuidString)")
        try FileStore.mkdir(home)
        return home
    }

    @discardableResult
    private func stageConfiguration(_ paths: AppPaths, name: String, date: Date, bytes: Int = 8) throws -> URL {
        let folder = paths.backups.appendingPathComponent(name)
        try FileStore.mkdir(folder)
        let data = Data(repeating: 5, count: bytes)
        try FileStore.write(data, to: folder.appendingPathComponent("0.bak"))
        let record = BackupRecord(id: name, date: date, reason: "test configuration", files: [
            BackupFile(original: "/tmp/original", stored: "0.bak", sha256: FileStore.hash(data), existed: true)
        ])
        try FileStore.json(record, to: folder.appendingPathComponent("record.json"))
        return folder
    }

    @discardableResult
    private func stageContainer(_ paths: AppPaths, appID: Int, created: Date, bytes: Int = 9) throws -> URL {
        let id = UUID().uuidString
        let folder = paths.data.appendingPathComponent("ContainerBackups/\(id)")
        try FileStore.mkdir(folder.appendingPathComponent("pfx"))
        try FileStore.write(Data(repeating: 2, count: bytes), to: folder.appendingPathComponent("pfx/user.reg"))
        let item = ContainerBackup(id: id, appID: appID, library: paths.steam.path, isWine: true,
                                   created: created, metadata: [:], reason: "manual")
        try FileStore.json(item, to: folder.appendingPathComponent("receipt.json"))
        return folder
    }

    @discardableResult
    private func stageRuntimeBackup(_ paths: AppPaths, name: String, date: Date, complete: Bool = true) throws -> URL {
        let folder = paths.data.appendingPathComponent("RuntimeBackups/\(name)")
        try FileStore.mkdir(folder)
        let snapshot = "{\"items\":[{\"original\":\"/tmp/not-present-\(UUID().uuidString)\",\"stored\":\"0\",\"existed\":false,\"sha256\":\"missing\"}]}"
        try FileStore.write(Data(snapshot.utf8), to: folder.appendingPathComponent("snapshot.json"))
        try FileStore.write(Data("[\"missing\"]".utf8), to: folder.appendingPathComponent("installed.json"))
        try FileStore.write(Data((complete ? "complete" : "incomplete").utf8), to: folder.appendingPathComponent("status"))
        try FileStore.fm.setAttributes([.creationDate: date], ofItemAtPath: folder.path)
        return folder
    }

    @Test func configurationRetentionUsesAgeAndCountAndKeepsNewest() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let oldest = try stageConfiguration(paths, name: "oldest", date: now.addingTimeInterval(-40 * 86_400))
        let middle = try stageConfiguration(paths, name: "middle", date: now.addingTimeInterval(-20 * 86_400))
        let newest = try stageConfiguration(paths, name: "newest", date: now.addingTimeInterval(-86_400))

        let ageAndCount = BackupRetentionPolicy(keepNewest: 1, olderThanDays: 30)
        let plan = try BackupRetention.plan(paths: paths, policy: ageAndCount, now: now)
        #expect(plan.items(for: .configuration).map(\.name) == ["oldest"])
        let oldestMeasure = StorageMeasure.measure(oldest)
        #expect(plan.bytes == oldestMeasure.bytes)
        #expect(oldestMeasure.files == 2)

        var trashed: [String] = []
        let result = try BackupRetention.apply(paths: paths, policy: ageAndCount, now: now) { url in
            trashed.append(url.lastPathComponent)
            try FileStore.fm.removeItem(at: url)
        }
        #expect(result == StorageCleanupResult(releasedBytes: oldestMeasure.bytes, files: oldestMeasure.files, items: 1))
        #expect(trashed == ["oldest"])
        #expect(!FileStore.fm.fileExists(atPath: oldest.path))
        #expect(FileStore.fm.fileExists(atPath: middle.path))
        #expect(FileStore.fm.fileExists(atPath: newest.path))

        // With no age limit, everything beyond the newest one is eligible,
        // but the newest recovery point always stays.
        let countOnly = BackupRetentionPolicy(keepNewest: 1, olderThanDays: nil)
        let second = try BackupRetention.plan(paths: paths, policy: countOnly, now: now)
        #expect(second.items(for: .configuration).map(\.name) == ["middle"])
        _ = try BackupRetention.apply(paths: paths, policy: countOnly, now: now) { try FileStore.fm.removeItem(at: $0) }
        let final = try BackupRetention.plan(paths: paths, policy: countOnly, now: now)
        #expect(final.items.isEmpty)
        #expect(FileStore.fm.fileExists(atPath: newest.path))
    }

    @Test func corruptNewestConfigurationBackupIsKeptAndNotCountedAsRecoveryPoint() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let old = try stageConfiguration(paths, name: "old-valid", date: now.addingTimeInterval(-40 * 86_400))
        let validNewest = try stageConfiguration(paths, name: "newer-valid", date: now.addingTimeInterval(-20 * 86_400))
        let corrupt = paths.backups.appendingPathComponent("newest-corrupt")
        try FileStore.mkdir(corrupt)
        try FileStore.write(Data("changed".utf8), to: corrupt.appendingPathComponent("0.bak"))
        let corruptRecord = BackupRecord(id: "newest-corrupt", date: now.addingTimeInterval(-86_400), reason: "test", files: [
            BackupFile(original: "/tmp/original", stored: "0.bak", sha256: FileStore.hash(Data("original".utf8)), existed: true)
        ])
        try FileStore.json(corruptRecord, to: corrupt.appendingPathComponent("record.json"))

        let policy = BackupRetentionPolicy(keepNewest: 1, olderThanDays: 30)
        let plan = try BackupRetention.plan(paths: paths, policy: policy, now: now)
        #expect(plan.items(for: .configuration).map(\.name) == ["old-valid"])
        #expect(plan.items(for: .configuration).contains { $0.name == "newest-corrupt" } == false)

        _ = try BackupRetention.apply(paths: paths, policy: policy, now: now) { try FileStore.fm.removeItem(at: $0) }
        #expect(!FileStore.fm.fileExists(atPath: old.path))
        #expect(FileStore.fm.fileExists(atPath: validNewest.path))
        #expect(FileStore.fm.fileExists(atPath: corrupt.path))
    }

    @Test func containerRetentionKeepsNewestPerGameRuntimeAndLeavesOtherGamesAlone() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let old = try stageContainer(paths, appID: 42, created: now.addingTimeInterval(-10 * 86_400))
        let newest = try stageContainer(paths, appID: 42, created: now.addingTimeInterval(-86_400))
        let otherGame = try stageContainer(paths, appID: 43, created: now.addingTimeInterval(-20 * 86_400))

        let policy = BackupRetentionPolicy(keepNewest: 1, olderThanDays: nil)
        let plan = try BackupRetention.plan(paths: paths, policy: policy, now: now)
        #expect(plan.items(for: .containers).map(\.path.standardizedFileURL) == [old.standardizedFileURL])
        let oldMeasure = StorageMeasure.measure(old)

        let result = try BackupRetention.apply(paths: paths, policy: policy, now: now) { url in
            try FileStore.fm.removeItem(at: url)
        }
        #expect(result.items == 1)
        #expect(result.releasedBytes == oldMeasure.bytes)
        #expect(result.files == oldMeasure.files)
        #expect(!FileStore.fm.fileExists(atPath: old.path))
        #expect(FileStore.fm.fileExists(atPath: newest.path))
        #expect(FileStore.fm.fileExists(atPath: otherGame.path))
    }

    @Test func saveRetentionRemovesOldVerifiedBackupsAndTheirHistoryRecords() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let source = home.appendingPathComponent("save-source")
        try FileStore.mkdir(source)
        try FileStore.write(Data("save-data".utf8), to: source.appendingPathComponent("slot1.sav"))

        let oldDirectory = paths.data.appendingPathComponent("SaveBackups/old-save")
        let newDirectory = paths.data.appendingPathComponent("SaveBackups/new-save")
        let count = try Saves.backup(source, to: oldDirectory)
        try FileStore.fm.copyItem(at: oldDirectory, to: newDirectory)
        var old = GameSaveBackup(appID: 42, source: source, directory: oldDirectory, fileCount: count, reason: "manual")
        old.created = now.addingTimeInterval(-40 * 86_400)
        var fresh = GameSaveBackup(appID: 42, source: source, directory: newDirectory, fileCount: count, reason: "manual")
        fresh.created = now.addingTimeInterval(-86_400)
        try SaveManagerStore.recordBackup(old, paths: paths)
        try SaveManagerStore.recordBackup(fresh, paths: paths)
        // Each state write creates a configuration backup; age-out only the
        // save backup, not those fresh configuration recovery records.
        let policy = BackupRetentionPolicy(keepNewest: 1, olderThanDays: 30)
        let plan = try BackupRetention.plan(paths: paths, policy: policy, now: now)
        #expect(plan.items(for: .saves).map(\.name) == ["old-save"])

        let result = try BackupRetention.apply(paths: paths, policy: policy, now: now) { url in
            try FileStore.fm.removeItem(at: url)
        }
        #expect(result.items == 1)
        #expect(!FileStore.fm.fileExists(atPath: oldDirectory.path))
        #expect(FileStore.fm.fileExists(atPath: newDirectory.path))
        let state = try SaveManagerStore.load(paths: paths)
        #expect(state.backups.count == 1)
        #expect(state.backups.first?.directory == newDirectory.path)
    }

    @Test func runtimeRetentionKeepsNewestVerifiedBackupAndProtectsInterruptedOnes() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let old = try stageRuntimeBackup(paths, name: "Kernel-old", date: now.addingTimeInterval(-10 * 86_400))
        let newest = try stageRuntimeBackup(paths, name: "Kernel-new", date: now.addingTimeInterval(-86_400))

        let policy = BackupRetentionPolicy(keepNewest: 1, olderThanDays: nil)
        let plan = try BackupRetention.plan(paths: paths, policy: policy, now: now)
        #expect(plan.items(for: .runtime).map(\.name) == ["Kernel-old"])
        let result = try BackupRetention.apply(paths: paths, policy: policy, now: now) { url in
            try FileStore.fm.removeItem(at: url)
        }
        #expect(result.items == 1)
        #expect(!FileStore.fm.fileExists(atPath: old.path))
        #expect(FileStore.fm.fileExists(atPath: newest.path))

        // An interrupted install might need recovery, so no runtime backup is
        // pruned while one is waiting.
        let olderAgain = try stageRuntimeBackup(paths, name: "Kernel-older", date: now.addingTimeInterval(-20 * 86_400))
        let interrupted = try stageRuntimeBackup(paths, name: "Kernel-interrupted", date: now, complete: false)
        let blocked = try BackupRetention.plan(paths: paths, policy: policy, now: now)
        #expect(blocked.items(for: .runtime).isEmpty)
        _ = try BackupRetention.apply(paths: paths, policy: policy, now: now) { try FileStore.fm.removeItem(at: $0) }
        #expect(FileStore.fm.fileExists(atPath: olderAgain.path))
        #expect(FileStore.fm.fileExists(atPath: interrupted.path))
    }

    @Test func runtimeBackupWithoutStatusBlocksRuntimePruning() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let old = try stageRuntimeBackup(paths, name: "Kernel-old", date: now.addingTimeInterval(-20 * 86_400))
        let newer = try stageRuntimeBackup(paths, name: "Kernel-new", date: now.addingTimeInterval(-10 * 86_400))
        let inProgress = paths.data.appendingPathComponent("RuntimeBackups/Kernel-in-progress")
        try FileStore.mkdir(inProgress)

        let policy = BackupRetentionPolicy(keepNewest: 1, olderThanDays: nil)
        let plan = try BackupRetention.plan(paths: paths, policy: policy, now: now)
        #expect(plan.items(for: .runtime).isEmpty)
        _ = try BackupRetention.apply(paths: paths, policy: policy, now: now) { try FileStore.fm.removeItem(at: $0) }
        #expect(FileStore.fm.fileExists(atPath: old.path))
        #expect(FileStore.fm.fileExists(atPath: newer.path))
        #expect(FileStore.fm.fileExists(atPath: inProgress.path))
    }

    @Test func tamperedNewestRuntimeBackupBlocksRuntimePruning() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let old = try stageRuntimeBackup(paths, name: "Kernel-old", date: now.addingTimeInterval(-10 * 86_400))
        let newest = try stageRuntimeBackup(paths, name: "Kernel-new", date: now.addingTimeInterval(-86_400))
        let snap = "{\"items\":[{\"original\":\"/tmp/tampered\",\"stored\":\"0\",\"existed\":true,\"sha256\":\"\(String(repeating: "0", count: 64))\"}]}"
        try FileStore.write(Data(snap.utf8), to: newest.appendingPathComponent("snapshot.json"))
        try FileStore.mkdir(newest.appendingPathComponent("0"))
        try FileStore.write(Data("changed".utf8), to: newest.appendingPathComponent("0/file"))
        try FileStore.write(Data("[\"\(String(repeating: "1", count: 64))\"]".utf8),
                            to: newest.appendingPathComponent("installed.json"))

        let policy = BackupRetentionPolicy(keepNewest: 1, olderThanDays: nil)
        let plan = try BackupRetention.plan(paths: paths, policy: policy, now: now)
        #expect(plan.items(for: .runtime).isEmpty)
        _ = try BackupRetention.apply(paths: paths, policy: policy, now: now) { try FileStore.fm.removeItem(at: $0) }
        #expect(FileStore.fm.fileExists(atPath: old.path))
        #expect(FileStore.fm.fileExists(atPath: newest.path))
    }

    @Test func symlinkedBackupRootsAreIgnored() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let outside = home.appendingPathComponent("outside")
        try FileStore.mkdir(outside.appendingPathComponent("any"))
        try FileStore.mkdir(paths.data)
        try FileStore.fm.createSymbolicLink(at: paths.backups, withDestinationURL: outside)
        try FileStore.fm.createSymbolicLink(at: paths.data.appendingPathComponent("ContainerBackups"),
                                            withDestinationURL: outside)
        try FileStore.fm.createSymbolicLink(at: paths.data.appendingPathComponent("RuntimeBackups"),
                                            withDestinationURL: outside)
        let plan = try BackupRetention.plan(paths: paths, policy: BackupRetentionPolicy(keepNewest: 1, olderThanDays: nil), now: now)
        #expect(plan.items.isEmpty)
        #expect(FileStore.fm.fileExists(atPath: outside.appendingPathComponent("any").path))
    }
}
