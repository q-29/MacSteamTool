import Foundation
import Testing
@testable import MacSteamToolCore

@Suite struct StorageDashboardTests {
    private func fixture() throws -> URL {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("StorageDashboard-\(UUID().uuidString)")
        try FileStore.mkdir(home)
        return home
    }

    private func write(_ bytes: Int, to url: URL, value: UInt8 = 1) throws {
        try FileStore.write(Data(repeating: value, count: bytes), to: url)
    }

    @discardableResult
    private func stageRuntime(_ paths: AppPaths, version: String = "active") throws -> URL {
        let root = FreeRuntime.root(paths).appendingPathComponent("versions/\(version)")
        for name in ["receipt.json", "bridge/steamclient64.dll", "bridge/steam.exe",
                     "runner/lib/renderers/dxmt/x86_64-windows/d3d11.dll"] {
            try FileStore.write(Data("x".utf8), to: root.appendingPathComponent(name))
        }
        for (name, source) in [("runner/bin/wineserver", "#!/bin/sh\nexit 0\n"),
                               ("runner/lib/wine/x86_64-unix/wine", "#!/bin/sh\nexit 0\n")] {
            let file = root.appendingPathComponent(name)
            try FileStore.write(Data(source.utf8), to: file)
            try FileStore.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let tool = FreeRuntime.tool(paths)
        try FileStore.write(Data(root.path.utf8), to: tool.appendingPathComponent("runtime-root"))
        try FileStore.write(Data(), to: tool.appendingPathComponent("prefix-support-ready"))
        let run = tool.appendingPathComponent("run")
        try FileStore.write(Data("#!/bin/sh\nexit 0\n".utf8), to: run)
        try FileStore.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: run.path)
        return root
    }

    @Test func reportMapsCachesVersionsBackupsAndPrefixes() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let active = try stageRuntime(paths)
        let old = FreeRuntime.root(paths).appendingPathComponent("versions/old")
        try write(7, to: old.appendingPathComponent("runner.bin"))
        try write(10, to: paths.cache.appendingPathComponent("Metadata/a"))
        try write(20, to: paths.cache.appendingPathComponent("FreeRuntime/archive"))
        try write(30, to: paths.cache.appendingPathComponent("ValvePackages/pkg"))
        try write(40, to: FreeRuntime.root(paths).appendingPathComponent("backups/old-tool/archive"))
        for folder in ["RuntimeBackups/kernel-1/a", "ContainerBackups/container-1/a",
                      "SaveBackups/save-1/a", "Backups/config-1/a"] {
            try write(1, to: paths.data.appendingPathComponent(folder))
        }
        let cross = GameContainer(appID: 42, library: paths.steam, runtime: .crossOver)
        let wine = GameContainer(appID: 42, library: paths.steam, runtime: .managedWine)
        try write(5, to: cross.prefix.appendingPathComponent("user.reg"))
        try write(6, to: wine.prefix.appendingPathComponent("user.reg"))
        let config = "\"InstallConfigStore\" { \"Software\" { \"Valve\" { \"Steam\" { \"CompatToolMapping\" { \"42\" { \"name\" \"\(FreeRuntime.toolID)\" } } } } } }"
        try FileStore.write(Data(config.utf8), to: paths.steam.appendingPathComponent("config/config.vdf"))

        let report = StorageReport.scan(paths: paths)
        #expect(report.categories.map(\.id) == [.downloads, .runtimes, .backups, .prefixes])
        let downloads = try #require(report.category(.downloads))
        #expect(Set(downloads.items.map(\.kind)) == [.appCache, .wineDownloadCache, .valvePackageCache])
        #expect(downloads.bytes == 60)
        #expect(downloads.items.allSatisfy { $0.removable })

        let runtimes = try #require(report.category(.runtimes))
        #expect(runtimes.items.count == 2)
        let activeItem = try #require(runtimes.items.first { $0.kind == .activeRuntime })
        let oldItem = try #require(runtimes.items.first { $0.kind == .staleRuntime })
        #expect(activeItem.path.standardizedFileURL == active.standardizedFileURL)
        #expect(activeItem.active && !activeItem.removable)
        #expect(oldItem.path.standardizedFileURL == old.standardizedFileURL)
        #expect(!oldItem.active && oldItem.removable && oldItem.bytes == 7)

        let backups = try #require(report.category(.backups))
        #expect(Set(backups.items.map(\.kind)) == [.wineToolBackups, .kernelBackups, .containerBackups, .saveBackups, .configurationBackups])
        let toolBackups = try #require(backups.items.first { $0.kind == .wineToolBackups })
        #expect(toolBackups.removable && toolBackups.backupCount == 1 && toolBackups.bytes == 40)
        #expect(backups.items.filter { $0.kind != .wineToolBackups }.allSatisfy { !$0.removable })

