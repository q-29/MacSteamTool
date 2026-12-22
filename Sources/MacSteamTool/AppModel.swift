import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MacSteamToolCore

enum Page: String, CaseIterable, Identifiable {
    case library, discover, manifests, multiplayer, offlineTools, achievements, saves, accounts, runtime, containers, storage, settings, guide
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .library: "square.grid.2x2"; case .discover: "plus.magnifyingglass"; case .manifests: "doc.text"
        case .saves: "externaldrive"; case .accounts: "person.crop.circle"
        case .runtime: "cpu"; case .storage: "internaldrive"; case .settings: "gearshape"
        case .achievements: "trophy"
        case .multiplayer: "network"
        case .offlineTools: "wrench.and.screwdriver"
        case .containers: "shippingbox"
        case .guide: "book"
        }
    }
    var titles: (String, String) {
        switch self {
        case .library: ("Library", "Library"); case .discover: ("Discover", "Discover"); case .manifests: ("Manifests", "Manifests")
        case .saves: ("Saves & backups", "Saves & backups"); case .accounts: ("Steam accounts", "Steam accounts")
        case .runtime: ("Runtime", "Runtime"); case .storage: ("Storage", "Storage"); case .settings: ("Settings", "Settings")
        case .achievements: ("Achievements", "Achievements")
        case .multiplayer: ("Multiplayer", "Multiplayer")
        case .offlineTools: ("Offline tools (experimental)", "Offline tools (experimental)")
        case .containers: ("Containers", "Containers")
        case .guide: ("Getting started", "Getting started")
        }
    }
}
struct ImportSession: Identifiable {
    let id = UUID()
    var plan: ImportPlan
    var automatic = false
    var complete = true
    var notes: [String] = []
    var includeDLC = true
    var excludedDLC: Set<Int> = []
    var checkLog: [String] = []
    var content: [LibraryContentReport] = []
    var unavailableDLC: Set<Int> {
        Set(content.filter { $0.isUnavailableOptionalDLC }.map(\.id))
            .subtracting(excludedDLC)
    }
    var installContext: LibraryInstallContext?
}
struct Message: Identifiable { let id = UUID(); var title: String; var detail: String }
enum SteamLaunchRequest {
    case client, game(Int), url(URL)
}
@MainActor final class AppModel: ObservableObject {
    private(set) lazy var multiplayer = MultiplayerController { [weak self] in
        guard let self, !testing else { return }
        guard let app = GuideEnvironment.locateSteam(preferred: paths.steamApp) else {
            throw AppFailure(tr("Steam could not be found. Install Steam and sign in.", "Steam could not be found. Install Steam and sign in."))
        }
        try await openSteamApplication(app, nil, paths)
    }
    var openSteamApplication: (URL, URL?, AppPaths) async throws -> Void = { app, url, paths in
        if let url {
            let configuration = NSWorkspace.OpenConfiguration()
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
        } else if let launch = SteamClientLauncher.configuration(application: app, paths: paths) {
            try SteamClientLauncher.run(launch)
        } else {
            let configuration = NSWorkspace.OpenConfiguration()
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        }
    }
    var isSteamReady: (AppPaths) -> Bool = { SteamProcesses.isReady(paths: $0) }
    var waitForSteamReady: (AppPaths) async -> Bool = { await SteamProcesses.waitUntilReady(paths: $0) }
    @Published var availableUpdate: SignedUpdate?
    @Published var preparedUpdate: PreparedUpdate?
    @Published var updateStatus = ""
    @Published var page: Page = .library
    @Published var games: [Game] = []
    @Published var preferences = Preferences()
    @Published var runtime: RuntimeStatus
    @Published var query = ""
    @Published var filter = "all"
    @Published var search = ""
    @Published var metadata: [Int: GameMetadata] = [:]
    @Published var selectedGame: Game?
    @Published var containerAppID: Int?
    @Published var importActivity: LibraryImportActivity?
    @Published var pendingImport: ImportSession?
    @Published var message: Message?
    @Published var busy = false
    @Published var canCancelOperation = true
    @Published var progress = ""
    @Published var eventLog: [String] = []
    @Published var accounts: [SteamAccount] = []
    @Published var saves: [SaveLocation] = []
    @Published var saveManagerState = SaveManagerState()
    @Published var saveGameMetadata: [Int: SaveGameMetadata] = [:]
    @Published var saveManagerSection: SaveManagerSection = .games
    @Published var saveManagerGameID: Int?
    @Published var saveManagerStatus = ""
    @Published var backups: [BackupRecord] = []
    @Published var removalRequest: RemovalRequest?
    @Published var saveRecoveryRequest: SaveRecoveryRequest?
    var remindedSaveApps: Set<Int> = []
    @Published var needsRestart = false
    @Published var automaticCompatibilityStatus = ""
    @Published var automaticCompatibilityWaiting: [Int] = []
    @Published var mcpStatus = "Off"
    @Published var mcpEndpoint = ""
    @Published var mcpToken = ""
    var mcpServer: MCPServer?
    var automaticCompatibilityTask: Task<Void, Never>?
    var automaticCompatibilityChecked = Date.distantPast
    var automaticCompatibilityError = ""
    @Published var lastRefresh = Date()
    @Published var hubMonitorRunning = false
    @Published var hubMonitorCompleted = 0
    @Published var hubMonitorFailed = 0
    @Published var hubMonitorStatus = ""
    var hubMonitorTask: Task<Void, Never>?
    @Published var monitorRunning = false
    @Published var monitorCompleted = 0
    @Published var monitorFailed = 0
    @Published var monitorStatus = ""
    @Published var achievementGame: Game?
    @Published var achievementProgress: [Int: (unlocked: Int, total: Int)] = [:]
    @Published var loadedAchievementApp: Int?
    @Published var achievements: [Achievement] = []
    @Published var originalAchievements: [Achievement] = []
    @Published var achievementStatus = ""
    @Published var achievementBackend = "steam"
    @Published var automaticAchievementsStatus = ""
    var automaticAchievementsTask: Task<Void, Never>?
    var automaticAchievementsChecked = Date.distantPast
    let home: URL
    let defaults: AppPaths
    var savedPaths: AppPaths?
    @Published var guideSteamInstallation: GuideSteamInstallation = .idle
    @Published var previewCrossOver: URL?
    lazy var runtimePreparation = makeRuntimePreparation()
    var preparationOwnsBusy = false
    var preparationPathKey = ""
    var pendingSteamLaunch: SteamLaunchRequest?
    var paths: AppPaths { savedPaths ?? defaults }
    var service: LibraryService { LibraryService(paths: paths) }
    let charts: DiscoveryChartsFlow
    let discoverySearch: DiscoverySearchFlow
    let covers: GameCovers
    var api: SteamAPI
    var content: ContentService
    var operation: Task<Void, Never>?
    var timer: Timer?
    var fingerprint = ""
    var observedSteamPIDs: [Int32] = []
    var runningTools: [Process] = []
    var saveNameRetryAfter: [Int: Date] = [:]
    var metadataTask: Task<Void, Never>?
    var metadataGeneration = UUID()
    // Steamworks Common Redistributables has a local name but no Store game page.
    private static let sharedComponentAppIDs: Set<Int> = [228980]
    var monitorTask: Task<Void, Never>?
    var didBootstrap = false
    var remotePackageFetch: ((Int, Preferences) async throws -> [ImportFile])?
    var libraryPackageFallbacks: (Int) -> [AutomaticLibraryImport.RemoteSource] = RemoteLuaPackage.libraryFallbacks
    var libraryInfoFetch: ((Int) async throws -> AppInfo)?
    var libraryKeyFetch: ((Bool) async throws -> [Int: String])?
    var hubCredentialLoad: () throws -> ManifestHubCredential? = { try ManifestHubCredential.load() }
    var manifestFetch: ((Int, String, String) async throws -> Data)?
    var testing: Bool
    var language: String { preferences.language == "en" ? "english" : "schinese" }
    var steamRunning: Bool { !testing && SteamProcesses.isRunning }
    init(fixtureHome: URL? = nil, chartStore: DiscoveryChartStore? = nil) {
        let fixture = fixtureHome?.path ?? ProcessInfo.processInfo.environment["FLUENT_FIXTURE_HOME"]
        testing = fixture != nil
        home = fixture.map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
        defaults = fixture.map { AppPaths(home: URL(fileURLWithPath: $0)) } ?? AppPaths()
        charts = DiscoveryChartsFlow(store: chartStore ?? DiscoveryChartStore(file: defaults.cache.appendingPathComponent("Charts/popular.json")))
        covers = GameCovers(cache: defaults.cache.appendingPathComponent("Covers"), archive: SaveGameMetadataStore.covers(defaults))
        let api = SteamAPI(cache: defaults.cache.appendingPathComponent("Metadata"))
        self.api = api
        discoverySearch = DiscoverySearchFlow { try await api.searchPage($0, language: $1, offset: $2) }
        content = ContentService(api: api, cache: defaults.cache)
        runtime = .empty
        if !FileManager.default.fileExists(atPath: guideSeenFile.path),
           !FileManager.default.fileExists(atPath: defaults.settings.path) {
            page = .guide
        }
    }
    private var guideSeenFile: URL { defaults.data.appendingPathComponent("getting-started-seen") }
    func markGuideSeen() {
        guard !FileManager.default.fileExists(atPath: guideSeenFile.path) else { return }
        do { try FileStore.write(Data(), to: guideSeenFile) }
        catch { fail(error) }
    }
    func bootstrap() async {
        guard !didBootstrap else { return }; didBootstrap = true
        let settings = defaults.settings
        busy = true; progress = tr("Read local settings", "Read local settings")
        do {
            let home = home, defaults = defaults, fixture = testing
            try await Task.detached {
                if fixture { try RetiredFeatureCleanup.run(home: home, paths: defaults, launchctl: { _ in 113 }) }
                else { try RetiredFeatureCleanup.run(home: home, paths: defaults) }
            }.value
        } catch { message = Message(title: tr("Upgrade cleanup incomplete", "Upgrade cleanup incomplete"), detail: error.localizedDescription) }

        do {
            preferences = try await Task.detached {
                FileStore.fm.fileExists(atPath: settings.path) ? try FileStore.decode(Preferences.self, at: settings) : Preferences()
            }.value
        } catch { message = Message(title: "Failed to read settings", detail: error.localizedDescription + ". Original file retained; review it and save again.") }
        savedPaths = preferences.applying(to: defaults)
        do {
            if try StatisticsConfiguration.retireLegacySaveRedirection(paths: paths) { needsRestart = true }
        } catch { fail(error) }
        await content.configure(preferredCDN: preferences.preferredCDN)
        busy = false; refresh()
        restartMCP()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard !self.busy else { return }
                self.reconcileRuntimePreparation()
                self.reconcileAutomaticCompatibility()
                self.reconcileAutomaticAchievements()
                let pids = SteamProcesses.pids()
                if pids != self.observedSteamPIDs { self.observedSteamPIDs = pids; self.refresh(); return }
                guard self.preferences.autoRefresh else { return }
                self.remindSaveRecoveryIfReady()
                let current = self.fileFingerprint()
                if current != self.fingerprint { self.refresh() }
            }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common); RunLoop.main.add(timer, forMode: .modalPanel) }
        reconcileRuntimePreparation()
        if !testing && preferences.automaticallyCheckUpdates == true { Task { await checkForUpdates(silent: true) } }
    }
    func tr(_ zh: String, _ en: String) -> String { preferences.language == "en" ? en : zh }
    func title(_ page: Page) -> String { tr(page.titles.0, page.titles.1) }
    var visibleGames: [Game] {
        games.filter { game in
            let matches = query.isEmpty || game.name.localizedCaseInsensitiveContains(query) || String(game.id).contains(query)
            let kind = filter == "all" || (filter == "enabled" && game.enabled) || (filter == "disabled" && !game.enabled && game.source != "Steam") || (filter == "installed" && game.installed != nil)
            return matches && kind
        }
    }
    func fileFingerprint() -> String {
        let files = [paths.config, paths.lua, paths.disabled, paths.backups, paths.depotCache, paths.steam.appendingPathComponent("steamapps/libraryfolders.vdf")] + FileStore.files(paths.lua) + FileStore.files(paths.disabled) + SteamLibrary.libraries(paths).map { $0.appendingPathComponent("steamapps") }
        return files.map(FileStore.fingerprint).joined()
    }
    func refresh() {
        let p = paths
        do {
            games = try SteamLibrary.games(p, metadata: metadata)
            runtime = RuntimeStatus.read(p)
            accounts = (try? Accounts.list(p)) ?? []
            saves = Saves.locations(p)
            refreshSaveManager()
            backups = FileTransaction(backupRoot: p.backups).records()
            fingerprint = fileFingerprint(); lastRefresh = Date()
            if let selected = selectedGame { selectedGame = games.first { $0.id == selected.id } }
            loadMetadata()
            reconcileAutomaticCompatibility()
            reconcileAutomaticAchievements()
            remindSaveRecoveryIfReady()
        } catch { fail(error) }
    }
    func loadMetadata() {
        guard metadataTask == nil else { return }
        let language = language
        let generation = UUID(); metadataGeneration = generation
        let fetchNames = preferences.autoMetadata
        metadataTask = Task {
            defer { if metadataGeneration == generation { metadataTask = nil } }
            @MainActor func current() -> Bool { !Task.isCancelled && self.language == language && metadataGeneration == generation }
            @MainActor func publish(_ values: [Int: GameMetadata]) {
                guard current() else { return }
                metadata = values
                games = (try? SteamLibrary.games(paths, metadata: metadata)) ?? games
                if let selected = selectedGame { selectedGame = games.first { $0.id == selected.id } }
                do {
                    if try PresenceNames.synchronize(paths: paths, metadata: metadata) {
                        fingerprint = fileFingerprint()
                        backups = FileTransaction(backupRoot: paths.backups).records()
                        log(tr("Presence titles localized and backed up", "Presence titles localized and backed up"))
                    }
                } catch { log(tr("Presence title sync: ", "Presence title sync: ") + error.localizedDescription) }
            }
            let cached = await api.cached(language: language)
            guard current() else { return }
            var localized = cached
            if !testing { publish(localized) }
            let ids = Set(managedSaveGames.map(\.id))
            await loadSaveMetadata(ids: ids, cached: cached, language: language, current: current)
            guard current() else { return }
            guard fetchNames, !testing else { return }
            let libraryIDs = Set(games.map(\.id))
            let orphans = ids.subtracting(libraryIDs).filter {
                saveGameMetadata[$0]?.localizedNames[language] == nil && (saveNameRetryAfter[$0] ?? .distantPast) <= Date()
            }.sorted()
            let pending = games.map(\.id).filter { !Self.sharedComponentAppIDs.contains($0) && localized[$0] == nil }.prefix(24)
            for id in pending + orphans.prefix(24) {
                guard current() else { return }
                do {
                    let item = try await api.details(id, language: language)
                    guard current() else { return }
                    localized[id] = item
                    rememberSaveMetadata([item], language: language)
                    publish(localized)
                } catch {
                    if current() {
                        if !libraryIDs.contains(id) { saveNameRetryAfter[id] = Date().addingTimeInterval(3600) }
                        log(tr("Background name lookup \(id): ", "Background name lookup \(id): ") + error.localizedDescription)
                    }
                }
            }
        }
    }
    func log(_ text: String) {
        eventLog.insert("\(Date().formatted(date: .omitted, time: .standard))  \(text)", at: 0)
        if eventLog.count > 150 { eventLog.removeLast() }
    }
    func fail(_ error: Error) { log(error.localizedDescription); message = Message(title: tr("Operation failed", "Operation failed"), detail: error.localizedDescription) }
    func run(_ title: String, cancellable: Bool = true, logCompletion: Bool = true, onFailure: ((Error) -> Void)? = nil, _ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }; busy = true; progress = title; canCancelOperation = cancellable
        operation = Task {
            defer { busy = false; operation = nil; canCancelOperation = true }
            do { try await work(); if logCompletion { log(title + " · " + tr("done", "done")) } }
            catch is CancellationError { finishImportProgress(tr("Cancelled; import stopped", "Cancelled; import stopped"), cancelled: true); log(tr("Operation cancelled", "Operation cancelled")) }
            catch {
                if let onFailure { log(error.localizedDescription); onFailure(error) }
                else { finishImportProgress(error.localizedDescription, failed: true); fail(error) }
            }
        }
    }
    func cancel() { if canCancelOperation { operation?.cancel() } }
    func savePreferences(migrateLua: Bool = true, stopManifest: Bool = true) {
        do {
            for value in [preferences.steamPath, preferences.macSteamPath, preferences.luaPath, preferences.notProtonPath] where !value.isEmpty {
                guard value.hasPrefix("/") else { throw AppFailure("Directory must be an absolute path; use the selection button on the right") }
            }
            let cdn = preferences.preferredCDN?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard cdn.isEmpty || DownloadSources.validCDN(cdn) else { throw AppFailure("CDN must be a hostname") }
            preferences.preferredCDN = cdn
            let feed = preferences.updateFeed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard feed.isEmpty || AppUpdates.feedURL(feed) != nil else { throw AppFailure("Enter a valid HTTPS update feed") }
            preferences.updateFeed = feed
            if let port = preferences.mcpPort, !(1024...65535).contains(port) {
                throw AppFailure(tr("MCP port must be between 1024 and 65535", "MCP port must be between 1024 and 65535"))
            }
            let saved = preferences, defaults = defaults
            run(tr("Save settings", "Save settings"), cancellable: false) {
                if stopManifest { self.stopManifestMonitor() }
                let result = try await Task.detached { try PreferenceStore.save(saved, defaults: defaults, migrateLua: migrateLua) }.value
                self.savedPaths = saved.applying(to: defaults)
                await self.content.configure(preferredCDN: cdn)
                self.metadata.removeAll(); self.saveNameRetryAfter.removeAll(); self.metadataTask?.cancel(); self.metadataTask = nil; self.metadataGeneration = UUID(); self.refresh()
                self.restartMCP()
                if let result { self.log(self.tr("Lua: copied \(result.copied), identical \(result.identical); original folder retained.", "Lua: copied \(result.copied), identical \(result.identical); original folder retained.")) }
            }
        } catch { fail(error) }
    }
    func restartMCP() {
        mcpServer?.stop()
        mcpServer = nil
        mcpEndpoint = ""
        guard preferences.mcpEnabled == true, !testing else {
            mcpToken = ""
            mcpStatus = tr("Off", "Off")
            return
        }
        do {
            let token = try MCPTokenStore.loadOrCreate(paths: paths)
            mcpToken = token
            let port = preferences.mcpPort ?? Preferences.defaultMCPPort
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
            let server = MCPServer(context: MCPTools.Context(
                paths: paths,
                allowWrites: preferences.mcpAllowWrites == true,
                version: version
            ), port: port, token: token)
            let bound = try server.start()
            mcpServer = server
            mcpEndpoint = "http://127.0.0.1:\(bound)/mcp"
            mcpStatus = tr("Running", "Running")
        } catch {
            mcpStatus = tr("Error: \(error.localizedDescription)", "Error: \(error.localizedDescription)")
            log("MCP: \(error.localizedDescription)")
        }
    }
    func rotateMCPToken() {
        do {
            _ = try MCPTokenStore.rotate(paths: paths)
            restartMCP()
            log(tr("MCP bearer token regenerated", "MCP bearer token regenerated"))
        } catch { fail(error) }
    }
    func copyMCPToken() {
        guard !mcpToken.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(mcpToken, forType: .string)
        log(tr("MCP bearer token copied", "MCP bearer token copied"))
    }
    func copyMCPConfiguration() {
        guard !mcpEndpoint.isEmpty, !mcpToken.isEmpty else { return }
        let snippet = MCPAgentSetup.clientConfiguration(endpoint: mcpEndpoint, token: mcpToken)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
        log(tr("MCP client configuration copied", "MCP client configuration copied"))
    }
    func copyMCPAgentSetup() {
        guard !mcpEndpoint.isEmpty, !mcpToken.isEmpty else { return }
        let allowWrites = mcpServer?.context.allowWrites ?? false
        let prompt = MCPAgentSetup.prompt(endpoint: mcpEndpoint, token: mcpToken, allowWrites: allowWrites)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        log(tr("Agent setup prompt copied", "Agent setup prompt copied"))
    }
    func chooseImport() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ["lua", "zip", "tar", "7z", "rar", "manifest", "bin"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { prepareImport(panel.urls) }
    }
    func prepareImport(_ urls: [URL]) {
        run(tr("Read import files", "Read import files")) {
            let files = try await ArchiveIO.readImport(urls)
            self.pendingImport = ImportSession(plan: try self.service.plan(files))
        }
    }
    func commitImport() {
        guard !busy, let pending = pendingImport else { return }
        run(tr("Import game manifests", "Import game manifests"), logCompletion: false) {
            try Task.checkCancellation()
            if pending.automatic {
                guard pending.complete else {
                    throw AppFailure("Content missing or unverified; complete the check before importing. Library unchanged")
                }
                guard let context = pending.installContext, let appID = pending.plan.documents.first?.appID,
                      try LibraryInstallContext.read(appID: appID, paths: self.paths) == context else {
                    throw AppFailure("Game runtime settings changed; retry the import")
                }
            }
            try self.service.perform(pending.plan); self.pendingImport = nil; self.refresh()
            await self.refreshSteamAfterImport(appID: pending.plan.documents.first?.appID)
            self.offerSaveRecovery(pending.plan.documents.map(\.appID))
        }
    }
    func excludeUnverifiedDLC() {
        guard let session = pendingImport, session.automatic,
              let id = session.plan.documents.first?.appID else { return }
        let excluded = session.unavailableDLC
        guard !excluded.isEmpty else { return }
        pendingImport = nil
        addToLibrary(id, dlc: session.includeDLC, excludingDLC: excluded.union(session.excludedDLC))
    }
    func cancelImport() {
        guard pendingImport != nil else { return }
        pendingImport = nil
        log(tr("Import cancelled; library unchanged", "Import cancelled; library unchanged"))
    }
    func batchLibrary(_ games: [Game], action: LibraryService.BatchAction) {
        guard !games.isEmpty else { return }
        if action == .remove { requestGameRemoval(games); return }
        run(tr("Update selected library entries", "Update selected library entries"), cancellable: false) {
            try self.service.batch(games, action: action)
            self.needsRestart = true; self.refresh()
        }
    }
    func toggle(_ game: Game) {
        run(tr("Update library state", "Update library state")) {
            try self.service.setEnabled(game, enabled: !game.enabled); self.needsRestart = true; self.refresh()
        }
    }
    func remove(_ game: Game) { requestGameRemoval([game]) }
    func export(_ games: [Game]) {
        guard !games.isEmpty else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = games.count == 1 ? "\(games[0].id)-MacSteamTool.zip" : "MacSteamTool-Library.zip"
        panel.allowedContentTypes = [.zip]
        if panel.runModal() == .OK, let url = panel.url {
            run(tr("Export Lua / Manifest / Bin", "Export Lua / Manifest / Bin")) {
                let service = self.service
                try await Task.detached { try service.export(games, to: url) }.value
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }
    func searchGames() {
        guard !busy else { return }
        discoverySearch.search(search, language: language)
    }

    func publicAppInfo(_ id: Int) async throws -> AppInfo {
        if let fetch = libraryInfoFetch { return try await fetch(id) }
        return try await api.appInfo(id)
    }

    func libraryKeys(refresh: Bool) async throws -> [Int: String] {
        if let fetch = libraryKeyFetch { return try await fetch(refresh) }
        return try await content.libraryKeys(preferences: preferences, refresh: refresh)
    }

    func compatibleLibraryInfo(_ id: Int) async throws -> AppInfo {
        if let fetch = libraryInfoFetch { return try await fetch(id) }
        return try await api.compatibilityInfo(id)
    }

    func previewLibraryContentRepair(progress: @escaping (String) async -> Void = { _ in }) async throws -> LibraryContentBulkPreview {
        let keys: [Int: String]
        do { keys = try await libraryKeys(refresh: false) }
        catch is CancellationError { throw CancellationError() }
        catch { keys = [:] }
        return try await LibraryContentBulkRepair.preview(
            paths: paths, sourceKeys: keys,
            appInfo: { try await self.compatibleLibraryInfo($0) },
            progress: progress
        )
    }

    func addToLibrary(_ id: Int, dlc: Bool, excludingDLC: Set<Int> = []) {
        guard !busy, !games.contains(where: { $0.id == id && $0.enabled }) else { return }
        message = nil
        importActivity = LibraryImportActivity(appID: id, title: tr("Preparing check…", "Preparing check…"))
        recordImportProgress(tr("Starting check for AppID \(id)", "Starting check for AppID \(id)"))
        recordImportProgress(dlc ? tr("Scope: main game and DLC", "Scope: main game and DLC") : tr("Scope: main game only", "Scope: main game only"))
        if !excludingDLC.isEmpty { recordImportProgress(tr("Excluded DLC: ", "Excluded DLC: ") + excludingDLC.sorted().map(String.init).joined(separator: ", ")) }
        run(tr("Add to library", "Add to library"), logCompletion: false) {
            await Task.yield()
            let preferences = self.preferences
            let context = try LibraryInstallContext.read(appID: id, paths: self.paths)
            let result = try await AutomaticLibraryImport.resolve(appID: id, includeDLC: dlc, excludingDLC: excludingDLC, skipUnavailableDLC: true, context: context, appInfo: { try await self.publicAppInfo($0) }, cachedKeys: {
                try await self.libraryKeys(refresh: false)
            }, steamCachedKeys: { missing in
                try SteamLibrary.cachedDepotKeys(missing, paths: self.paths)
            }, refreshKeys: {
                try await self.libraryKeys(refresh: true)
            }, remote: {
                if let fetch = self.remotePackageFetch { return try await fetch(id, preferences) }
                return try await RemoteLuaPackage.fetch(appID: id, preferences: preferences,
                    progress: { self.recordImportProgress($0) })
            }, remoteFallbacks: self.libraryPackageFallbacks(id), contentUpdate: { self.importActivity?.content = $0 },
               progress: { self.recordImportProgress($0) })
            try Task.checkCancellation()
            guard try LibraryInstallContext.read(appID: id, paths: self.paths) == context else {
                throw AppFailure("Game runtime settings changed; retry the import")
            }
            for note in result.notes { self.recordImportProgress(note) }
            self.recordImportProgress(self.tr("Preparing import preview and checking compatibility…", "Preparing import preview and checking compatibility…"))
            var plan = try self.service.plan(result.files)
            plan.warnings = Array(Set(plan.warnings + result.warnings)).sorted()
            self.importActivity?.content = result.content
            for warning in plan.warnings { self.recordImportProgress(warning) }
            self.recordImportProgress(self.tr("Checks finished; awaiting confirmation in import preview", "Checks finished; awaiting confirmation in import preview"))
            self.pendingImport = ImportSession(plan: plan, automatic: true, complete: result.complete, notes: result.notes,
                includeDLC: dlc, excludedDLC: excludingDLC.union(result.skippedDLC), checkLog: self.importActivity?.logs ?? [], content: result.content, installContext: context)
            self.importActivity = nil
            self.log(result.complete
                ? self.tr("Awaiting import confirmation; library unchanged", "Awaiting import confirmation; library unchanged")
                : self.tr("Content missing or unverified; not added to library", "Content missing or unverified; not added to library"))
        }
    }
    func generate(_ id: Int, dlc: Bool, existing: Game? = nil) {
        if existing == nil { addToLibrary(id, dlc: dlc); return }
        run(tr("Generate game manifest", "Generate game manifest")) {
            let generated = try await self.content.generate(id: id, includeDLC: dlc, preferences: self.preferences, appInfo: { try await self.publicAppInfo($0) }, appendingTo: existing?.luaURL) { text in
                await MainActor.run { self.progress = text }
            }
            try Task.checkCancellation()
            let file = ImportFile(name: "\(id).lua", data: Data(generated.lua.utf8))
            var plan = try self.service.plan([file]); plan.warnings += generated.warnings
            self.pendingImport = ImportSession(plan: plan)
        }
    }
    func launchSteam() {
        guard !testing, !busy else { return }
        pendingSteamLaunch = .client
        reconcileRuntimePreparation()
    }
    func launchPreparedSteam(at application: URL? = nil) async throws {
        if let task = automaticAchievementsTask { await task.value }
        if preferences.automaticallyPrepareAchievements != false && !steamRunning {
            publishAutomaticAchievements(try await AutomaticAchievements.process(paths: paths) { _ in })
        }
        if let task = automaticCompatibilityTask { await task.value }
        let report = try await AutomaticCompatibility.process(paths: paths) { id in try await self.api.compatibilityInfo(id) }
        publishAutomaticCompatibility(report)
        try await openSteamApplication(application ?? OneClickSetup.resolveSteamPath(paths).steamApp, nil, paths)
    }
    func reconcileAutomaticCompatibility(force: Bool = false) {
        guard !testing, !busy, automaticCompatibilityTask == nil,
              force || Date().timeIntervalSince(automaticCompatibilityChecked) >= 3 else { return }
        automaticCompatibilityChecked = Date()
        let pendingPaths = paths
        automaticCompatibilityTask = Task {
            defer { automaticCompatibilityTask = nil }
            do {
                let report = try await AutomaticCompatibility.process(paths: pendingPaths, force: force) { id in try await self.api.compatibilityInfo(id) }
                guard paths.steam == pendingPaths.steam, paths.data == pendingPaths.data, paths.config == pendingPaths.config else { return }
                automaticCompatibilityError = ""; publishAutomaticCompatibility(report)
            } catch {
                let text = error.localizedDescription
                automaticCompatibilityStatus = text
                if automaticCompatibilityError != text { log(text); automaticCompatibilityError = text }
            }
        }
    }
    private func publishAutomaticCompatibility(_ report: AutomaticCompatibility.Report) {
        automaticCompatibilityWaiting = report.waitingForSteam
        var messages: [String] = []
        func ids(_ list: [Int]) -> String { list.map(String.init).joined(separator: ", ") }
        if !report.applied.isEmpty {
            let text = tr("Selected translation backend applied automatically: ", "Selected translation backend applied automatically: ") + ids(report.applied)
            log(text); messages.append(text)
        }
        if !report.waitingForSteam.isEmpty {
            needsRestart = true
            messages.append(tr("Windows-only content detected; applies when Steam exits: ", "Windows-only content detected; applies when Steam exits: ") + ids(report.waitingForSteam))
        }
        if !report.waitingForTool.isEmpty { messages.append(tr("Choose a game translation backend: ", "Choose a game translation backend: ") + ids(report.waitingForTool)) }
        if !report.unresolved.isEmpty { messages.append(tr("Platform data incomplete; settings preserved, retry pending: ", "Platform data incomplete; settings preserved, retry pending: ") + ids(report.unresolved)) }
        automaticCompatibilityStatus = messages.joined(separator: "\n")
    }
    func restartSteam() {
        guard !testing else { log("Test environment: not restarting real Steam"); return }
        run(tr("Restart Steam", "Restart Steam")) {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.valvesoftware.steam") { app.terminate() }
            for _ in 0..<30 {
                if !self.steamRunning { break }
                try await Task.sleep(for: .milliseconds(500))
            }
            guard !self.steamRunning else { throw AppFailure("Steam is still running; finish the game or handle its quit confirmation") }
            self.pendingSteamLaunch = .client; self.needsRestart = false
        }
    }
    func launchGame(_ game: Game) {
        guard !testing, !busy, game.installed != nil else { return }
        pendingSteamLaunch = .game(game.id)
        reconcileRuntimePreparation()
    }
    func launchPreparedGame(_ appID: Int, at application: URL) async throws {
        if let task = automaticCompatibilityTask { await task.value }
        let report = try await AutomaticCompatibility.process(paths: paths) { id in try await self.api.compatibilityInfo(id) }
        publishAutomaticCompatibility(report)
        guard !report.waitingForSteam.contains(appID) else { throw AppFailure("Restart Steam to apply the game's compatibility settings") }
        try await openSteamURL(URL(string: "steam://rungameid/\(appID)")!, at: application)
    }
    /// Deliver a Steam URL only after the client has finished signing in. Opening
    /// Steam with a URL while it is still booting can make Steam reject the URL
    /// or exit during login; start the client first, wait for login completion,
    /// then hand the URL to the running client.
    func openSteamURL(_ url: URL, at application: URL) async throws {
        if isSteamReady(paths) {
            try await openSteamApplication(application, url, paths)
            return
        }
        try await openSteamApplication(application, nil, paths)
        guard await waitForSteamReady(paths) else {
            throw AppFailure(tr("Steam did not finish opening. Wait for Steam to finish updating or signing in, then try again.", "Steam did not finish opening. Wait for Steam to finish updating or signing in, then try again."))
        }
        try await openSteamApplication(application, url, paths)
    }
    func installGame(_ game: Game) {
        guard game.installed == nil else { return }
        openSteamClientURL("steam://install/\(game.id)")
    }
    func wineTool(_ game: Game, command: String) {
        guard !testing else { log("Test environment: not starting Wine tools"); return }
        do { runningTools.append(try WineLaunch.prepare(appID: game.id, command: command, paths: paths).launch(log: paths.data.appendingPathComponent("Logs/wine-\(game.id).log"))) }
        catch { fail(error) }
    }
    func backupSave(_ save: SaveLocation) {
        guard !busy else { return }
        let preferred = saveManagerState.options(for: save.appID).backupDirectory
        if !preferred.isEmpty { performSaveBackup(save, parent: URL(fileURLWithPath: preferred)); return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = tr("Choose backup location", "Choose backup location")
        if panel.runModal() == .OK, let dir = panel.url {
            performSaveBackup(save, parent: dir)
        }
    }
    func restoreSave(_ save: SaveLocation, backup: URL? = nil) {
        guard !busy else { return }
        guard !steamRunning else { fail(AppFailure("Quit the game and Steam before restoring saves")); return }
        let source: URL
        if let backup { source = backup }
        else {
            let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
            panel.prompt = tr("Choose a verified backup", "Choose a verified backup")
            guard panel.runModal() == .OK, let selected = panel.url else { return }; source = selected
        }
        run(tr("Restore saves", "Restore saves"), cancellable: false) {
            guard !self.steamRunning else { throw AppFailure("Quit the game and Steam before restoring saves") }
            let sums = try await Task.detached { try Saves.verifyBackup(source) }.value
            let alert = NSAlert(); alert.messageText = self.tr("Restore this save backup?", "Restore this save backup?")
            alert.informativeText = "\(sums.count) files\n\(source.path)\n→ \(save.url.path)\n\n" + self.tr("Current destination files will be backed up before replacement. Make sure the game is closed.", "Current destination files will be backed up before replacement. Make sure the game is closed.")
            alert.addButton(withTitle: self.tr("Restore", "Restore")); alert.addButton(withTitle: self.tr("Cancel", "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            guard !self.steamRunning else { throw AppFailure("Steam started; saves were not restored") }
            let root = self.paths.data.appendingPathComponent("SaveBackups")
            let result = try await Task.detached { try Saves.restore(source, to: save.url, backupRoot: root) }.value
            self.log("Restored \(result.files) verified files")
            var warning: String?
            if let previous = result.previousBackup { warning = await self.recordSaveBackup(save, directory: previous, reason: "before-restore") }
            self.saveManagerStatus = self.tr("Restored and verified \(result.files) files.", "Restored and verified \(result.files) files.") + (warning.map { "\n" + $0 } ?? "")
            self.refresh()
        }
    }
    func clearSave(_ save: SaveLocation) {
        guard !busy else { return }
        guard !steamRunning else { fail(AppFailure("Quit the game and Steam before clearing saves")); return }
        let alert = NSAlert(); alert.messageText = tr("Back up and clear this save folder?", "Back up and clear this save folder?")
        alert.informativeText = save.url.path + "\n\n" + tr("Files are removed only after a verified backup. Progress resets; Steam Cloud may download existing saves again. Make sure the game is closed.", "Files are removed only after a verified backup. Progress resets; Steam Cloud may download existing saves again. Make sure the game is closed.")
        alert.addButton(withTitle: tr("Back up and clear", "Back up and clear")); alert.addButton(withTitle: tr("Cancel", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run(tr("Back up and clear saves", "Back up and clear saves"), cancellable: false) {
            guard !self.steamRunning else { throw AppFailure("Quit the game and Steam first") }
            let root = self.paths.data.appendingPathComponent("SaveBackups")
            let result = try await Task.detached { try Saves.clear(save.url, backupRoot: root) }.value
            var warning: String?
            if let previous = result.previousBackup { warning = await self.recordSaveBackup(save, directory: previous, reason: "before-clear") }
            self.saveManagerStatus = self.tr("Selected folder backed up and cleared.", "Selected folder backed up and cleared.") + (warning.map { "\n" + $0 } ?? self.tr(" Restore it from this game's backup history.", " Restore it from this game's backup history."))
            self.refresh()
        }
    }
    func restore(_ record: BackupRecord, appIDs: [Int]? = nil) {
        run(tr("Restore backup", "Restore backup")) {
            guard !self.steamRunning else { throw AppFailure("Quit Steam before restoring configuration") }
            try self.service.restoreBackup(record, appIDs: appIDs)
            self.needsRestart = true; self.refresh()
            if let ids = try appIDs ?? self.service.restoreGameIDs(record) { self.offerSaveRecovery(ids) }
        }
    }
    func switchAccount(_ account: SteamAccount) {
        run(tr("Switch local account", "Switch local account")) {
            guard !self.steamRunning else { throw AppFailure("Quit Steam before switching local accounts") }
            try Accounts.select(account, paths: self.paths); self.refresh(); self.pendingSteamLaunch = .client
        }
    }
    func fetchSelectedManifest(depot: Int, manifest: String, source: String? = nil, template: String? = nil, fallbacks: Bool? = nil) async throws -> Data {
        let selected = source ?? preferences.manifestSource ?? "code"
        if let manifestFetch { return try await manifestFetch(depot, manifest, selected) }
        if selected == "hub" {
            guard let key = try hubCredentialLoad() else { throw AppFailure("Save a ManifestHub API key first") }
            return try await ManifestHub.fetch(depot: depot, manifest: manifest, credential: key)
        }
        return try await content.fetchManifest(depot: depot, manifest: manifest, template: template ?? preferences.manifestURL, fallbacks: fallbacks ?? (preferences.manifestFallbacks != false))
    }
    func repairManifest(depot: Int, manifest: String) {
        run(tr("Download and verify manifest", "Download and verify manifest")) {
            let data = try await self.fetchSelectedManifest(depot: depot, manifest: manifest)
            try SteamManifest.validate(data, depot: depot, manifest: manifest)
            let url = self.paths.depotCache.appendingPathComponent("\(depot)_\(manifest).manifest")
            try FileTransaction(backupRoot: self.paths.backups).apply([(url, data)], reason: "Download Manifest \(depot)")
            self.refresh()
        }
    }
    var achievementChanges: [AchievementChange] {
        let original = Dictionary(uniqueKeysWithValues: originalAchievements.map { ($0.id, $0.achieved) })
        return achievements.compactMap { row in
            guard let old = original[row.id], old != row.achieved else { return nil }
            return AchievementChange(id: row.id, expected: old, achieved: row.achieved)
        }
    }
    func openAchievementEditor(for game: Game) {
        guard !busy else { return }
        clearAchievementDraft()
        achievementGame = game
    }
    private func clearAchievementDraft() {
        loadedAchievementApp = nil
        achievements = []
        originalAchievements = []
        achievementStatus = ""
        achievementBackend = "steam"
    }
    func invertAchievements() {
        guard !busy else { return }
        for index in achievements.indices { achievements[index].achieved.toggle() }
    }
    private func applyAchievementResponse(_ response: AchievementResponse, for id: Int) {
        guard achievementGame?.id == id else { return }
        achievements = response.achievements
        originalAchievements = response.achievements
        loadedAchievementApp = id
        achievementBackend = response.backend ?? "steam"
        achievementProgress[id] = (achievements.filter(\.achieved).count, achievements.count)
    }
    func readAchievements() {
        guard let id = achievementGame?.id, !busy, achievementChanges.isEmpty else { return }
        clearAchievementDraft()
        run(tr("Read Steam achievements", "Read Steam achievements"), onFailure: { self.achievementStatus = $0.localizedDescription }) {
            guard !self.testing, self.steamRunning else { throw AppFailure("Sign in to native Steam first; the fixture environment does not connect to real accounts") }
            var request = AchievementRequest(appID: id, library: self.paths.steam.appendingPathComponent("Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib").path)
            if AchievementRepair.enabled(appID: id, paths: self.paths) { request.compatibilityRoot = self.paths.data.path }
            let worker = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/MacSteamToolWorker")
            let response = try await AchievementWorker.run(request, executable: worker)
            self.applyAchievementResponse(response, for: id)
            self.achievementStatus = response.backend == "compatibility" ? self.tr("Loaded this account's compatibility records", "Loaded this account's compatibility records") : self.tr("Loaded current Steam state", "Loaded current Steam state")
        }
    }
    func repairAchievements() {
        guard let id = achievementGame?.id, !busy else { return }
        run(tr("Initialize compatible achievements", "Initialize compatible achievements"), onFailure: { self.achievementStatus = $0.localizedDescription }) {
            guard !self.testing, self.steamRunning else { throw AppFailure("Start Steam and sign in first") }
            try await AchievementRepair.prepare(appID: id, paths: self.paths, worker: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/MacSteamToolWorker"))
            self.achievementStatus = self.tr("Schema ready. Restart Steam, then load achievements. Compatibility records use this account's local/configured statistics storage.", "Schema ready. Restart Steam, then load achievements. Compatibility records use this account's local/configured statistics storage.")
        }
    }
    func saveAchievements() {
        guard let id = loadedAchievementApp, id == achievementGame?.id, !busy, !achievementChanges.isEmpty else { return }
        let changes = achievementChanges
        let compatible = achievementBackend == "compatibility"
        let alert = NSAlert(); alert.messageText = compatible ? tr("Save compatibility achievements?", "Save compatibility achievements?") : tr("Save achievement changes to Steam?", "Save achievement changes to Steam?")
        alert.informativeText = "App \(id) · \(changes.count) " + (compatible ? tr("changes. The local record will be reread and verified; this does not mean Valve account servers accepted it.", "changes. The local record will be reread and verified; this does not mean Valve account servers accepted it.") : tr("changes. Saved status requires a successful Steam callback.", "changes. Saved status requires a successful Steam callback."))
        alert.addButton(withTitle: compatible ? tr("Save compatibility record", "Save compatibility record") : tr("Save to Steam", "Save to Steam")); alert.addButton(withTitle: tr("Cancel", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run(tr("Save Steam achievements", "Save Steam achievements"), onFailure: { self.achievementStatus = $0.localizedDescription }) {
            guard !self.testing, self.steamRunning else { throw AppFailure("Steam is not running; cannot write changes") }
            let snapshot = self.paths.data.appendingPathComponent("AchievementBackups/\(id)-\(UUID().uuidString).json")
            try FileStore.json(self.originalAchievements, to: snapshot)
            var request = AchievementRequest(appID: id, library: self.paths.steam.appendingPathComponent("Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib").path, changes: changes)
            if compatible { request.compatibilityRoot = self.paths.data.path }
            let response = try await AchievementWorker.run(request, executable: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/MacSteamToolWorker"))
            guard response.stored else { throw AppFailure("Steam did not confirm the save; reread to confirm its state") }
            self.applyAchievementResponse(response, for: id)
            self.achievementStatus = response.backend == "compatibility" ? self.tr("Compatibility record saved, reread and verified; not a Valve server acknowledgement", "Compatibility record saved, reread and verified; not a Valve server acknowledgement") : self.tr("Steam acknowledged that the changes were stored", "Steam acknowledged that the changes were stored")
        }
    }
    func stopManifestMonitor(source: String? = nil) {
        if source == nil || source == "code" { monitorTask?.cancel(); monitorTask = nil; monitorRunning = false; monitorStatus = tr("Stopped", "Stopped") }
        if source == nil || source == "hub" { hubMonitorTask?.cancel(); hubMonitorTask = nil; hubMonitorRunning = false; hubMonitorStatus = tr("Stopped", "Stopped") }
    }
    private func publishMonitor(_ source: String, status: String? = nil, running: Bool? = nil, completed: Int? = nil, failed: Int? = nil) {
        if source == "hub" {
            if let status { hubMonitorStatus = status }; if let running { hubMonitorRunning = running }
            if let completed { hubMonitorCompleted = completed }; if let failed { hubMonitorFailed = failed }
        } else {
            if let status { monitorStatus = status }; if let running { monitorRunning = running }
            if let completed { monitorCompleted = completed }; if let failed { monitorFailed = failed }
        }
    }
    func startManifestMonitor(source requested: String? = nil) {
        let source = requested ?? preferences.manifestSource ?? "code"
        guard !(source == "hub" ? hubMonitorRunning : monitorRunning) else { return }
        let p = paths, template = preferences.manifestURL, fallbacks = preferences.manifestFallbacks != false
        do {
            if source == "hub" {
                guard let key = try hubCredentialLoad(), key.expiry > Date() else { throw AppFailure("Save a valid ManifestHub key first") }
            }
            var tail = try ContentLogTail(url: p.steam.appendingPathComponent("logs/content_log.txt"))
            stopManifestMonitor(source: source == "hub" ? "code" : "hub")
            publishMonitor(source, status: tr("Watching new requests; retry the download in Steam", "Watching new requests; retry the download in Steam"), running: true, completed: 0, failed: 0)
            let task = Task {
                var completed = 0, failed = 0
                do {
                    while !Task.isCancelled {
                        for request in try tail.poll() {
                            try Task.checkCancellation()
                            guard self.games.contains(where: { $0.id == request.app && $0.enabled }) else { tail.allowRetry(request); continue }
                            let target = p.depotCache.appendingPathComponent(request.key + ".manifest")
                            if let existing = try? FileStore.read(target), (try? SteamManifest.validate(existing, depot: request.depot, manifest: request.manifest)) != nil { continue }
                            self.publishMonitor(source, status: "App \(request.app) · Depot \(request.depot)")
                            do {
                                let data = try await self.fetchSelectedManifest(depot: request.depot, manifest: request.manifest, source: source, template: template, fallbacks: fallbacks)
                                try Task.checkCancellation()
                                try SteamManifest.validate(data, depot: request.depot, manifest: request.manifest)
                                // The other monitor may already have fulfilled the same request.
                                if (try? FileStore.read(target)) != data {
                                    try FileTransaction(backupRoot: p.backups).apply([(target, data)], reason: "\(source) watcher repaired Manifest \(request.depot)")
                                }
                                completed += 1; self.publishMonitor(source, completed: completed)
                                self.log("\(source) Manifest \(request.key) · " + self.tr("Verified and saved; retry Steam download", "Verified and saved; retry Steam download"))
                            } catch is CancellationError { throw CancellationError() }
                            catch {
                                if Task.isCancelled { throw CancellationError() }
                                tail.allowRetry(request)
                                failed += 1; self.publishMonitor(source, failed: failed)
                                self.log("\(source) Manifest \(request.key) · \(error.localizedDescription)")
                                if source == "hub", let hubError = error as? ManifestHubFailure, hubError.stopsMonitor { throw error }
                            }
                            try await Task.sleep(for: .milliseconds(800))
                        }
                        self.publishMonitor(source, status: self.tr("Watching new requests", "Watching new requests"))
                        try await Task.sleep(for: .milliseconds(500))
                    }
                } catch is CancellationError { }
                catch { self.publishMonitor(source, status: error.localizedDescription, running: false); self.log(error.localizedDescription) }
            }
            if source == "hub" { hubMonitorTask = task } else { monitorTask = task }
        } catch { fail(error) }
    }
    func openSteamClientURL(_ string: String) {
        guard !testing, let url = URL(string: string), url.scheme == "steam" else { return }
        pendingSteamLaunch = .url(url)
        reconcileRuntimePreparation()
    }
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func openFolder(_ url: URL) {
        guard FileStore.fm.fileExists(atPath: url.path) else { message = Message(title: tr("Folder does not exist", "Folder does not exist"), detail: url.path); return }
        NSWorkspace.shared.open(url)
    }
    func openCompanion(_ name: String) {
        let path = URL(fileURLWithPath: "/Applications/\(name).app")
        guard FileStore.fm.fileExists(atPath: path.path) else { fail(AppFailure("Not found \(name).app; install the application first")); return }; NSWorkspace.shared.open(path)
    }
}
