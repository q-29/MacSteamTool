import Foundation
import CryptoKit

/// Result of checking the free Wine runtime, its Steam registration and its cached downloads.
public struct FreeRuntimeHealth: Sendable, Equatable {
    public enum Status: String, Sendable {
        case ok, missing, damaged, notInstalled
    }

    public struct Item: Identifiable, Sendable, Equatable {
        public let id: String
        public let title: String
        public let status: Status
        public let detail: String
        public var isOK: Bool { status == .ok }
    }

    /// Compatibility tool registration, runner binaries, Steam bridge and graphics backends.
    public let runtime: [Item]
    /// Pinned downloads reused by installation and repair.
    public let cache: [Item]
    public let installed: Bool

    public var runtimeProblems: [Item] { runtime.filter { !$0.isOK } }
    public var damagedCache: [Item] { cache.filter { $0.status == .damaged } }
    public var missingCache: [Item] { cache.filter { $0.status == .missing } }
    public var needsRepair: Bool { installed && (!runtimeProblems.isEmpty || !damagedCache.isEmpty) }
    public var healthy: Bool { installed && runtimeProblems.isEmpty && damagedCache.isEmpty }
    public var allItems: [Item] { runtime + cache }
}

extension FreeRuntime {
    private struct RequiredFile {
        let path: String
        let executable: Bool
        /// Frameworks normally expose their binary through a relative symlink.
        let followsSymlink: Bool
        init(_ path: String, executable: Bool = false, followsSymlink: Bool = false) {
            self.path = path; self.executable = executable; self.followsSymlink = followsSymlink
        }
    }

    private static let registrationGroup = (id: "registration", title: "Compatibility tool registration")
    private static let runnerGroup = (id: "runner", title: "Wine runner")
    private static let bridgeGroup = (id: "bridge", title: "Steam bridge")
    private static let graphicsGroup = (id: "graphics", title: "Graphics backends")

    private static let runnerFiles: [RequiredFile] = [
        RequiredFile("receipt.json"),
        RequiredFile("runner/bin/wineserver", executable: true),
        RequiredFile("runner/bin/wine", executable: true),
        RequiredFile("runner/lib/wine/x86_64-unix/wine", executable: true),
        RequiredFile("runner/lib/wine/x86_64-unix/lsteamclient.so"),
        RequiredFile("runner/lib/wine/i386-windows/lsteamclient.dll"),
    ]

    private static let bridgeFiles: [RequiredFile] = [
        RequiredFile("bridge/steam.exe"),
        RequiredFile("bridge/steamclient.dll"),
        RequiredFile("bridge/steamclient64.dll"),
        RequiredFile("bridge/lsteamclient.dll"),
        RequiredFile("bridge/tier0_s.dll"),
        RequiredFile("bridge/tier0_s64.dll"),
        RequiredFile("bridge/vstdlib_s.dll"),
        RequiredFile("bridge/vstdlib_s64.dll"),
        RequiredFile("bridge/i386-windows/lsteamclient.dll"),
        RequiredFile("bridge/x86_64-unix/lsteamclient.so"),
        RequiredFile("bridge/legacycompat/Steam.dll"),
        RequiredFile("bridge/legacycompat/SteamService.exe"),
        RequiredFile("bridge/legacycompat/iscriptevaluator.exe"),
        RequiredFile("bridge/legacycompat/steamclient.dll"),
        RequiredFile("bridge/legacycompat/steamclient64.dll"),
        RequiredFile("bridge/legacycompat/GameOverlayRenderer64.dll"),
    ]

    private static let graphicsFiles: [RequiredFile] = [
        RequiredFile("runner/lib/renderers/dxmt/x86_64-windows/d3d11.dll"),
        RequiredFile("runner/lib/renderers/dxvk/x86_64-windows/d3d10core.dll"),
        RequiredFile("runner/lib/renderers/dxvk/x86_64-windows/d3d11.dll"),
        RequiredFile("runner/lib/renderers/dxvk/i386-windows/d3d10core.dll"),
        RequiredFile("runner/lib/renderers/dxvk/i386-windows/d3d11.dll"),
        RequiredFile("runner/lib/renderers/d3dmetal/x86_64-windows/d3d11.dll"),
        RequiredFile("runner/lib/renderers/d3dmetal/x86_64-windows/d3d12.dll"),
        RequiredFile("runner/lib/renderers/d3dmetal/x86_64-windows/dxgi.dll"),
        RequiredFile("runner/lib/external/libd3dshared.dylib"),
        RequiredFile("runner/lib/external/D3DMetal.framework/D3DMetal", followsSymlink: true),
        RequiredFile("compat-defaults.sh"),
        RequiredFile("compat-prefix.sh"),
    ]

