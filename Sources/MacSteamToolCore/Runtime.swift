import Foundation
import AppKit
import CoreGraphics
import Darwin

public struct RuntimeStatus: Sendable {
    public var steamInstalled: Bool
    public var macSteamVersion: String
    public var notProtonVersion: String
    public var injectedLibraries: [String]
    public var missingLibraries: [String]
    public var configExists: Bool
    public var runners: [URL]
    public var prefixCount: Int
    public var build: String
    public var macSteamSignature: Bool
    public var notProtonSignature: Bool
    public var steamArchitectures: [SteamClientArchitecture] = []
    public var runningSteamArchitecture: SteamClientArchitecture?
    public var macSteamLoaded: String = ""
    public var notProtonLoaded: String = ""
    public var manifestPinsLoaded: String = ""
    public var runtimeWarnings: [String] = []
    public static var empty: Self { Self(steamInstalled: false, macSteamVersion: "—", notProtonVersion: "—", injectedLibraries: [], missingLibraries: [], configExists: false, runners: [], prefixCount: 0, build: "", macSteamSignature: false, notProtonSignature: false) }
    public var bothInjected: Bool {
        injectedLibraries.contains { $0.hasSuffix("/macsteam.dylib") } && injectedLibraries.contains { $0.hasSuffix("/notproton.dylib") } && missingLibraries.isEmpty
    }
    static func steamBuild(in paths: AppPaths) -> String {
        let package = paths.steam.appendingPathComponent("Steam.AppBundle/Steam/Contents/MacOS/package")
        for name in ["steam_client_signed-2_osx.manifest", "steam_client_signed_osx.manifest", "steam_client_osx.manifest"] {
            if let text = try? FileStore.text(package.appendingPathComponent(name)),
               let match = TextUtil.matches(#"["']version["']\s+["'](\d+)["']"#, text).first {
                return match[1]
            }
        }
        return ""
    }
    public static func read(_ p: AppPaths) -> Self {
        let info = (try? Data(contentsOf: p.steamApp.appendingPathComponent("Contents/Info.plist"))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        let env = info["LSEnvironment"] as? [String: String] ?? [:]
        let libs = (env["DYLD_INSERT_LIBRARIES"] ?? "").split(separator: ":").map(String.init)
        let runners = FileStore.files(p.notProton.appendingPathComponent("runners")).map { $0.appendingPathComponent("CrossOver") }.filter { FileStore.fm.fileExists(atPath: $0.path) }
        let version = { (url: URL) in (try? FileStore.text(url).trimmingCharacters(in: .whitespacesAndNewlines)) ?? "—" }
        let build = steamBuild(in: p)
        let pids = SteamProcesses.pids()
        let architecture = SteamClientArchitecture.installed(in: p, pids: pids)
        let candidates = architecture.running.map { [$0] } ?? architecture.slices
        func hasProfiles(in root: URL) -> Bool {
            !build.isEmpty && !candidates.isEmpty && candidates.allSatisfy { $0.hasProfile(for: build, in: root) }
        }
        var result = Self(steamInstalled: FileStore.fm.fileExists(atPath: p.steamApp.path), macSteamVersion: version(p.macSteam.appendingPathComponent("dylib.version")), notProtonVersion: version(p.notProton.appendingPathComponent("dylib.version")), injectedLibraries: libs, missingLibraries: libs.filter { !FileStore.fm.fileExists(atPath: $0) }, configExists: FileStore.fm.fileExists(atPath: p.config.path), runners: runners, prefixCount: SteamLibrary.prefixes(p).count, build: build,
                    macSteamSignature: hasProfiles(in: p.macSteam), notProtonSignature: hasProfiles(in: p.notProton),
                    steamArchitectures: architecture.slices, runningSteamArchitecture: architecture.running)
        if let pid = pids.first {
            let mac = RuntimeEvidence.parse((try? FileStore.text(p.macSteam.appendingPathComponent("macsteam.log"))) ?? "", pid: pid)
            let np = RuntimeEvidence.parse((try? FileStore.text(p.notProton.appendingPathComponent("notproton.log"))) ?? "", pid: pid)
            result.macSteamLoaded = mac.summary; result.notProtonLoaded = np.summary
            result.manifestPinsLoaded = ((try? FileStore.text(p.data.appendingPathComponent("manifest-pins.log"))) ?? "").components(separatedBy: .newlines).last(where: { $0.hasPrefix("PID \(pid) · ") }) ?? ""
            result.runtimeWarnings = mac.warnings + np.warnings
        }
        return result
    }
}

/// Steam registers the overlay under the same bundle ID; LaunchServices may also
/// return a stale main entry with PID -1 after the bootstrapper hands off.
public enum SteamProcesses {
    static func executablePath(_ pid: Int32) -> String? {
        var path = [CChar](repeating: 0, count: 4096 /* PROC_PIDPATHINFO_MAXSIZE = 4 * MAXPATHLEN */)
        let length = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        return length > 0 ? String(cString: path) : nil
    }
    public static func pids() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 256)
        let found = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard found > 0 else { return [] }
        return pids.prefix(min(Int(found), pids.count)).filter { pid in
            guard pid > 0 else { return false }
            return executablePath(pid)?.hasSuffix("/steam_osx") == true
        }.sorted()
    }
    public static var isRunning: Bool { !pids().isEmpty }
    public static func clientPIDs() -> [Int32] {
        pids().filter { pid in
            executablePath(pid).map(SteamClientLauncher.isClientExecutable) == true
        }
    }

    public static let loginSuccessMarker = "SetLoginState: Success - OK"
    public static func loginLog(in paths: AppPaths) -> URL {
        paths.steam.appendingPathComponent("logs/steamui_login.txt")
    }
    /// The log is shared by every launch, so only a success line in the newest
    /// session block—and written after the current client process started—counts.
    public static func loginSucceeded(started: Date, logModified: Date?, log: String?) -> Bool {
        guard let logModified, logModified >= started, let log else { return false }
        let session: Substring
        if let block = log.range(of: "Client version:", options: .backwards) {
            session = log[block.lowerBound...]
        } else {
            session = log[...]
        }
        return session.contains(loginSuccessMarker)
    }
    static func startDate(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let seconds = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }
    public static func loginSucceeded(paths: AppPaths) -> Bool {
        let starts = clientPIDs().compactMap { startDate($0) }
        guard let started = starts.min() else { return false }
        let logURL = loginLog(in: paths)
        guard let attributes = try? FileStore.fm.attributesOfItem(atPath: logURL.path),
              let modified = attributes[.modificationDate] as? Date,
              let text = try? FileStore.text(logURL) else { return false }
        return loginSucceeded(started: started, logModified: modified, log: text)
    }
    public static func isReady(paths: AppPaths) -> Bool {
        hasVisibleMainWindow() && loginSucceeded(paths: paths)
    }

    /// A normal on-screen window owned by steam_osx indicates the client finished
    /// bootstrapping and is ready to receive a Steam URL. Cold-starting Steam with
    /// a URL before this point can make the client exit during login.
    public static func hasVisibleMainWindow() -> Bool {
        let running = Set(pids())
        guard !running.isEmpty,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        return windows.contains { window in
            guard let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  running.contains(owner),
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let width = (bounds["Width"] as? NSNumber)?.doubleValue,
                  let height = (bounds["Height"] as? NSNumber)?.doubleValue else { return false }
            return width >= 400 && height >= 300
        }
    }

    public static func waitUntilReady(paths: AppPaths, timeout: Duration = .seconds(60), poll: Duration = .milliseconds(200), stableFor: Duration = .seconds(1)) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var readySince: ContinuousClock.Instant?
        var sawProcess = false
        while clock.now < deadline {
            if Task.isCancelled { return false }
            if pids().isEmpty {
                if sawProcess { return false }
            } else {
                sawProcess = true
            }
            if isReady(paths: paths) {
                if let readySince, clock.now - readySince >= stableFor { return true }
                if readySince == nil { readySince = clock.now }
            } else {
                readySince = nil
            }
            try? await Task.sleep(for: poll)
        }
        return false
    }
}

