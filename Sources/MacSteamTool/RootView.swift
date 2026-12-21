import SwiftUI
import UniformTypeIdentifiers
import MacSteamToolCore

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @ViewState<Bool> private var importSheetVisible = false
    @ViewState<Bool> private var gameDetailVisible = false
    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 222)
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    Image(systemName: "desktopcomputer").foregroundStyle(Palette.accent)
                    Text("macOS").fontWeight(.medium)
                    Text("/").foregroundStyle(.tertiary)
                    Text(model.title(model.page)).foregroundStyle(.secondary)
                    Spacer()
                    if model.testing { Pill(text: "Isolated test environment", color: .orange) }
                    Circle().fill(model.steamRunning ? Palette.green : .secondary.opacity(0.4)).frame(width: 6, height: 6)
                    Text(model.steamRunning ? model.tr("Steam running", "Steam running") : model.tr("Steam stopped", "Steam stopped")).foregroundStyle(.secondary)
                    Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help(model.tr("Refresh", "Refresh"))
                }.font(.system(size: 11)).padding(.horizontal, 30).padding(.vertical, 18)
                    .background(WindowHeaderBackground())
                if model.needsRestart {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text(model.tr("Library configuration updated. Restart Steam to apply.", "Library configuration updated. Restart Steam to apply."))
                        Spacer(); Button(model.tr("Restart Steam", "Restart Steam")) { model.restartSteam() }.disabled(model.busy)
                    }.font(.system(size: 12)).padding(12).background(Palette.accent.opacity(0.08)).padding(.horizontal, 30)
                }
                ScrollView {
                    Group {
                        switch model.page {
                        case .library: LibraryPage()
                        case .discover: DiscoverPage()
                        case .manifests: ManifestPage()
                        case .multiplayer: MultiplayerPage()
                        case .offlineTools: OfflineToolsPage()
                        case .achievements: AchievementsPage()
                        case .saves: SavesPage()
                        case .accounts: AccountsPage()
                        case .runtime: RuntimePage()
                        case .containers: ContainersPage()
                        case .storage: StoragePage()
                        case .settings: SettingsPage()
                        case .guide: GettingStartedPage(flow: model.runtimePreparation)
                        }
                    }.padding(30).frame(maxWidth: 1450, alignment: .topLeading).frame(maxWidth: .infinity)
                }.scrollIndicators(.hidden).id(model.page)
                    .presentSteamWebLinks()
                bottomBar
            }.background {
                if model.preferences.materialBackground != true {
                    scheme == .dark ? Color(white: 0.085) : Color(red: 0.962, green: 0.968, blue: 0.983)
                }
            }
        }
        .tint(Palette.accent)
        .task { await model.bootstrap() }
        .sheet(isPresented: Binding(get: { model.importWorkflowPresented }, set: { if !$0 { model.closeImportWorkflow() } })) {
            ImportWorkflowSheet().environmentObject(model).onAppear { importSheetVisible = true }.onDisappear { importSheetVisible = false }
        }
        .sheet(item: Binding(get: { gameDetailVisible ? nil : model.removalRequest }, set: { model.removalRequest = $0 })) { request in GameRemovalSheet(request: request).environmentObject(model) }
        .sheet(item: Binding(get: { importSheetVisible || model.importWorkflowPresented || gameDetailVisible || model.achievementGame != nil ? nil : model.saveRecoveryRequest }, set: { model.saveRecoveryRequest = $0 })) { request in ReinstallSaveRecoverySheet(request: request).environmentObject(model) }
        .sheet(item: $model.selectedGame, onDismiss: {
            if model.achievementGame != nil { model.page = .achievements }
        }) { game in
            GameDetailView(game: game).environmentObject(model).onAppear { gameDetailVisible = true }.onDisappear { gameDetailVisible = false }
        }
        .alert(item: Binding(get: { model.importActivity == nil ? model.message : nil }, set: { model.message = $0 })) { message in Alert(title: Text(message.title), message: Text(message.detail), dismissButton: .default(Text(model.tr("OK", "OK")))) }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    let data: Data? = await withCheckedContinuation { continuation in
                        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in continuation.resume(returning: data) }
                    }
                    if let data, let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
                }
                if !urls.isEmpty { model.prepareImport(urls) }
            }
            return true
        }
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 29, height: 29)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("MacSteamTool").font(.system(size: 13, weight: .bold))
                    Text("MAC EDITION").font(.system(size: 8, weight: .semibold)).tracking(2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 32)
            .padding(.bottom, 20)
            .background(WindowHeaderBackground())
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.tr("GAMES & CONTENT", "GAMES & CONTENT")).font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary).padding(.horizontal, 25).padding(.bottom, 10)
                    ForEach([Page.library, .discover, .manifests, .multiplayer, .offlineTools, .achievements, .saves]) { row($0) }
                    Text(model.tr("MANAGEMENT", "MANAGEMENT")).font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary).padding(.horizontal, 25).padding(.top, 30).padding(.bottom, 10)
                    ForEach([Page.accounts, .runtime, .storage, .containers, .settings, .guide]) { row($0) }
                }
            }.scrollIndicators(.hidden)
            SidebarStatus(flow: model.runtimePreparation)
                .padding(14).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13)).padding(15)
        }.background {
            if model.preferences.materialBackground == true {
                Color.primary.opacity(0.04)
            } else {
                Rectangle().fill(.regularMaterial)
            }
        }
    }
    private func row(_ page: Page) -> some View {
        Button { model.page = page } label: {
            HStack(spacing: 12) {
                Image(systemName: page.icon).font(.system(size: 14)).frame(width: 20)
                Text(model.title(page)).font(.system(size: 12, weight: model.page == page ? .semibold : .regular))
                Spacer()
                if page == .library { Text("\(model.games.count)").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary) }
            }.foregroundStyle(model.page == page ? Palette.accent : Color.primary.opacity(0.72)).padding(.horizontal, 13).padding(.vertical, 11)
                .background(model.page == page ? Palette.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 2)
    }
    private var bottomBar: some View {
        HStack(spacing: 9) {
            if model.busy { ProgressView().controlSize(.mini); Text(model.progress).lineLimit(1); Spacer(); if model.canCancelOperation { Button(model.tr("Cancel", "Cancel")) { model.cancel() }.buttonStyle(.plain) } }
            else {
                Image(systemName: "checkmark.circle").foregroundStyle(Palette.green)
                Text(model.eventLog.first ?? model.tr("Local Steam library loaded", "Local Steam library loaded")).lineLimit(1)
                Spacer(); Text(model.lastRefresh.formatted(date: .omitted, time: .shortened)).foregroundStyle(.tertiary)
            }
        }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 30).padding(.vertical, 12).background(.background)
    }
}

