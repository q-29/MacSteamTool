import Testing
import Foundation
@testable import MacSteamToolCore

@Suite("Free runtime isolation")
final class FreeRuntimeTests {
    private var resources: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/FreeRuntime") }
    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacSteamTool free ' $ test-\(UUID().uuidString)")
        try FileStore.mkdir(url); return url
    }
    private var config: Data { Data("\"InstallConfigStore\" { \"Software\" { \"Valve\" { \"Steam\" { \"CompatToolMapping\" { \"0\" { \"name\" \"fluent-proton-free\" } } } } } }".utf8) }
    @Test func testSelectedPrefixNeverFallsBackToPaidEnvironment() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home), data = paths.steam.appendingPathComponent("steamapps/compatdata/42")
        try FileStore.mkdir(data.appendingPathComponent("pfx"))
        try FileStore.mkdir(paths.steam.appendingPathComponent("config"))
        let file = paths.steam.appendingPathComponent("config/config.vdf")
        try config.write(to: file)
        #expect(SteamLibrary.prefixes(paths).isEmpty)
        try FileStore.mkdir(FreeRuntime.prefix(in: data))
        #expect(SteamLibrary.prefixes(paths).first?.url.resolvingSymlinksInPath().path == FreeRuntime.prefix(in: data).resolvingSymlinksInPath().path)
        try SteamCompatibility.edit(config, appID: 42, tool: "notproton-paid").write(to: file)
        #expect(SteamLibrary.prefixes(paths).first?.url.resolvingSymlinksInPath().path == data.appendingPathComponent("pfx").resolvingSymlinksInPath().path)
    }
    @Test func testLauncherReportsSeparatePathAndRejectsMaliciousVariableName() async throws {
        let temp = try fixture(); defer { try? FileStore.fm.removeItem(at: temp) }
        let tool = temp.appendingPathComponent("tool"), runtime = temp.appendingPathComponent("runtime")
        try FileStore.mkdir(tool); try FileStore.mkdir(runtime.appendingPathComponent("runner"))
        try FileStore.fm.copyItem(at: resources.appendingPathComponent("run"), to: tool.appendingPathComponent("run"))
        try Data(runtime.path.utf8).write(to: tool.appendingPathComponent("runtime-root"))
        let marker = temp.appendingPathComponent("unexpected")
        try Data("WINE$(touch '\(marker.path)')=yes\n".utf8).write(to: runtime.appendingPathComponent("global.env"))
        var env = FreeRuntime.environment(); env["STEAM_COMPAT_DATA_PATH"] = temp.appendingPathComponent("compatdata/42").path
        let (code, text) = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), [tool.appendingPathComponent("run").path, "getcompatpath"], environment: env)
        #expect(code == 0); #expect(text.trimmingCharacters(in: .whitespacesAndNewlines) == env["STEAM_COMPAT_DATA_PATH"]! + "/fluent-free")
        #expect(!FileStore.fm.fileExists(atPath: marker.path))
        env["STEAM_COMPAT_DATA_PATH"] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (_, repeated) = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), [tool.appendingPathComponent("run").path, "getcompatpath"], environment: env)
        #expect(repeated == text)
        let (unready, reason) = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), [tool.appendingPathComponent("run").path, "run", "/unused.exe"], environment: env)
        #expect(unready != 0); #expect(reason.contains("needs repair"))
    }
    @Test func testBadArchiveLeavesRegistrationAndInstalledVersionIntact() async throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home), tool = FreeRuntime.tool(paths)
        try FileStore.mkdir(tool)
        let marker = tool.appendingPathComponent("existing")
        try Data("previous".utf8).write(to: marker)
        let bad = home.appendingPathComponent("bad.dmg"); try Data("corrupt".utf8).write(to: bad)
        do { try await FreeRuntime.install(paths: paths, resources: resources, archive: bad); Issue.record("Corrupt release accepted") }
        catch { #expect(error.localizedDescription.contains("digest mismatch")) }
        #expect(try FileStore.text(marker) == "previous")
        #expect(FileStore.files(FreeRuntime.root(paths).appendingPathComponent("versions")).isEmpty)
        #expect(!FileStore.fm.fileExists(atPath: FreeRuntime.root(paths).appendingPathComponent("install.lock").path))
    }
    @Test func freeOnlyInstallationAndGlobalPreferenceAreSelectable() throws {
        let free = SteamCompatibility.Tool(id: FreeRuntime.toolID, name: "MacSteamTool Wine")
        let paid = SteamCompatibility.Tool(id: "notproton-26.3", name: "CrossOver")
        #expect(try AutomaticCompatibility.preferredTool([free], config: config) == FreeRuntime.toolID)
        #expect(try AutomaticCompatibility.preferredTool([paid, free], config: config) == FreeRuntime.toolID)
        let override = try SteamCompatibility.edit(config, appID: 42, tool: "notproton-26.3")
        #expect(!FreeRuntime.selected(override, appID: 42))
    }
    @Test func healthReportsNotInstalledAndMissingCache() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let health = FreeRuntime.health(paths: AppPaths(home: home), resources: resources)
        #expect(!health.installed)
        #expect(!health.healthy)
        #expect(!health.needsRepair)
        #expect(health.runtime.count == 4 && health.runtime.allSatisfy { $0.status == .notInstalled })
        #expect(health.cache.count == 6 && health.cache.allSatisfy { $0.status == .missing })
    }
    @Test func healthVerifiesInstalledRuntimeAndDetectsDamage() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let root = try stageInstalledRuntime(paths: paths)
        var health = FreeRuntime.health(paths: paths, resources: resources)
        #expect(health.installed)
        #expect(health.runtime.allSatisfy { $0.status == .ok })
        #expect(health.healthy)
        #expect(!health.needsRepair)
        // A corrupt cached download needs repair even when the installed files are fine.
        let dxvk = paths.cache.appendingPathComponent("FreeRuntime/dxvk-macOS-async-v1.10.3-20230507-repack-builtin.tar.gz")
        try FileStore.write(Data("damaged download".utf8), to: dxvk)
        health = FreeRuntime.health(paths: paths, resources: resources)
        #expect(health.cache.filter { $0.status == .damaged }.map(\.id) == ["cache-dxvk"])
        #expect(health.needsRepair && !health.healthy)
        // Repair deletes only damaged cached downloads so they are fetched again.
        #expect(FreeRuntime.clearDamagedCache(paths: paths, resources: resources) == ["DXVK archive"])
        #expect(!FileStore.fm.fileExists(atPath: dxvk.path))
        health = FreeRuntime.health(paths: paths, resources: resources)
        #expect(health.cache.first { $0.id == "cache-dxvk" }?.status == .missing)
        #expect(health.healthy && !health.needsRepair)
        // Missing runtime files are reported per component with the affected file names.
        let metal = root.appendingPathComponent("runner/lib/renderers/d3dmetal/x86_64-windows/d3d11.dll")
        try FileStore.fm.removeItem(at: metal)
        health = FreeRuntime.health(paths: paths, resources: resources)
        #expect(health.runtimeProblems.map(\.id) == ["graphics"])
        #expect(health.runtimeProblems.first?.detail.contains("d3d11.dll") == true)
        #expect(health.needsRepair)
        // Removing the tool registration is detected separately.
        try FileStore.fm.removeItem(at: paths.steam.appendingPathComponent("compatibilitytools.d/\(FreeRuntime.toolID)/run"))
        health = FreeRuntime.health(paths: paths, resources: resources)
        #expect(health.runtimeProblems.map(\.id) == ["registration", "graphics"])
    }
    @Test func healthRejectsFrameworkBinarySymlinkOutsideRuntime() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home)
        let root = try stageInstalledRuntime(paths: paths)
        let metal = root.appendingPathComponent("runner/lib/external/D3DMetal.framework/D3DMetal")
        let outside = home.appendingPathComponent("outside-D3DMetal")
        try FileStore.write(Data("outside".utf8), to: outside)
        try FileStore.fm.removeItem(at: metal)
        try FileStore.fm.createSymbolicLink(atPath: metal.path, withDestinationPath: outside.path)
        let health = FreeRuntime.health(paths: paths, resources: resources)
        #expect(health.runtimeProblems.map(\.id) == ["graphics"])
        #expect(health.runtimeProblems.first?.detail.contains("D3DMetal") == true)
        #expect(health.needsRepair)
    }
    @Test func installerLogIsPersistentAndBounded() throws {
        let home = try fixture(); defer { try? FileStore.fm.removeItem(at: home) }
        let paths = AppPaths(home: home), log = FreeRuntime.installerLogURL(paths)
        #expect(!FileStore.fm.fileExists(atPath: log.path))
        FreeRuntime.recordInstallerRun(paths: paths, status: 0, output: "Prepared Wine 11\nwith graphics\r\n")
        FreeRuntime.recordInstallerRun(paths: paths, status: 1, output: "curl: retry needed")
        let text = try FileStore.text(log)
        #expect(text.contains("prepare.sh exit 0") && text.contains("Prepared Wine 11"))
        #expect(text.contains("prepare.sh exit 1") && text.contains("curl: retry needed"))
        #expect(!text.contains("\r"))
        // Large output keeps the log bounded while retaining the latest lines.
        FreeRuntime.recordInstallerRun(paths: paths, status: 0, output: "START\n" + String(repeating: "a", count: 600 * 1024) + "\nEND")
        let bounded = try FileStore.read(log)
        #expect(bounded.count <= 512 * 1024)
        #expect(String(decoding: bounded, as: UTF8.self).contains("END"))
    }
    private func stageInstalledRuntime(paths: AppPaths) throws -> URL {
        let tool = FreeRuntime.tool(paths), root = FreeRuntime.root(paths).appendingPathComponent("versions/test")
        let runner = ["receipt.json", "runner/bin/wineserver", "runner/bin/wine", "runner/lib/wine/x86_64-unix/wine",
                      "runner/lib/wine/x86_64-unix/lsteamclient.so", "runner/lib/wine/i386-windows/lsteamclient.dll"]
        let bridge = ["bridge/steam.exe", "bridge/steamclient.dll", "bridge/steamclient64.dll", "bridge/lsteamclient.dll",
                      "bridge/tier0_s.dll", "bridge/tier0_s64.dll", "bridge/vstdlib_s.dll", "bridge/vstdlib_s64.dll",
                      "bridge/i386-windows/lsteamclient.dll", "bridge/x86_64-unix/lsteamclient.so",
                      "bridge/legacycompat/Steam.dll", "bridge/legacycompat/SteamService.exe", "bridge/legacycompat/iscriptevaluator.exe",
                      "bridge/legacycompat/steamclient.dll", "bridge/legacycompat/steamclient64.dll", "bridge/legacycompat/GameOverlayRenderer64.dll"]
        let graphics = ["runner/lib/renderers/dxmt/x86_64-windows/d3d11.dll",
                        "runner/lib/renderers/dxvk/x86_64-windows/d3d10core.dll", "runner/lib/renderers/dxvk/x86_64-windows/d3d11.dll",
                        "runner/lib/renderers/dxvk/i386-windows/d3d10core.dll", "runner/lib/renderers/dxvk/i386-windows/d3d11.dll",
                        "runner/lib/renderers/d3dmetal/x86_64-windows/d3d11.dll", "runner/lib/renderers/d3dmetal/x86_64-windows/d3d12.dll",
                        "runner/lib/renderers/d3dmetal/x86_64-windows/dxgi.dll", "runner/lib/external/libd3dshared.dylib",
                        "runner/lib/external/D3DMetal.framework/D3DMetal", "compat-defaults.sh", "compat-prefix.sh"]
        for file in runner + bridge + graphics {
            try FileStore.write(Data("stub".utf8), to: root.appendingPathComponent(file))
        }
        // The real framework exposes its binary through Versions/Current, which is
        // itself a symlink. Health verification must follow that layout.
        let framework = root.appendingPathComponent("runner/lib/external/D3DMetal.framework")
        let metal = framework.appendingPathComponent("D3DMetal")
        try FileStore.fm.removeItem(at: metal)
        try FileStore.write(Data("framework".utf8), to: framework.appendingPathComponent("Versions/A/D3DMetal"))
        try FileStore.fm.createSymbolicLink(atPath: framework.appendingPathComponent("Versions/Current").path,
                                            withDestinationPath: "A")
        try FileStore.fm.createSymbolicLink(atPath: metal.path,
                                            withDestinationPath: "Versions/Current/D3DMetal")
        for file in ["runner/bin/wineserver", "runner/bin/wine", "runner/lib/wine/x86_64-unix/wine"] {
            try FileStore.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent(file).path)
        }
        let run = tool.appendingPathComponent("run")
        try FileStore.write(Data("#!/bin/sh\n".utf8), to: run)
        try FileStore.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: run.path)
        try FileStore.write(Data("ready".utf8), to: tool.appendingPathComponent("prefix-support-ready"))
        try FileStore.write(Data("tool".utf8), to: tool.appendingPathComponent("compatibilitytool.vdf"))
        try FileStore.write(Data("manifest".utf8), to: tool.appendingPathComponent("toolmanifest.vdf"))
        try FileStore.write(Data(paths.notProton.path.utf8), to: tool.appendingPathComponent("defaults-root"))
        try FileStore.write(Data(root.path.utf8), to: tool.appendingPathComponent("runtime-root"))
        try FileStore.write(Data("fluent-free-v1".utf8), to: tool.appendingPathComponent("fluent-owner"))
        return root
    }
}
