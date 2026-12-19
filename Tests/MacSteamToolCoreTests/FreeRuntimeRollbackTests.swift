import Foundation
import Testing
@testable import MacSteamToolCore

@Suite struct FreeRuntimeRollbackTests {
    private let runnerExecutables = [
        "runner/bin/wineserver", "runner/bin/wine", "runner/lib/wine/x86_64-unix/wine",
    ]
    private let runnerFiles = [
        "receipt.json", "runner/lib/wine/x86_64-unix/lsteamclient.so",
        "runner/lib/wine/i386-windows/lsteamclient.dll",
    ]
    private let bridgeFiles = [
        "bridge/steam.exe", "bridge/steamclient.dll", "bridge/steamclient64.dll",
        "bridge/lsteamclient.dll", "bridge/tier0_s.dll", "bridge/tier0_s64.dll",
        "bridge/vstdlib_s.dll", "bridge/vstdlib_s64.dll", "bridge/i386-windows/lsteamclient.dll",
        "bridge/x86_64-unix/lsteamclient.so", "bridge/legacycompat/Steam.dll",
        "bridge/legacycompat/SteamService.exe", "bridge/legacycompat/iscriptevaluator.exe",
        "bridge/legacycompat/steamclient.dll", "bridge/legacycompat/steamclient64.dll",
        "bridge/legacycompat/GameOverlayRenderer64.dll",
    ]
    private let graphicsFiles = [
        "runner/lib/renderers/dxmt/x86_64-windows/d3d11.dll",
        "runner/lib/renderers/dxvk/x86_64-windows/d3d10core.dll",
        "runner/lib/renderers/dxvk/x86_64-windows/d3d11.dll",
        "runner/lib/renderers/dxvk/i386-windows/d3d10core.dll",
        "runner/lib/renderers/dxvk/i386-windows/d3d11.dll",
        "runner/lib/renderers/d3dmetal/x86_64-windows/d3d11.dll",
        "runner/lib/renderers/d3dmetal/x86_64-windows/d3d12.dll",
        "runner/lib/renderers/d3dmetal/x86_64-windows/dxgi.dll",
        "runner/lib/external/libd3dshared.dylib",
        "runner/lib/external/D3DMetal.framework/D3DMetal",
        "compat-defaults.sh", "compat-prefix.sh",
    ]

    private func fixture() throws -> URL {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("RuntimeRollback-\(UUID().uuidString)")
        try FileStore.mkdir(home)
        return home
    }

    private func stageRuntime(_ paths: AppPaths, version: String) throws -> URL {
        let root = FreeRuntime.root(paths).appendingPathComponent("versions/\(version)")
        for name in runnerFiles + bridgeFiles + graphicsFiles {
            let file = root.appendingPathComponent(name)
            if name == "receipt.json" {
                try FileStore.write(Data("{\"release\":\"1.0-test\",\"sha256\":\"abc\",\"graphics\":\"test\"}".utf8), to: file)
            } else {
                try FileStore.write(Data("x".utf8), to: file)
            }
        }
        let framework = root.appendingPathComponent("runner/lib/external/D3DMetal.framework")
        let metal = framework.appendingPathComponent("D3DMetal")
        try FileStore.fm.removeItem(at: metal)
        try FileStore.write(Data("framework".utf8), to: framework.appendingPathComponent("Versions/A/D3DMetal"))
        try FileStore.fm.createSymbolicLink(atPath: framework.appendingPathComponent("Versions/Current").path,
                                            withDestinationPath: "A")
        try FileStore.fm.createSymbolicLink(atPath: metal.path,
                                            withDestinationPath: "Versions/Current/D3DMetal")
        for name in runnerExecutables {
            let file = root.appendingPathComponent(name)
            try FileStore.write(Data("#!/bin/sh\nexit 0\n".utf8), to: file)
            try FileStore.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        return root
    }

    @discardableResult
    private func stageTool(_ paths: AppPaths, folder: URL, runtime: URL,
                           owner: String = "fluent-free-v1", defaultsRoot: String? = nil) throws -> URL {
        try FileStore.write(Data(runtime.path.utf8), to: folder.appendingPathComponent("runtime-root"))
        if !owner.isEmpty {
            try FileStore.write(Data(owner.utf8), to: folder.appendingPathComponent("fluent-owner"))
        }
        try FileStore.write(Data((defaultsRoot ?? paths.notProton.path).utf8),
                            to: folder.appendingPathComponent("defaults-root"))
        for name in ["prefix-support-ready", "compatibilitytool.vdf", "toolmanifest.vdf"] {
            try FileStore.write(Data("x".utf8), to: folder.appendingPathComponent(name))
        }
        let run = folder.appendingPathComponent("run")
        try FileStore.write(Data("#!/bin/sh\nexit 0\n".utf8), to: run)
        try FileStore.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: run.path)
        return folder
    }

