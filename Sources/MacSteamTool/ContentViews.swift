import SwiftUI
import AppKit
import MacSteamToolCore

struct ImportPreview: View {
    @EnvironmentObject var model: AppModel
    var session: ImportSession
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SheetHeader(canClose: !model.busy, onClose: model.closeImportWorkflow) {
                Image(systemName: "tray.and.arrow.down.fill").font(.title2).foregroundStyle(Palette.accent)
                VStack(alignment: .leading, spacing: 4) { Text(model.tr("Import preview", "Import preview")).font(.title2.bold()); Text("\(session.plan.documents.count) " + model.tr("games", "games") + " · \(session.plan.files.count) " + model.tr("files", "files")).foregroundStyle(.secondary) }
                Spacer()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if session.automatic {
                        Label(session.complete ? model.tr("Awaiting confirmation; not yet imported", "Awaiting confirmation; not yet imported") : model.tr("Content missing or unverified; complete the check before importing", "Content missing or unverified; complete the check before importing"), systemImage: "info.circle").foregroundStyle(Palette.amber)
                        ForEach(session.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    }
                    ForEach(session.plan.documents, id: \.appID) { doc in
                        Panel(padding: 14) {
                            Text(doc.name.isEmpty ? "App \(doc.appID)" : doc.name).font(.headline)
                            Text("AppID \(String(doc.appID)) · \(doc.depots.count) depots · \(doc.dlcIDs.count) DLC").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !session.plan.replacing.isEmpty {
                        Label(model.tr("These files will be backed up and replaced", "These files will be backed up and replaced"), systemImage: "clock.arrow.circlepath").font(.headline)
                        Text(session.plan.replacing.joined(separator: "\n")).font(.system(size: 11, design: .monospaced))
                    }
                    if !session.plan.warnings.isEmpty || !session.content.isEmpty {
                        Label(model.tr("Compatibility and content notes", "Compatibility and content notes"), systemImage: "exclamationmark.triangle").foregroundStyle(Palette.amber).font(.headline)
                        ImportContentList(items: session.content)
                        ForEach(Array(session.plan.warnings.enumerated()), id: \.offset) { _, warning in Text("• " + warning).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                    ImportCheckLog(lines: session.checkLog)
                    Label(model.tr("After import, Windows games use your selected translation backend. You will be prompted if Steam needs to restart; individual choices are preserved.", "After import, Windows games use your selected translation backend. You will be prompted if Steam needs to restart; individual choices are preserved."), systemImage: "arrow.triangle.branch").font(.caption).foregroundStyle(.secondary)
                    Text(model.tr("Original Lua files are retained and game configuration is managed automatically. Changed files are backed up for restoration.", "Original Lua files are retained and game configuration is managed automatically. Changed files are backed up for restoration.")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Button(model.tr("Cancel", "Cancel")) { model.cancelImport() }.disabled(model.busy).keyboardShortcut(.cancelAction)
                Spacer()
                if session.automatic && !session.unavailableDLC.isEmpty {
                    Button(model.tr("Exclude unverified optional DLC and recheck", "Exclude unverified optional DLC and recheck")) { model.excludeUnverifiedDLC() }.disabled(model.busy)
                }
                Button(model.tr("Import and enable", "Import and enable")) { model.commitImport() }.buttonStyle(.borderedProminent).disabled(model.busy || (session.automatic && !session.complete)).keyboardShortcut(.defaultAction)
            }
        }.padding(28).frame(width: 820, height: 720)
    }
}

struct GameDetailView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let game: Game
    @ViewState<String> private var tab = "overview"
    @ViewState<String> private var lua = ""
    @ViewState<String> private var original = ""
    @ViewState<AppInfo?> private var info: AppInfo?
    @ViewState<String> private var workshopStatus = ""
    @ViewState<String> private var contentRepairStatus = ""
    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(onClose: { dismiss() }) {
                Cover(id: game.id, name: game.name, height: 76).frame(width: 162).clipShape(RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 8) { Text(game.name).font(.system(size: 22, weight: .bold)); Text("AppID \(String(game.id)) · \(game.source)").font(.caption).foregroundStyle(.secondary) }
                Spacer()
            }.padding(24)
            Picker("", selection: $tab) { Text(model.tr("Overview", "Overview")).tag("overview"); Text("DLC / Depots").tag("dlc"); Text("Lua").tag("lua") }.pickerStyle(.segmented).padding(.horizontal, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if tab == "overview" { overview }
                    else if tab == "dlc" { depotView }
                    else { luaView }
                }.padding(24)
            }
            Divider()
            HStack {
                if game.source != "Steam" { Button(model.tr("Remove game…", "Remove game…"), role: .destructive) { model.requestGameRemoval([game]); dismiss() } }
                Spacer(); Button(model.tr("Export", "Export")) { model.export([game]) }
                if game.source != "Steam" { Button(game.enabled ? model.tr("Disable", "Disable") : model.tr("Enable", "Enable")) { model.toggle(game); dismiss() }.disabled(model.busy) }
                if game.installed == nil {
                    Button(model.tr("Download / Install", "Download / Install")) { model.installGame(game) }.buttonStyle(.borderedProminent).disabled(model.busy)
                } else {
                    Button(model.tr("Launch game", "Launch game")) { model.launchGame(game) }.buttonStyle(.borderedProminent).disabled(model.busy)
                }
            }.padding(20)
        }.frame(width: 780, height: 650)
            .presentSteamWebLinks()
            .task {
                do { let (config, _) = try model.service.configSnapshot(); lua = try game.luaURL.map { try FileStore.text($0) } ?? config.lua(for: game.id); original = lua }
                catch { model.fail(error) }
            }

    }
    private var overview: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let installed = game.installed { GameStartupPanel(game: installed) }
            Panel {
                InfoLine(title: model.tr("Library state", "Library state"), value: game.enabled ? model.tr("Enabled in macSteam", "Enabled in macSteam") : model.tr("Not enabled", "Not enabled"))
                InfoLine(title: model.tr("Installation", "Installation"), value: game.installed == nil ? model.tr("No local installation found", "No local installation found") : model.tr("Installed", "Installed"))
                InfoLine(title: "BuildID", value: game.installed?.buildID ?? "—")
                InfoLine(title: "Lua", value: game.luaURL?.path ?? model.tr("From macSteam configuration", "From macSteam configuration"))
                if let installed = game.installed { InfoLine(title: model.tr("Game folder", "Game folder"), value: installed.folder.path) }
            }
            HStack {
                Button(model.tr("Steam details", "Steam details")) { model.openSteamClientURL("steam://nav/games/details/\(game.id)") }
                GameStoreLink(title: model.tr("Store page", "Store page"), appID: game.id)
                Button(model.tr("Manage achievements", "Manage achievements")) { model.openAchievementEditor(for: game); dismiss() }.disabled(model.busy)
                SaveManagerShortcut(appID: game.id)
                if let folder = game.installed?.folder { Button(model.tr("Game files", "Game files")) { model.openFolder(folder) } }
                Button(model.tr("Manage containers", "Manage containers")) { model.containerAppID = game.id; model.page = .containers; dismiss() }
            }
            if game.enabled {
                Panel {
                    HStack {
                        Text(model.tr("Game content keys", "Game content keys")).font(.subheadline.bold())
                        Spacer()
                        Button(model.tr("Repair content keys", "Repair content keys")) {
                            model.run(model.tr("Repair game content keys", "Repair game content keys")) {
                                do {
                                    let keys = (try? await model.libraryKeys(refresh: false)) ?? [:]
                                    let result = try await LibraryContentRepair.repair(appID: game.id, paths: model.paths, sourceKeys: keys, refreshKeys: {
                                        try await model.libraryKeys(refresh: true)
                                    }, appInfo: { try await model.publicAppInfo($0) })
                                    if result.backup != nil { model.needsRestart = true }
                                    model.refresh()
                                    if result.backup == nil {
                                        contentRepairStatus = model.tr("Required content keys are already present for this platform.", "Required content keys are already present for this platform.")
                                    } else {
                                        contentRepairStatus = model.tr("Missing depot keys added and backed up: ", "Missing depot keys added and backed up: ") + result.addedDepotIDs.map(String.init).joined(separator: ", ") + model.tr(". Exit games, restart Steam, then retry the download.", ". Exit games, restart Steam, then retry the download.")
                                    }
                                } catch {
                                    contentRepairStatus = error.localizedDescription
                                    throw error
                                }
                            }
                        }.disabled(model.busy)
                    }
                    Text(model.tr("Checks the enabled base game's platform depots against metadata and adds only missing keys from the local key cache. Existing keys and settings are preserved.", "Checks the enabled base game's platform depots against metadata and adds only missing keys from the local key cache. Existing keys and settings are preserved.")).font(.caption).foregroundStyle(.secondary)
                    if !contentRepairStatus.isEmpty { Text(contentRepairStatus).font(.caption).textSelection(.enabled) }
                }
                Panel {
                    HStack {
                        Text(model.tr("Workshop downloads", "Workshop downloads")).font(.subheadline.bold())
                        Spacer()
                        Button(model.tr("Repair Workshop key", "Repair Workshop key")) {
                            model.run(model.tr("Repair Workshop depot key", "Repair Workshop depot key")) {
                                do {
                                let record = try WorkshopKeys.repair(appID: game.id, paths: model.paths)
                                if record != nil { model.needsRestart = true }
                                model.refresh()
                                workshopStatus = record == nil ? model.tr("Key already present. Restart Steam if it was recently repaired; check Workshop logs if downloads still fail.", "Key already present. Restart Steam if it was recently repaired; check Workshop logs if downloads still fail.") : model.tr("Lua and macSteam configuration backed up and repaired. Exit games, restart Steam, then retry in Downloads; Steam reports the download result.", "Lua and macSteam configuration backed up and repaired. Exit games, restart Steam, then retry in Downloads; Steam reports the download result.")
                                if let url = game.luaURL { lua = try FileStore.text(url); original = lua }
                                } catch { workshopStatus = error.localizedDescription; throw error }
                            }
                        }.disabled(model.busy || lua != original)
                    }
                    Text(model.tr("For subscribed downloads reporting a missing decryption key. Uses this game's Lua or local key cache; preserves subscriptions and existing mods.", "For subscribed downloads reporting a missing decryption key. Uses this game's Lua or local key cache; preserves subscriptions and existing mods.")).font(.caption).foregroundStyle(.secondary)
                    if !workshopStatus.isEmpty { Text(workshopStatus).font(.caption).textSelection(.enabled) }
                }
            }
            if !game.warnings.isEmpty { Panel { ForEach(Array(game.warnings.enumerated()), id: \.offset) { _, warning in Label(warning, systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(Palette.amber).padding(.vertical, 3) } } }
        }
    }
    private var depotView: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(model.tr("DLC and depot data", "DLC and depot data")).font(.headline); Spacer()
                Button(model.tr("Query latest", "Query latest")) {
                    model.run(model.tr("Query DLC and depots", "Query DLC and depots")) { info = try await model.api.appInfo(game.id) }
                }.disabled(model.busy)
                Button(model.tr("Complete DLC…", "Complete DLC…")) { dismiss(); model.generate(game.id, dlc: true, existing: game) }.disabled(model.busy)
            }
            if let info {
                ForEach(info.depots) { depot in
                    Panel(padding: 12) {
                        HStack { Text("Depot \(String(depot.id))").font(.system(size: 12, weight: .semibold, design: .monospaced)); Pill(text: depot.os); Spacer(); Text(depot.manifest.isEmpty ? "—" : depot.manifest).font(.system(size: 10, design: .monospaced)) }
                    }
                }
                Text("DLC · \(info.dlc.count)").font(.headline)
                ForEach(info.dlc, id: \.self) { id in HStack { Text("AppID \(String(id))"); Spacer(); Pill(text: game.dlcIDs.contains(id) ? model.tr("In manifest", "In manifest") : model.tr("Missing", "Missing"), color: game.dlcIDs.contains(id) ? Palette.green : Palette.amber) }.font(.system(size: 12)) }
            } else { Text(model.tr("Query to compare this Lua file with Steam's published data.", "Query to compare this Lua file with Steam's published data.")).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
    }
    private var luaView: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextEditor(text: $lua).font(.system(size: 11, design: .monospaced)).frame(minHeight: 270).border(.secondary.opacity(0.15))
            HStack {
                Menu(model.tr("Write version pins to Lua", "Write version pins to Lua")) {
                    Button(model.tr("Use installed versions", "Use installed versions")) {
                        do { guard let depots = game.installed?.depots, !depots.isEmpty else { throw AppFailure("No installed depot manifests found") }; lua = try LuaDocument.parse(lua, suggestedID: game.id).pinning(depots).raw } catch { model.fail(error) }
                    }
                    Button(model.tr("Use latest public versions", "Use latest public versions")) {
                        model.run(model.tr("Query versions", "Query versions")) { let info = try await model.api.appInfo(game.id); lua = try LuaDocument.parse(lua, suggestedID: game.id).pinning(Dictionary(uniqueKeysWithValues: info.depots.filter { !$0.manifest.isEmpty }.map { ($0.id, $0.manifest) })).raw }
                    }
                    Button(model.tr("Remove version pins", "Remove version pins")) { do { lua = try LuaDocument.parse(lua, suggestedID: game.id).pinning(nil).raw } catch { model.fail(error) } }
                }
                Spacer()
                Button(model.tr("Save and sync", "Save and sync")) {
                    model.run(model.tr("Save Lua", "Save Lua")) { try model.service.saveLua(lua, game: game); original = lua; model.needsRestart = true; model.refresh() }
                }.buttonStyle(.borderedProminent).disabled(lua == original || model.busy)
            }
            Text(model.tr("Version pins require the MacSteamTool Manifest extension and the matching cached manifest. Supports the public branch on ARM64 Steam build 1792618285. Refreshes within about one second; stop and retry an active download.", "Version pins require the MacSteamTool Manifest extension and the matching cached manifest. Supports the public branch on ARM64 Steam build 1792618285. Refreshes within about one second; stop and retry an active download.")).font(.system(size: 11)).foregroundStyle(Palette.amber)
        }
    }
}