        let prefixes = try #require(report.category(.prefixes))
        #expect(prefixes.items.count == 2)
        #expect(prefixes.bytes == 11)
        #expect(prefixes.items.allSatisfy { !$0.removable && $0.name == "App 42" })
        #expect(prefixes.items.filter { $0.active }.count == 1)
        let selectedPrefix = prefixes.items.first { $0.active }
        let otherPrefix = prefixes.items.first { !$0.active }
        #expect(selectedPrefix?.detail.contains("MacSteamTool Wine") == true)
        #expect(otherPrefix?.detail.contains("CrossOver") == true)

        #expect(report.removableBytes == 60 + 7 + 40)
        #expect(report.totalBytes == report.categories.reduce(0) { $0 + $1.bytes })
    }

    @Test func availableDiskSpaceReportsVolumeCapacity() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let available = try #require(StorageReport.availableBytes(at: home))
        #expect(available >= 0)
        let missing = home.appendingPathComponent("not-created/yet")
        let fallback = try #require(StorageReport.availableBytes(at: missing))
        #expect(fallback >= 0)
    }

    @Test func oldRuntimeVersionsMoveToTrashAndActiveVersionIsKept() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let active = try stageRuntime(paths)
        let staleA = FreeRuntime.root(paths).appendingPathComponent("versions/old-a")
        let staleB = FreeRuntime.root(paths).appendingPathComponent("versions/old-b")
        try write(11, to: staleA.appendingPathComponent("file"))
        try write(13, to: staleB.appendingPathComponent("nested/file"))
        try write(5, to: paths.data.appendingPathComponent("Keep/keep"))

        #expect(StorageMaintenance.staleRuntimeVersions(paths: paths).map(\.lastPathComponent) == ["old-a", "old-b"])
        var trashed: [String] = []
        let result = try StorageMaintenance.removeStaleRuntimeVersions(paths: paths) { url in
            trashed.append(url.lastPathComponent)
            try FileStore.fm.removeItem(at: url)
        }
        #expect(result == StorageCleanupResult(releasedBytes: 24, files: 2, items: 2))
        #expect(trashed == ["old-a", "old-b"])
        #expect(FileStore.fm.fileExists(atPath: active.appendingPathComponent("receipt.json").path))
        #expect(FreeRuntime.installedRoot(paths)?.standardizedFileURL == active.standardizedFileURL)
        #expect(!FileStore.fm.fileExists(atPath: staleA.path) && !FileStore.fm.fileExists(atPath: staleB.path))
        #expect(FileStore.fm.fileExists(atPath: paths.data.appendingPathComponent("Keep/keep").path))
        #expect(try StorageMaintenance.removeStaleRuntimeVersions(paths: paths) == .zero)
    }

    @Test func symlinkedRuntimeVersionsAndBackupsFoldersAreNeverFollowed() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let support = FreeRuntime.root(paths)
        let outside = home.appendingPathComponent("outside")
        try write(9, to: outside.appendingPathComponent("fake-version/data"))
        try write(8, to: outside.appendingPathComponent("old-tool/data"))
        try FileStore.mkdir(support)
        try FileStore.fm.createSymbolicLink(at: support.appendingPathComponent("versions"),
                                            withDestinationURL: outside)
        try FileStore.fm.createSymbolicLink(at: support.appendingPathComponent("backups"),
                                            withDestinationURL: outside)

        #expect(StorageMaintenance.staleRuntimeVersions(paths: paths).isEmpty)
        #expect(throws: (any Error).self) { try StorageMaintenance.removeStaleRuntimeVersions(paths: paths) }
        #expect(throws: (any Error).self) { try StorageMaintenance.removeObsoleteToolBackups(paths: paths) }
        #expect(StorageReport.scan(paths: paths).category(.runtimes)?.items.isEmpty == true)
        #expect(FileStore.fm.fileExists(atPath: outside.appendingPathComponent("fake-version/data").path))
        #expect(FileStore.fm.fileExists(atPath: outside.appendingPathComponent("old-tool/data").path))
    }

    @Test func toolBackupsWaitForVerifiedRuntimeAndThenMoveToTrash() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let backup = FreeRuntime.root(paths).appendingPathComponent("backups/old-tool")
        try write(33, to: backup.appendingPathComponent("runtime-root"))
        let old = FreeRuntime.root(paths).appendingPathComponent("versions/old")
        try write(5, to: old.appendingPathComponent("data"))

        let initial = StorageReport.scan(paths: paths)
        #expect(initial.category(.backups)?.items.first { $0.kind == .wineToolBackups }?.removable == false)
        #expect(initial.category(.runtimes)?.items.first { $0.kind == .staleRuntime }?.removable == false)
        #expect(throws: (any Error).self) { try StorageMaintenance.removeObsoleteToolBackups(paths: paths) }
        #expect(throws: (any Error).self) { try StorageMaintenance.removeStaleRuntimeVersions(paths: paths) }
        #expect(FileStore.fm.fileExists(atPath: backup.path))
        #expect(FileStore.fm.fileExists(atPath: old.appendingPathComponent("data").path))

        let active = try stageRuntime(paths)
        let verified = StorageReport.scan(paths: paths)
        let item = try #require(verified.category(.backups)?.items.first { $0.kind == .wineToolBackups })
        #expect(item.removable && item.bytes == 33)
        #expect(verified.category(.runtimes)?.items.first { $0.kind == .staleRuntime }?.removable == true)
        var trashed: [String] = []
        let result = try StorageMaintenance.removeObsoleteToolBackups(paths: paths) { url in
            trashed.append(url.lastPathComponent)
            try FileStore.fm.removeItem(at: url)
        }
        #expect(result == StorageCleanupResult(releasedBytes: 33, files: 1, items: 1))
        #expect(trashed == ["old-tool"])
        #expect(!FileStore.fm.fileExists(atPath: backup.path))
        #expect(FileStore.fm.fileExists(atPath: active.appendingPathComponent("receipt.json").path))
    }

    @Test func cacheCleanupKeepsRuntimesAndOnlyClearsRequestedDisposableData() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let active = try stageRuntime(paths)
        try write(10, to: paths.cache.appendingPathComponent("Metadata/a"))
        try write(20, to: paths.cache.appendingPathComponent("FreeRuntime/archive"))
        try write(30, to: paths.cache.appendingPathComponent("ValvePackages/pkg"))
        try write(4, to: paths.cache.appendingPathComponent("Custom/notes"))

        let clearedApp = try StorageMaintenance.clearAppCache(paths: paths)
        #expect(clearedApp == StorageCleanupResult(releasedBytes: 10, files: 1, items: 1))
        #expect(!FileStore.fm.fileExists(atPath: paths.cache.appendingPathComponent("Metadata/a").path))
        #expect(FileStore.fm.fileExists(atPath: paths.cache.appendingPathComponent("FreeRuntime/archive").path))
        #expect(FileStore.fm.fileExists(atPath: paths.cache.appendingPathComponent("ValvePackages/pkg").path))
        #expect(FileStore.fm.fileExists(atPath: paths.cache.appendingPathComponent("Custom/notes").path))
        #expect(try StorageMaintenance.clearAppCache(paths: paths) == .zero)

        try write(15, to: paths.cache.appendingPathComponent("Metadata/b"))
        let clearedWine = try StorageMaintenance.clearWineDownloads(paths: paths)
        #expect(clearedWine == StorageCleanupResult(releasedBytes: 50, files: 2, items: 2))
        #expect(!FileStore.fm.fileExists(atPath: paths.cache.appendingPathComponent("FreeRuntime").path))
        #expect(!FileStore.fm.fileExists(atPath: paths.cache.appendingPathComponent("ValvePackages").path))
        #expect(FileStore.fm.fileExists(atPath: paths.cache.appendingPathComponent("Metadata/b").path))
        #expect(FileStore.fm.fileExists(atPath: paths.cache.appendingPathComponent("Custom/notes").path))
        #expect(FileStore.fm.fileExists(atPath: active.appendingPathComponent("receipt.json").path))
        #expect(try StorageMaintenance.clearWineDownloads(paths: paths) == .zero)

        let outside = home.appendingPathComponent("outside")
        try write(6, to: outside.appendingPathComponent("keep"))
        try FileStore.fm.createSymbolicLink(at: paths.cache.appendingPathComponent("FreeRuntime"),
                                            withDestinationURL: outside)
        #expect(throws: (any Error).self) { try StorageMaintenance.clearWineDownloads(paths: paths) }
        #expect(FileStore.fm.fileExists(atPath: outside.appendingPathComponent("keep").path))
        #expect(FileStore.fm.fileExists(atPath: paths.cache.appendingPathComponent("Metadata/b").path))
        #expect(FileStore.fm.fileExists(atPath: active.appendingPathComponent("receipt.json").path))
    }
}