    private func dirs(_ url: URL) -> [String] {
        let items = (try? FileStore.fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                          options: [.skipsHiddenFiles])) ?? []
        return items.filter {
            let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }.map(\.lastPathComponent).sorted()
    }

    @Test func candidatesRequireHealthyRuntimeFilesAndManagedOwnership() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let support = FreeRuntime.root(paths)
        let activeRuntime = try stageRuntime(paths, version: "v2")
        let oldRuntime = try stageRuntime(paths, version: "v1")
        let noRunRuntime = try stageRuntime(paths, version: "v1-no-run")
        let brokenRuntime = try stageRuntime(paths, version: "broken")
        try FileStore.fm.removeItem(at: brokenRuntime.appendingPathComponent("bridge/steam.exe"))
        try stageTool(paths, folder: FreeRuntime.tool(paths), runtime: activeRuntime)

        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/old-a"), runtime: oldRuntime,
                          defaultsRoot: "/old/notproton")
        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/old-b"), runtime: oldRuntime)
        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/active-copy"), runtime: activeRuntime)
        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/broken"), runtime: brokenRuntime)
        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/missing"),
                          runtime: support.appendingPathComponent("versions/missing"))
        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/foreign"), runtime: oldRuntime,
                          owner: "someone-else")
        let noRun = try stageTool(paths, folder: support.appendingPathComponent("backups/no-run"), runtime: noRunRuntime)
        try FileStore.fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: noRun.appendingPathComponent("run").path)
        let outside = home.appendingPathComponent("outside-tool")
        _ = try stageTool(paths, folder: outside, runtime: oldRuntime)
        try FileStore.fm.createSymbolicLink(at: support.appendingPathComponent("backups/linked"),
                                            withDestinationURL: outside)
        try FileStore.write(Data((support.appendingPathComponent("versions/v1").path + "/../../../../escaped").utf8),
                            to: support.appendingPathComponent("backups/escaped/runtime-root"))

        let candidates = FreeRuntime.rollbackCandidates(paths: paths)
        #expect(candidates.count == 4)
        #expect(candidates.filter { !$0.ready }.map(\.id).sorted() == ["broken", "missing", "no-run"])
        let old = try #require(candidates.first { $0.ready })
        #expect(old.id == "old-b" || old.id == "old-a")
        #expect(old.runtime.standardizedFileURL == oldRuntime.standardizedFileURL)
        #expect(old.release == "1.0-test" && old.versionName == "v1" && old.issues.isEmpty)
        for id in ["broken", "missing", "no-run"] {
            let item = try #require(candidates.first { $0.id == id })
            #expect(!item.ready && !item.issues.isEmpty)
        }
        #expect(!candidates.contains { $0.id == "foreign" || $0.id == "active-copy" || $0.id == "linked" })
    }

    @Test func rollbackSwitchesVersionsKeepsCurrentToolAndCanSwitchBack() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let support = FreeRuntime.root(paths)
        let oldRuntime = try stageRuntime(paths, version: "v1")
        let activeRuntime = try stageRuntime(paths, version: "v2")
        let tool = FreeRuntime.tool(paths)
        _ = try stageTool(paths, folder: tool, runtime: activeRuntime, defaultsRoot: "/stale/notproton")
        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/old"), runtime: oldRuntime,
                          defaultsRoot: "/older/notproton")
        let candidate = try #require(FreeRuntime.rollbackCandidates(paths: paths).first { $0.id == "old" })
        #expect(candidate.ready)
        let backupsBefore = dirs(support.appendingPathComponent("backups"))

        #expect(throws: AppFailure.self) {
            try FreeRuntime.rollback(paths: paths, to: candidate, steamRunning: { true })
        }
        #expect(FreeRuntime.installedRoot(paths)?.standardizedFileURL == activeRuntime.standardizedFileURL)
        #expect(dirs(support.appendingPathComponent("backups")) == backupsBefore)

        let restored = try FreeRuntime.rollback(paths: paths, to: candidate, steamRunning: { false })
        #expect(restored.standardizedFileURL == oldRuntime.standardizedFileURL)
        #expect(FreeRuntime.installedRoot(paths)?.standardizedFileURL == oldRuntime.standardizedFileURL)
        #expect((try FileStore.text(tool.appendingPathComponent("defaults-root"))) == paths.notProton.path)
        #expect(FreeRuntime.runtimeItems(tool: tool, runtimeRoot: oldRuntime, paths: paths).allSatisfy { $0.isOK })
        let backupsAfter = dirs(support.appendingPathComponent("backups"))
        #expect(backupsAfter.count == backupsBefore.count + 1)
        #expect(backupsBefore.allSatisfy { backupsAfter.contains($0) })

        let next = try #require(FreeRuntime.rollbackCandidates(paths: paths).first {
            $0.ready && $0.runtime.standardizedFileURL == activeRuntime.standardizedFileURL
        })
        let rolledBack = try FreeRuntime.rollback(paths: paths, to: next, steamRunning: { false })
        #expect(rolledBack.standardizedFileURL == activeRuntime.standardizedFileURL)
        #expect(FreeRuntime.installedRoot(paths)?.standardizedFileURL == activeRuntime.standardizedFileURL)
        #expect(!(try FileStore.fm.contentsOfDirectory(atPath: support.path)).contains { $0.hasPrefix(".rollback") })
    }

    @Test func rollbackVerifiesBeforeChangingLiveTool() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let support = FreeRuntime.root(paths)
        let activeRuntime = try stageRuntime(paths, version: "v2")
        let goodRuntime = try stageRuntime(paths, version: "v1")
        let brokenRuntime = try stageRuntime(paths, version: "broken")
        try FileStore.fm.removeItem(at: brokenRuntime.appendingPathComponent("bridge/steam.exe"))
        let tool = FreeRuntime.tool(paths)
        _ = try stageTool(paths, folder: tool, runtime: activeRuntime)
        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/good"), runtime: goodRuntime)
        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/broken"), runtime: brokenRuntime)
        let candidates = FreeRuntime.rollbackCandidates(paths: paths)
        let broken = try #require(candidates.first { $0.id == "broken" })
        let good = try #require(candidates.first { $0.id == "good" })
        #expect(!broken.ready && good.ready)
        let backupsBefore = dirs(support.appendingPathComponent("backups"))
        let liveRootBefore = try FileStore.read(tool.appendingPathComponent("runtime-root"))

        #expect(throws: AppFailure.self) {
            try FreeRuntime.rollback(paths: paths, to: broken, steamRunning: { false })
        }
        #expect(FreeRuntime.installedRoot(paths)?.standardizedFileURL == activeRuntime.standardizedFileURL)
        #expect(dirs(support.appendingPathComponent("backups")) == backupsBefore)
        #expect(try FileStore.read(tool.appendingPathComponent("runtime-root")) == liveRootBefore)

        try FileStore.fm.removeItem(at: goodRuntime.appendingPathComponent("runner/bin/wine"))
        #expect(throws: AppFailure.self) {
            try FreeRuntime.rollback(paths: paths, to: good, steamRunning: { false })
        }
        #expect(FreeRuntime.installedRoot(paths)?.standardizedFileURL == activeRuntime.standardizedFileURL)
        #expect(dirs(support.appendingPathComponent("backups")) == backupsBefore)
        #expect(try FileStore.read(tool.appendingPathComponent("runtime-root")) == liveRootBefore)
        #expect(!(try FileStore.fm.contentsOfDirectory(atPath: support.path)).contains { $0.hasPrefix(".rollback") })
    }

    @Test func rollbackRefusesUnmanagedActiveToolAndConcurrentLock() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let support = FreeRuntime.root(paths)
        let oldRuntime = try stageRuntime(paths, version: "v1")
        let activeRuntime = try stageRuntime(paths, version: "v2")
        let tool = FreeRuntime.tool(paths)
        _ = try stageTool(paths, folder: tool, runtime: activeRuntime, owner: "another-tool")
        _ = try stageTool(paths, folder: support.appendingPathComponent("backups/old"), runtime: oldRuntime)
        let candidate = try #require(FreeRuntime.rollbackCandidates(paths: paths).first { $0.id == "old" })
        #expect(candidate.ready)
        #expect(throws: AppFailure.self) {
            try FreeRuntime.rollback(paths: paths, to: candidate, steamRunning: { false })
        }
        #expect((try FileStore.text(tool.appendingPathComponent("fluent-owner"))) == "another-tool")
        #expect(FreeRuntime.installedRoot(paths)?.standardizedFileURL == activeRuntime.standardizedFileURL)

        try FileStore.write(Data("fluent-free-v1".utf8), to: tool.appendingPathComponent("fluent-owner"))
        let fd = try FreeRuntime.acquireInstallationLock(support)
        defer { flock(fd, LOCK_UN); close(fd) }
        #expect(throws: AppFailure.self) {
            try FreeRuntime.rollback(paths: paths, to: candidate, steamRunning: { false })
        }
        #expect(FreeRuntime.installedRoot(paths)?.standardizedFileURL == activeRuntime.standardizedFileURL)
        #expect(dirs(support.appendingPathComponent("backups")) == ["old"])
    }
}