struct ManifestPage: View {
    @EnvironmentObject var model: AppModel
    @ViewState<String> private var depot = ""
    @ViewState<String> private var manifest = ""
    @ViewState<Bool> private var showsTools = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(title: model.tr("Manifest manager", "Manifest manager"), subtitle: model.tr("Browse local manifests by game. Expand a game to see its files.", "Browse local manifests by game. Expand a game to see its files.")) {
                Button(model.tr("Open cache folder", "Open cache folder")) { model.openFolder(model.paths.depotCache) }
                Button(model.tr("Import files", "Import files")) { model.chooseImport() }.buttonStyle(.borderedProminent).disabled(model.busy)
            }
            DisclosureGroup(isExpanded: $showsTools) { downloadTools.padding(.top, 10) } label: {
                HStack {
                    Label(model.tr("Fetch manifests and monitor downloads", "Fetch manifests and monitor downloads"), systemImage: "arrow.down.circle")
                    if model.monitorRunning || model.hubMonitorRunning {
                        Pill(text: model.tr("Monitoring", "Monitoring"), color: Palette.green)
                    }
                }
            }
            LocalManifestList()
        }
    }

    private var downloadTools: some View {
        VStack(alignment: .leading, spacing: 14) {
            ManifestHubPanel()
            ForEach(["code", "hub"], id: \.self) { source in
                Panel {
                    let running = source == "hub" ? model.hubMonitorRunning : model.monitorRunning
                    HStack {
                        Label(source == "hub" ? "ManifestHub" : "Code / CDN", systemImage: "waveform.path").font(.headline)
                        Spacer()
                        if running { Button(model.tr("Stop monitoring", "Stop monitoring")) { model.stopManifestMonitor(source: source) } }
                        else { Button(model.tr("Start monitoring", "Start monitoring")) { model.startManifestMonitor(source: source) }.buttonStyle(.borderedProminent) }
                    }
                    Text(source == "hub" ? model.hubMonitorStatus : model.monitorStatus).font(.caption)
                    Text(model.tr("Completed", "Completed") + " \(source == "hub" ? model.hubMonitorCompleted : model.monitorCompleted) · " + model.tr("Failed", "Failed") + " \(source == "hub" ? model.hubMonitorFailed : model.monitorFailed)").font(.caption)
                    Text(model.tr("Handles new requests for enabled games. Each source keeps its own status; starting one stops the other; monitoring continues with the window closed and stops when the app quits.", "Handles new requests for enabled games. Each source keeps its own status; starting one stops the other; monitoring continues with the window closed and stops when the app quits.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Panel {
                Text(model.tr("Fetch a missing manifest", "Fetch a missing manifest")).font(.headline)
                HStack {
                    TextField("DepotID", text: $depot).textFieldStyle(.roundedBorder)
                    TextField("ManifestID", text: $manifest).textFieldStyle(.roundedBorder)
                    Button(model.tr("Fetch", "Fetch")) { if let id = TextUtil.validID(depot) { model.repairManifest(depot: id, manifest: manifest) } }.buttonStyle(.borderedProminent).disabled(model.busy || TextUtil.validID(depot) == nil || UInt64(manifest) == nil)
                }
                Text(model.tr("Configure the source in Settings. Files are written only after format and CRC validation.", "Configure the source in Settings. Files are written only after format and CRC validation.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