struct LibraryPage: View {
    @EnvironmentObject var model: AppModel
    @ViewState<Bool> private var selecting = false
    @ViewState<Set<Int>> private var selected = []
    @ViewState<Bool> private var showContentKeyRepair = false
    var chosen: [Game] { model.games.filter { selected.contains($0.id) && $0.source != "Steam" } }
    private func selection(_ game: Game) -> some View {
        Toggle("App \(game.id)", isOn: Binding(get: { selected.contains(game.id) }, set: { if $0 { selected.insert(game.id) } else { selected.remove(game.id) } })).toggleStyle(.checkbox).disabled(game.source == "Steam" || model.busy)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: model.tr("Your games. One library.", "Your games. One library."), subtitle: model.tr("Manage Lua manifests for native Steam and Windows games.", "Manage Lua manifests for native Steam and Windows games.")) {
                HStack(spacing: 8) {
                    Button { showContentKeyRepair = true } label: {
                        Label(model.tr("Repair content keys", "Repair content keys"), systemImage: "key.horizontal").padding(.horizontal, 6).padding(.vertical, 5)
                    }.disabled(model.busy || !model.games.contains { $0.enabled && $0.source != "Steam" })
                    Button { model.chooseImport() } label: { Label(model.tr("Import manifests", "Import manifests"), systemImage: "plus").padding(.horizontal, 6).padding(.vertical, 5) }.buttonStyle(.borderedProminent).disabled(model.busy)
                }
            }
            HStack(spacing: 15) {
                metric(model.tr("ALL GAMES", "ALL GAMES"), count: model.games.count, icon: "square.stack.3d.up", color: Palette.accent)
                metric(model.tr("ENABLED", "ENABLED"), count: model.games.filter(\.enabled).count, icon: "checkmark.seal", color: Palette.green)
                metric(model.tr("INSTALLED", "INSTALLED"), count: model.games.filter { $0.installed != nil }.count, icon: "internaldrive", color: .orange)
            }
            MultiplayerQuickPanel(client: model.multiplayer)
            HStack {
                Picker("", selection: $model.filter) {
                    Text(model.tr("All", "All")).tag("all"); Text(model.tr("Enabled", "Enabled")).tag("enabled")
                    Text(model.tr("Disabled", "Disabled")).tag("disabled"); Text(model.tr("Installed", "Installed")).tag("installed")
                }.pickerStyle(.segmented).frame(maxWidth: 360)
                Spacer()
                HStack { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField(model.tr("Name or AppID", "Name or AppID"), text: $model.query).textFieldStyle(.plain) }.padding(9).background(.background, in: RoundedRectangle(cornerRadius: 8)).frame(maxWidth: 235)
                Picker("", selection: $model.preferences.layout) {
                    Image(systemName: "square.grid.2x2").tag("cards"); Image(systemName: "rectangle.grid.1x2").tag("compact"); Image(systemName: "list.bullet").tag("list")
                }.pickerStyle(.segmented).frame(width: 106).onChange(of: model.preferences.layout) { _, _ in model.savePreferences() }
            }
            HStack {
                Toggle(model.tr("Selection mode", "Selection mode"), isOn: $selecting).toggleStyle(.checkbox)
                if selecting {
                    Button(model.tr("Select filtered", "Select filtered")) { selected.formUnion(model.visibleGames.filter { $0.source != "Steam" }.map(\.id)) }
                    Button(model.tr("Clear selection", "Clear selection")) { selected = [] }
                    Text("\(chosen.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button(model.tr("Enable selected", "Enable selected")) { model.batchLibrary(chosen, action: .enable) }.disabled(chosen.isEmpty)
                    Button(model.tr("Disable selected", "Disable selected")) { model.batchLibrary(chosen, action: .disable) }.disabled(chosen.isEmpty)
                    Button(model.tr("Delete selected…", "Delete selected…"), role: .destructive) { model.requestGameRemoval(chosen); selected = [] }.disabled(chosen.isEmpty)
                }
            }.disabled(model.busy)
            if model.visibleGames.isEmpty {
                Panel {
                    EmptyMessage(icon: "tray.and.arrow.down", title: model.tr("Start with a Lua manifest", "Start with a Lua manifest"), detail: model.tr("Drop a Lua or ZIP file, or search by game name and AppID. Existing macSteam entries appear automatically.", "Drop a Lua or ZIP file, or search by game name and AppID. Existing macSteam entries appear automatically."))
                    HStack { Spacer(); Button(model.tr("Find games", "Find games")) { model.page = .discover }; Button(model.tr("Import local files", "Import local files")) { model.chooseImport() }.buttonStyle(.borderedProminent); Spacer() }.padding(.bottom, 25)
                }
            } else if model.preferences.layout == "list" {
                Panel(padding: 8) { VStack(spacing: 0) { ForEach(model.visibleGames) { game in HStack { if selecting { selection(game) }; GameRow(game: game) }; if game.id != model.visibleGames.last?.id { Divider().padding(.leading, 85) } } } }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: model.preferences.layout == "compact" ? 185 : 245), spacing: 18)], spacing: 18) {
                    ForEach(model.visibleGames) { game in VStack(alignment: .leading) { if selecting { selection(game) }; GameCard(game: game) } }
                }
            }
            HStack {
                Label(model.tr("Automatic backups before changes", "Automatic backups before changes"), systemImage: "clock.arrow.circlepath")
                Spacer(); Button(model.tr("Export current list", "Export current list")) { model.export(model.visibleGames) }.buttonStyle(.plain).disabled(model.visibleGames.isEmpty || model.busy)
            }.font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showContentKeyRepair) {
            BulkContentKeyRepairSheet().environmentObject(model)
        }
    }
    private func metric(_ title: String, count: Int, icon: String, color: Color) -> some View {
        Panel(padding: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 9) { Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary); Text("\(count)").font(.system(size: 28, weight: .semibold, design: .rounded)) }
                Spacer(); Image(systemName: icon).font(.system(size: 22, weight: .light)).foregroundStyle(color).padding(12).background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
            }
        }
    }
}
struct GameCard: View {
    @EnvironmentObject var model: AppModel
    let game: Game
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Cover(id: game.id, name: game.name, height: model.preferences.layout == "compact" ? 100 : 126)
                .overlay(alignment: .topTrailing) { Pill(text: game.source, color: .white).background(.black.opacity(0.45), in: Capsule()).padding(10) }
                .contentShape(Rectangle()).onTapGesture { model.selectedGame = game }
            VStack(alignment: .leading, spacing: 11) {
                Text(game.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).onTapGesture { model.selectedGame = game }
                HStack { Text("APP \(String(game.id))").font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.secondary); Spacer(); Text("\(game.depotCount) depots").font(.system(size: 9)).foregroundStyle(.tertiary) }
                Divider()
                HStack {
                    Pill(text: game.enabled ? model.tr("Enabled", "Enabled") : game.source == "Steam" ? "Steam" : model.tr("Disabled", "Disabled"), color: game.enabled ? Palette.green : .secondary)
                    if game.installed != nil { Image(systemName: "internaldrive").foregroundStyle(.secondary).help(model.tr("Installed", "Installed")) }
                    if !game.warnings.isEmpty { Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.amber).help(game.warnings.joined(separator: "\n")) }
                    Spacer()
                    SaveManagerShortcut(appID: game.id, compact: true).buttonStyle(.plain)
                    Menu {
                        Button(model.tr("Details", "Details")) { model.selectedGame = game }
                        SaveManagerShortcut(appID: game.id)
                        if game.installed == nil {
                            Button(model.tr("Download / Install", "Download / Install")) { model.installGame(game) }.disabled(model.busy)
                        } else {
                            Button(model.tr("Launch game", "Launch game")) { model.launchGame(game) }.disabled(model.busy)
                        }
                        Button(model.tr("Open in Steam", "Open in Steam")) { model.openSteamClientURL("steam://nav/games/details/\(game.id)") }
                        if game.source != "Steam" { Button(game.enabled ? model.tr("Disable", "Disable") : model.tr("Enable", "Enable")) { model.toggle(game) } }
                        Button(model.tr("Export", "Export")) { model.export([game]) }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 22)
                }.font(.system(size: 11))
            }.padding(15)
        }.background(.background, in: RoundedRectangle(cornerRadius: 14)).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.07), lineWidth: 1))
            .contentShape(Rectangle())
    }
}
struct GameRow: View {
    @EnvironmentObject var model: AppModel
    let game: Game
    var body: some View {
        HStack(spacing: 14) {
            Cover(id: game.id, name: game.name, height: 42).frame(width: 84).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 5) { Text(game.name).font(.system(size: 13, weight: .medium)); Text("AppID \(String(game.id)) · \(game.depotCount) depots · \(game.dlcIDs.count) DLC").font(.system(size: 10)).foregroundStyle(.secondary) }
            Spacer(); Pill(text: game.enabled ? model.tr("Enabled", "Enabled") : game.source)
            SaveManagerShortcut(appID: game.id)
            Button(model.tr("Details", "Details")) { model.selectedGame = game }
        }.padding(10)
    }
}
