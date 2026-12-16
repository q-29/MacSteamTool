import SwiftUI
import AppKit
import MacSteamToolCore

struct SaveManagerShortcut: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    var appID: Int?
    var section: SaveManagerSection = .games
    var compact = false
    var body: some View {
        Button {
            if let appID { model.saveManagerGameID = appID }
            model.saveManagerSection = section
            openWindow(id: "save-manager")
        } label: {
            if compact { Image(systemName: "externaldrive") }
            else { Label(title, systemImage: section == .history ? "clock.arrow.circlepath" : "externaldrive") }
        }
        .help(title).accessibilityLabel(title)
        .accessibilityIdentifier(appID.map { "manage-saves-\($0)" } ?? "open-save-manager")
    }
    private var title: String {
        switch section {
        case .games: model.tr("Manage saves", "Manage saves")
        case .history: model.tr("Configuration history", "Configuration history")
        }
    }
}

struct SaveManagerWindow: View {
    @EnvironmentObject var model: AppModel
    @ViewState<String> private var search = ""
    private var games: [ManagedSaveGame] { SaveManagement.filtered(model.managedSaveGames, query: search, onlyWithSaves: false) }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(model.tr("Save manager", "Save manager"), systemImage: "externaldrive").font(.headline)
                Spacer()
                Picker("", selection: $model.saveManagerSection) {
                    Text(model.tr("Game saves", "Game saves")).tag(SaveManagerSection.games)
                    Text(model.tr("Config history", "Config history")).tag(SaveManagerSection.history)
                }.pickerStyle(.segmented).frame(width: 360).accessibilityIdentifier("save-manager-sections")
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.help(model.tr("Refresh saves", "Refresh saves")).disabled(model.busy)
            }.padding(.leading, windowControlsInset).padding(.trailing, 18).frame(minHeight: 48)
                .background(WindowHeaderBackground())
            Divider()
            Group {
                switch model.saveManagerSection {
                case .games:
                    HSplitView {
                        VStack(spacing: 8) {
                            HStack { Image(systemName: "magnifyingglass"); TextField(model.tr("Game name or AppID", "Game name or AppID"), text: $search).textFieldStyle(.plain) }.padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8)).padding([.horizontal, .top], 12)
                            List(selection: $model.saveManagerGameID) {
                                ForEach(games) { game in
                                    HStack(spacing: 8) {
                                        Cover(id: game.id, name: game.name, height: 30, imageURL: game.image, retainForSaves: true)
                                            .frame(width: 60).clipShape(RoundedRectangle(cornerRadius: 4))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(game.name).lineLimit(1)
                                            Text("App \(game.id) · " + model.tr("\(game.locations.count) folders", "\(game.locations.count) folders")).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.padding(.vertical, 5).tag(game.id)
                                }
                            }.listStyle(.sidebar).accessibilityIdentifier("save-manager-game-list")
                            Text(model.tr("\(games.count) games", "\(games.count) games")).font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
                        }.frame(minWidth: 210, idealWidth: 250, maxWidth: 320)
                        if let game = model.managedSaveGames.first(where: { $0.id == model.saveManagerGameID }) {
                            GameSaveDetail(game: game).id(game.id).frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            EmptyMessage(icon: "externaldrive", title: model.tr("Select a game", "Select a game"), detail: model.tr("Choose a game to manage its save folders and backups.", "Choose a game to manage its save folders and backups.")).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                case .history:
                    ConfigurationHistoryPanel().padding(22)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                if model.busy { ProgressView().controlSize(.small); Text(model.progress) }
                else { Image(systemName: "checkmark.shield"); Text(model.tr("Actions target the selected folder; back up before restoring or clearing.", "Actions target the selected folder; back up before restoring or clearing.")) }
                Spacer()
                if model.steamRunning { Label(model.tr("Steam running: restore and clear locked", "Steam running: restore and clear locked"), systemImage: "lock") }
            }.font(.caption).foregroundStyle(.secondary).padding(14)
        }
        .frame(minWidth: 900, minHeight: 600)
        .tint(Palette.accent)
        .task { await model.bootstrap(); selectDefault() }
        .onChange(of: model.managedSaveGames.map(\.id)) { _, _ in selectDefault() }
        .onChange(of: model.saveManagerGameID) { _, id in if !games.contains(where: { $0.id == id }) { search = "" } }
    }
    private func selectDefault() {
        if !model.managedSaveGames.contains(where: { $0.id == model.saveManagerGameID }) { model.saveManagerGameID = model.managedSaveGames.first?.id }
    }
}

struct ConfigurationHistoryPanel: View {
    @EnvironmentObject var model: AppModel
    @ViewState<BackupRecord?> private var restore: BackupRecord?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.tr("Configuration history", "Configuration history")).font(.title2.bold())
                    Text(model.tr("These are configuration rollback records, not game-progress backups.", "These are configuration rollback records, not game-progress backups.")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(); Button(model.tr("Open folder", "Open folder")) { model.openFolder(model.paths.backups) }
            }
            if model.backups.isEmpty { EmptyMessage(icon: "clock.arrow.circlepath", title: model.tr("No configuration backups", "No configuration backups"), detail: model.tr("Configuration changes create backups automatically.", "Configuration changes create backups automatically.")) }
            else {
                List(model.backups) { backup in
                    HStack {
                        VStack(alignment: .leading, spacing: 5) { Text(backup.reason); Text(backup.date.formatted() + " · \(backup.files.count) files").font(.caption).foregroundStyle(.secondary) }
                        Spacer(); Button(model.tr("Restore…", "Restore…")) { restore = backup }.disabled(model.busy || model.steamRunning)
                    }.padding(.vertical, 5)
                }.listStyle(.inset)
            }
        }.confirmationDialog(model.tr("Restore this configuration? Current configuration will be backed up first.", "Restore this configuration? Current configuration will be backed up first."), isPresented: Binding(get: { restore != nil }, set: { if !$0 { restore = nil } })) {
            if let record = restore, let ids = try? model.service.restoreGameIDs(record) {
                ForEach(ids, id: \.self) { id in
                    Button(model.tr("Restore only game", "Restore only game") + " \(id)") {
                        model.restore(record, appIDs: [id]); restore = nil
                    }
                }
            } else {
                Button(model.tr("Restore", "Restore")) { if let restore { model.restore(restore) }; restore = nil }
            }
        }
    }
}