public struct RuntimeEvidence: Sendable {
    public var summary: String
    public var warnings: [String]
    public static func parse(_ log: String, pid: Int32) -> Self {
        let lines = log.components(separatedBy: .newlines)
        guard let start = lines.lastIndex(where: { $0.contains("loaded into steam_osx (pid \(pid))") }) else { return Self(summary: "", warnings: []) }
        let session = lines[start...].prefix { !$0.contains("loaded into steam_osx (pid ") || $0.contains("(pid \(pid))") }
        let ready = session.filter { $0.contains("ready") && $0.contains("hooks installed") }.compactMap { TextUtil.matches(#"(\d+/\d+) hooks installed"#, $0).first?[1] }
        let signatures = session.filter { $0.contains("signatures") && $0.contains("resolved") }.compactMap { TextUtil.matches(#"(\d+/\d+)(?: signatures)? resolved"#, $0).first?[1] }
        let summary = ready.isEmpty ? "" : "PID \(pid) · \(signatures.first ?? "?") signatures · \(ready.joined(separator: " + ")) hooks"
        let warnings: [String] = Array(session.filter { $0.contains(" warn ") || $0.hasPrefix("warn ") || $0.contains(" error ") || $0.contains(" ERR ") }.suffix(6))
        return Self(summary: summary, warnings: warnings)
    }
}

public struct WineLaunch {
    /// Convert a host path for tools running inside the selected Wine prefix.
    public static func windowsPath(_ path: String) throws -> String {
        guard path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { throw AppFailure("Select a valid absolute local path") }
        return "Z:" + URL(fileURLWithPath: path).resolvingSymlinksInPath().path.replacingOccurrences(of: "/", with: "\\")
    }
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var prefix: URL
    public static func prepare(appID: Int, command: String, paths: AppPaths) throws -> Self {
        guard let prefix = SteamLibrary.prefixes(paths).first(where: { $0.id == appID })?.url else { throw AppFailure("First launch this game through native Steam to initialize its environment") }
        return try prepare(appID: appID, command: command, prefix: prefix, paths: paths)
    }
    /// Container tools must target the selected container, even when Steam is
    /// currently configured to use this game's other translation backend.
    public static func prepare(appID: Int, command: String, prefix: URL, paths: AppPaths, buildRecord: [String]? = nil) throws -> Self {
        let root = prefix.deletingLastPathComponent()
        if root.lastPathComponent == LocalWine.prefixDirectory {
            guard let wine = LocalWine.registered(paths) else { throw AppFailure("Reselect local Wine in the setup guide.") }
            var env = FreeRuntime.environment()
            env["PATH"] = wine.deletingLastPathComponent().path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
            env["WINEPREFIX"] = prefix.path
            let server = wine.deletingLastPathComponent().appendingPathComponent("wineserver")
            if FileStore.fm.isExecutableFile(atPath: server.path) { env["WINESERVER"] = server.path }
            env["SteamAppId"] = String(appID); env["SteamGameId"] = String(appID)
            let args = command.lowercased().hasSuffix(".msi") ? ["msiexec", "/i", command] : [command]
            return Self(executable: wine, arguments: args, environment: env, prefix: prefix)
        }
        if root.lastPathComponent == "fluent-free" { return try FreeRuntime.launch(appID: appID, command: command, prefix: prefix, paths: paths) }
        let record = buildRecord ?? (try? FileStore.text(root.appendingPathComponent("notproton-build")))?.components(separatedBy: .newlines)
        let runners = RuntimeStatus.read(paths).runners
        let runner: URL
        if let build = record?.first, !build.isEmpty {
            let exact = paths.notProton.appendingPathComponent("runners/crossover-\(build)/CrossOver")
            guard FileStore.fm.fileExists(atPath: exact.path) else { throw AppFailure("This prefix uses CrossOver \(build), but this runner does not exist. Reselect this CrossOver in this app's runtime settings") }; runner = exact
        } else {
            guard runners.count == 1, let only = runners.first else { throw AppFailure("Cannot identify this game's CrossOver version; choose a backend in Runtime, then launch the game through native Steam") }; runner = only
        }
        let flavor = record?.dropFirst().joined(separator: " ").lowercased() ?? ""
        let arm = runner.appendingPathComponent("lib/wine/aarch64-unix")
        let useFEX = flavor.contains("fex")
        let unix = useFEX ? arm : runner.appendingPathComponent("lib/wine/x86_64-unix")
        let loader = useFEX ? unix.appendingPathComponent("wine.app/Contents/MacOS/wine") : unix.appendingPathComponent("wine")
        let server = runner.appendingPathComponent(useFEX ? "bin/wineserver-arm64" : "bin/wineserver")
        guard FileStore.fm.isExecutableFile(atPath: loader.path), FileStore.fm.isExecutableFile(atPath: server.path) else { throw AppFailure("CrossOver runtime files are incomplete; reselect CrossOver in Runtime") }
        var env = ProcessInfo.processInfo.environment
        env["WINEPREFIX"] = prefix.path; env["CX_ROOT"] = runner.path
        env["CX_HOME"] = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/CrossOver").path
        env["WINELOADER"] = loader.path; env["WINESERVER"] = server.path
        env["WINEDLLPATH"] = runner.appendingPathComponent("lib/wine/x86_64-windows").path + ":" + unix.path
        // lsteamclient needs the native client directory even for tools launched
        // outside Steam. Without it, its first CreateInterface call aborts.
        let clients = [paths.steam.appendingPathComponent("Steam.AppBundle/Steam/Contents/MacOS"), paths.steamApp.appendingPathComponent("Contents/MacOS")]
        if let client = clients.first(where: { FileStore.fm.fileExists(atPath: $0.appendingPathComponent("steamclient.dylib").path) }) {
            env["STEAM_COMPAT_CLIENT_INSTALL_PATH"] = client.path
        }
        env["SteamAppId"] = String(appID); env["SteamGameId"] = String(appID)
        let bridge = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam")
        if FileStore.fm.fileExists(atPath: bridge.appendingPathComponent("lsteamclient.so").path) {
            env["WINEDLLPATH"] = bridge.path + ":" + (env["WINEDLLPATH"] ?? "")
            let overrides = (env["WINEDLLOVERRIDES"] ?? "").split(separator: ";").map(String.init).filter {
                !["steamclient", "steamclient64", "lsteamclient"].contains($0.components(separatedBy: "=")[0].lowercased())
            }
            env["WINEDLLOVERRIDES"] = (overrides + ["steamclient=n", "steamclient64=n", "lsteamclient=b"]).joined(separator: ";")
        }
        try RunnerCompatibility(wine: false, build: record?.first, fex: useFEX, paths: paths)
            .configureTool(runner: runner, prefix: prefix, environment: &env)
        env["PATH"] = runner.appendingPathComponent("bin").path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        let arguments = command.lowercased().hasSuffix(".msi") ? ["msiexec", "/i", command] : [command]
        return Self(executable: loader, arguments: arguments, environment: env, prefix: prefix)
    }
    public static func crossOver(bottle: URL, application: URL, command: String, appID: Int) throws -> Self {
        let prefix = bottle.resolvingSymlinksInPath(), runner = application.appendingPathComponent("Contents/SharedSupport/CrossOver")
        try PatchWindowsTarget.validatePrefix(prefix)
        let loader = runner.appendingPathComponent("lib/wine/x86_64-unix/wine"), server = runner.appendingPathComponent("bin/wineserver")
        guard FileStore.fm.isExecutableFile(atPath: loader.path), FileStore.fm.isExecutableFile(atPath: server.path) else { throw AppFailure("CrossOver runner is incomplete") }
        var env = ProcessInfo.processInfo.environment
        env["WINEPREFIX"] = prefix.path; env["CX_BOTTLE"] = prefix.lastPathComponent
        env["CX_BOTTLE_PATH"] = prefix.deletingLastPathComponent().path
        env["CX_HOME"] = prefix.deletingLastPathComponent().deletingLastPathComponent().path
        env["CX_ROOT"] = runner.path; env["WINELOADER"] = loader.path; env["WINESERVER"] = server.path
        env["WINEDLLPATH"] = runner.appendingPathComponent("lib/wine/x86_64-windows").path + ":" + runner.appendingPathComponent("lib/wine/x86_64-unix").path
        env["PATH"] = runner.appendingPathComponent("bin").path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        env["SteamAppId"] = String(appID); env["SteamGameId"] = String(appID)
        return Self(executable: loader, arguments: [command], environment: env, prefix: prefix)
    }
    @discardableResult public func launch(log: URL) throws -> Process {
        try FileStore.mkdir(log.deletingLastPathComponent())
        if !FileStore.fm.fileExists(atPath: log.path) { FileStore.fm.createFile(atPath: log.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: log); try handle.seekToEnd()
        let process = Process(); process.executableURL = executable; process.arguments = arguments; process.environment = environment
        process.currentDirectoryURL = prefix; process.standardOutput = handle; process.standardError = handle
        process.terminationHandler = { _ in try? handle.close() }
        try process.run(); return process
    }
}

public struct SteamAccount: Identifiable, Sendable {
    public var id: String
    public var name: String
    public var persona: String
    public var recent: Bool
}
public enum Accounts {
    public static func list(_ paths: AppPaths) throws -> [SteamAccount] {
        let users = try VDF.parse(FileStore.text(paths.steam.appendingPathComponent("config/loginusers.vdf"))).object("users")
        return (users?.entries ?? []).compactMap { entry in
            guard let info = entry.children, let name = info.string("AccountName") else { return nil }
            return SteamAccount(id: entry.key, name: name, persona: info.string("PersonaName") ?? name, recent: info.string("MostRecent") == "1")
        }
    }
    public static func select(_ account: SteamAccount, paths: AppPaths) throws {
        let usersURL = paths.steam.appendingPathComponent("config/loginusers.vdf")
        let registryURL = paths.steam.appendingPathComponent("registry.vdf")
        let data = try FileStore.read(usersURL); let registryData = try FileStore.read(registryURL)
        var root = try VDF.parse(String(decoding: data, as: UTF8.self))
        guard var users = root.object("users"), users.object(account.id) != nil else { throw AppFailure("Remembered local account credentials not found") }
        for i in users.entries.indices {
            let recent = users.entries[i].key == account.id ? "1" : "0"
            users.entries[i].children?.set("MostRecent", value: recent)
        }
        root.set("users", object: users)
        var registry = try VDF.parse(String(decoding: registryData, as: UTF8.self))
        var updated = false
        func change(_ value: inout VDF) {
            for i in value.entries.indices {
                if value.entries[i].key.caseInsensitiveCompare("AutoLoginUser") == .orderedSame { value.entries[i].value = account.name; updated = true }
                if var child = value.entries[i].children { change(&child); value.entries[i].children = child }
            }
        }
        change(&registry)
        guard updated else { throw AppFailure("No AutoLoginUser in registry.vdf; enable remembered sign-in in Steam first") }
        try FileTransaction(backupRoot: paths.backups).apply([(usersURL, Data(root.serialized().utf8)), (registryURL, Data(registry.serialized().utf8))], reason: "Switch local Steam account", expectations: [usersURL: FileStore.hash(data), registryURL: FileStore.hash(registryData)])
    }
}

public struct SaveLocation: Identifiable, Sendable {
    public var id: String { url.path }
    public var appID: Int
    public var kind: String
    public var url: URL
    public init(appID: Int, kind: String, url: URL) { self.appID = appID; self.kind = kind; self.url = url }
}
extension Saves {
    public static func locations(_ paths: AppPaths) -> [SaveLocation] {
        var result: [SaveLocation] = []
        for account in FileStore.files(paths.steam.appendingPathComponent("userdata")) {
            for app in FileStore.files(account) {
                guard let id = TextUtil.validID(app.lastPathComponent) else { continue }
                let remote = app.appendingPathComponent("remote")
                if FileStore.fm.fileExists(atPath: remote.path) { result.append(SaveLocation(appID: id, kind: "Steam remote", url: remote)) }
            }
        }
        for (id, prefix) in SteamLibrary.prefixes(paths) {
            for user in FileStore.files(prefix.appendingPathComponent("drive_c/users")) where user.lastPathComponent != "Public" {
                for suffix in ["Documents", "Saved Games", "AppData/Local", "AppData/LocalLow", "AppData/Roaming"] {
                    let url = user.appendingPathComponent(suffix)
                    if FileStore.fm.fileExists(atPath: url.path), (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true {
                        result.append(SaveLocation(appID: id, kind: "NotProton · \(suffix)", url: url))
                    }
                }
            }
        }
        return result.sorted { $0.appID < $1.appID }
    }
}