    private struct CacheArchive {
        let id: String
        let title: String
        let path: String
        let digest: String
    }

    private static let rendererCaches: [CacheArchive] = [
        // Must match the pinned downloads in Resources/FreeRuntime/prepare.sh.
        CacheArchive(id: "cache-dxvk", title: "DXVK archive", path: "dxvk-macOS-async-v1.10.3-20230507-repack-builtin.tar.gz",
                     digest: "810b1e5caf8ce975b784fae866a130ad23fa0ea233b0e5609cbc4a45f3ef6f00"),
        CacheArchive(id: "cache-gptk", title: "D3DMetal archive", path: "game-porting-toolkit-3.0-3.tar.xz",
                     digest: "d377683937340f914823dbb2e1252b329cbf834ff58907d0293db8cebf0e392e"),
    ]

    /// Checks installed files, Steam tool registration and cached downloads.
    /// Downloads missing from the cache are informational; damaged cached files need repair.
    public static func health(paths: AppPaths, resources: URL) -> FreeRuntimeHealth {
        let fm = FileStore.fm
        let toolFolder = tool(paths), support = root(paths)
        let versionsFolder = support.appendingPathComponent("versions")
        let versionFolders = (isRealDirectory(versionsFolder) ? FileStore.files(versionsFolder) : []).filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))?.isDirectory == true
                && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
        }
        let hasTool = fm.fileExists(atPath: toolFolder.path)
        let installed = hasTool || !versionFolders.isEmpty
        let runtimeRoot = linkedVersion(tool: toolFolder, versions: versionsFolder)

        let runtime: [FreeRuntimeHealth.Item]
        if !installed {
            runtime = [registrationGroup, runnerGroup, bridgeGroup, graphicsGroup].map {
                .init(id: $0.id, title: $0.title, status: .notInstalled, detail: "MacSteamTool Wine is not installed.")
            }
        } else {
            runtime = runtimeItems(tool: toolFolder, runtimeRoot: runtimeRoot, paths: paths)
        }
        return FreeRuntimeHealth(runtime: runtime, cache: cacheHealth(paths: paths, resources: resources), installed: installed)
    }

    static func runtimeItems(tool: URL, runtimeRoot: URL?, paths: AppPaths, checkDefaultsValue: Bool = true) -> [FreeRuntimeHealth.Item] {
        [
            registrationItem(tool: tool, runtimeRoot: runtimeRoot, defaultsRoot: paths.notProton.path,
                             checkDefaultsValue: checkDefaultsValue),
            groupItem(runnerGroup, root: runtimeRoot, files: runnerFiles),
            groupItem(bridgeGroup, root: runtimeRoot, files: bridgeFiles),
            groupItem(graphicsGroup, root: runtimeRoot, files: graphicsFiles),
        ]
    }

    static func isRealDirectory(_ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isDirectory == true,
              values.isSymbolicLink != true else { return false }
        return url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL
    }

    /// Returns the direct version folder referenced by a tool's runtime-root link.
    /// Malformed links, symlinked versions folders and paths outside `versions` are ignored.
    static func linkedVersion(tool: URL, versions: URL) -> URL? {
        guard isRealDirectory(versions),
              nonEmptyRegularFile(tool.appendingPathComponent("runtime-root")),
              let raw = try? FileStore.text(tool.appendingPathComponent("runtime-root")) else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = versions.standardizedFileURL.path
        guard !text.contains("\n"), !text.contains("\r"), text.hasPrefix(base + "/") else { return nil }
        let name = String(text.dropFirst(base.count + 1))
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return nil }
        let candidate = versions.appendingPathComponent(name)
        guard isRealDirectory(candidate) else { return nil }
        return candidate
    }

    private static func registrationItem(tool: URL, runtimeRoot: URL?, defaultsRoot: String, checkDefaultsValue: Bool = true) -> FreeRuntimeHealth.Item {
        let fm = FileStore.fm
        var missing: [String] = []
        if !fm.isExecutableFile(atPath: tool.appendingPathComponent("run").path) { missing.append("run") }
        if !fm.fileExists(atPath: tool.appendingPathComponent("prefix-support-ready").path) { missing.append("prefix-support-ready") }
        for name in ["compatibilitytool.vdf", "toolmanifest.vdf", "defaults-root", "runtime-root"]
        where !nonEmptyRegularFile(tool.appendingPathComponent(name)) {
            missing.append(name)
        }
        if (try? FileStore.text(tool.appendingPathComponent("fluent-owner"))) != "fluent-free-v1" { missing.append("fluent-owner") }
        if checkDefaultsValue, (try? FileStore.text(tool.appendingPathComponent("defaults-root"))).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } != defaultsRoot {
            missing.append("defaults-root (wrong Steam folder)")
        }
        if runtimeRoot == nil { missing.append("runtime-root (invalid version link)") }
        guard missing.isEmpty else {
            return .init(id: registrationGroup.id, title: registrationGroup.title, status: .damaged,
                         detail: "Missing or invalid: " + summarize(missing))
        }
        return .init(id: registrationGroup.id, title: registrationGroup.title, status: .ok,
                     detail: "Steam compatibility tool and runtime link are registered.")
    }

    private static func groupItem(_ group: (id: String, title: String), root: URL?, files: [RequiredFile]) -> FreeRuntimeHealth.Item {
        guard let root else {
            return .init(id: group.id, title: group.title, status: .damaged,
                         detail: "Runtime folder is missing; repair reinstalls it.")
        }
        let missing = files.filter {
            !usable(root.appendingPathComponent($0.path), executable: $0.executable,
                    followsSymlink: $0.followsSymlink, root: root)
        }.map(\.path)
        guard missing.isEmpty else {
            return .init(id: group.id, title: group.title, status: .damaged,
                         detail: "Missing or invalid: " + summarize(missing))
        }
        return .init(id: group.id, title: group.title, status: .ok, detail: "\(files.count) required files present.")
    }

    private static func usable(_ url: URL, executable: Bool, followsSymlink: Bool, root: URL) -> Bool {
        var candidate = url
        if followsSymlink {
            candidate = url.resolvingSymlinksInPath().standardizedFileURL
            let runtimeRoot = root.resolvingSymlinksInPath().standardizedFileURL
            guard candidate.path.hasPrefix(runtimeRoot.path + "/") else { return false }
        }
        return executable
            ? FileStore.fm.isExecutableFile(atPath: candidate.path)
            : nonEmptyRegularFile(candidate)
    }

    static func nonEmptyRegularFile(_ url: URL) -> Bool {
        guard let attrs = try? FileStore.fm.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? NSNumber, size.int64Value > 0 else { return false }
        return true
    }

    private static func summarize(_ missing: [String]) -> String {
        let shown = missing.prefix(3).joined(separator: ", ")
        return missing.count > 3 ? shown + " (+\(missing.count - 3) more)" : shown
    }

    /// Deletes cached downloads whose checksum is wrong so repair fetches fresh copies.
    /// Valid and missing archives are left untouched.
    @discardableResult
    public static func clearDamagedCache(paths: AppPaths, resources: URL) -> [String] {
        let cache = paths.cache.appendingPathComponent("FreeRuntime")
        var removed: [String] = []
        for spec in cacheArchives(resources: resources) {
            let url = cache.appendingPathComponent(spec.path)
            guard FileStore.fm.fileExists(atPath: url.path), streamingSHA256(url) != spec.digest else { continue }
            if (try? FileStore.fm.removeItem(at: url)) != nil { removed.append(spec.title) }
        }
        return removed
    }

    private static func cacheHealth(paths: AppPaths, resources: URL) -> [FreeRuntimeHealth.Item] {
        let cache = paths.cache.appendingPathComponent("FreeRuntime")
        return cacheArchives(resources: resources).map { spec in
            let url = cache.appendingPathComponent(spec.path)
            guard FileStore.fm.fileExists(atPath: url.path) else {
                return .init(id: spec.id, title: spec.title, status: .missing,
                             detail: "Not cached; downloaded when needed.")
            }
            guard streamingSHA256(url) == spec.digest else {
                return .init(id: spec.id, title: spec.title, status: .damaged,
                             detail: "Checksum mismatch; repair downloads it again.")
            }
            return .init(id: spec.id, title: spec.title, status: .ok, detail: "SHA-256 verified.")
        }
    }

    private static func cacheArchives(resources: URL) -> [CacheArchive] {
        var archives = [
            CacheArchive(id: "cache-release", title: "Wine runtime image", path: assetName, digest: digest),
        ]
        archives += rendererCaches
        let manifest = (try? FileStore.text(resources.appendingPathComponent("valve-packages.manifest"))) ?? ""
        for line in manifest.split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == 4, parts[0] == "package", !parts[2].contains("/"), parts[2] != ".", parts[2] != ".." else { continue }
            archives.append(CacheArchive(id: "cache-valve-" + parts[1], title: "Valve package (\(parts[1]))",
                                         path: "valve/" + parts[2], digest: parts[3]))
        }
        return archives
    }

    static func streamingSHA256(_ url: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        do {
            while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
        } catch { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
