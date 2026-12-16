import SwiftUI
import MacSteamToolCore

struct GameSaveDetail: View {
    @EnvironmentObject var model: AppModel
    let game: ManagedSaveGame
    @ViewState<String> private var tab = "files"
    @ViewState<String> private var location = ""
    private var selected: SaveLocation? { game.locations.first(where: { $0.id == location }) ?? game.locations.first }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Cover(id: game.id, name: game.name, height: 52, imageURL: game.image, retainForSaves: true)
                        .frame(width: 108).clipShape(RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(game.name).font(.title2.bold()).lineLimit(2).accessibilityIdentifier("save-manager-game-title")
                        Text("AppID \(game.id) · " + model.tr("\(game.locations.count) folders · \(game.backupCount) backups", "\(game.locations.count) folders · \(game.backupCount) backups")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Picker("", selection: $tab) {
                    Text(model.tr("Save folders", "Save folders")).tag("files")
                    Text(model.tr("Backup history", "Backup history")).tag("backups")
                    Text(model.tr("Game settings", "Game settings")).tag("settings")
                }.pickerStyle(.segmented).accessibilityIdentifier("game-save-tabs")
            }.padding(22)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == "files" {
                        if let selected {
                            Panel {
                                Text(model.tr("Choose a folder", "Choose a folder")).font(.headline)
                                Picker(model.tr("Save folder", "Save folder"), selection: $location) {
                                    ForEach(game.locations) { save in Text(locationLabel(save)).tag(save.id) }
                                }.labelsHidden().frame(maxWidth: .infinity).accessibilityIdentifier("save-folder-picker")
                                Text(selected.url.path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Divider()
                                HStack {
                                    Button(model.tr("Open folder", "Open folder")) { model.openFolder(selected.url) }
                                    Spacer()
                                    Button(model.tr("Back up & verify…", "Back up & verify…")) { model.backupSave(selected) }.buttonStyle(.borderedProminent).disabled(model.busy)
                                    Menu(model.tr("Restore / clear", "Restore / clear")) {
                                        Button(model.tr("Restore an existing backup…", "Restore an existing backup…")) { model.restoreSave(selected) }
                                        Divider()
                                        Button(model.tr("Back up and clear…", "Back up and clear…"), role: .destructive) { model.clearSave(selected) }
                                    }.disabled(model.busy || model.steamRunning)
                                }
                            }
                            if selected.kind.hasPrefix("NotProton") {
                                Label(model.tr("This is a candidate NotProton user folder and may contain other data. Add the specific save subfolder in Game settings; do not clear an entire user folder.", "This is a candidate NotProton user folder and may contain other data. Add the specific save subfolder in Game settings; do not clear an entire user folder."), systemImage: "info.circle").font(.caption).foregroundStyle(Palette.amber)
                            }
                            Panel {
                                Label(model.tr("Actions apply only to the selected folder", "Actions apply only to the selected folder"), systemImage: "checkmark.shield").font(.subheadline.bold())
                                Text(model.tr("Backups are checked file by file. Quit the game and Steam before restoring or clearing; current files are preserved in a recovery copy first.", "Backups are checked file by file. Quit the game and Steam before restoring or clearing; current files are preserved in a recovery copy first.")).font(.caption).foregroundStyle(.secondary)
                                Button(model.tr("View this game's backup history", "View this game's backup history")) { tab = "backups" }
                            }
                        } else {
                            EmptyMessage(icon: "folder.badge.plus", title: model.tr("No save folder detected", "No save folder detected"), detail: model.tr("The game may not have created saves or may use a custom path. Add its folder without launching the game.", "The game may not have created saves or may use a custom path. Add its folder without launching the game."))
                            HStack { Spacer(); Button(model.tr("Add a save folder", "Add a save folder")) { tab = "settings" }.buttonStyle(.borderedProminent); Spacer() }
                        }
                    } else if tab == "backups" {
                        GameSaveBackupList(game: game)
                    } else {
                        GameSaveSettings(game: game)
                    }
                    if !model.saveManagerStatus.isEmpty { Text(model.saveManagerStatus).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    if let message = model.message { Text(message.detail).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                }.padding(22)
            }
        }
        .onAppear { location = game.locations.first?.id ?? "" }
        .onChange(of: game.locations.map(\.id)) { _, ids in if !ids.contains(location) { location = ids.first ?? "" } }
    }
    private func locationLabel(_ save: SaveLocation) -> String {
        if save.kind == "Steam remote" { return "Steam · " + model.tr("Account ", "Account ") + save.url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent }
        let kind = save.kind == "Custom" ? model.tr("Custom folder", "Custom folder") : save.kind
        return kind + " · " + save.url.deletingLastPathComponent().lastPathComponent + "/" + save.url.lastPathComponent
    }
}

struct GameSaveBackupList: View {
    @EnvironmentObject var model: AppModel
    let game: ManagedSaveGame
    @ViewState<Int> private var page = 0
    private var records: [GameSaveBackup] { model.saveManagerState.backups(for: game.id) }
    private var pages: Int { max(1, (records.count + 5) / 6) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.tr("Backups for this game only", "Backups for this game only")).font(.headline)
            Text(model.tr("Backups were verified when created and are checked again before restoration. Older exported backups can still be selected from Save folders.", "Backups were verified when created and are checked again before restoration. Older exported backups can still be selected from Save folders.")).font(.caption).foregroundStyle(.secondary)
            if records.isEmpty {
                EmptyMessage(icon: "clock.arrow.circlepath", title: model.tr("No backup history yet", "No backup history yet"), detail: model.tr("Create a backup from Save folders to see it here.", "Create a backup from Save folders to see it here."))
            }
            ForEach(Array(records.dropFirst(min(page, pages - 1) * 6).prefix(6))) { backup in
                Panel(padding: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(backup.created.formatted()).font(.subheadline.bold())
                            Text(reason(backup) + " · " + model.tr("\(backup.fileCount) files", "\(backup.fileCount) files")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(model.tr("Open", "Open")) { model.openFolder(URL(fileURLWithPath: backup.directory)) }.disabled(!exists(backup))
                        Button(model.tr("Restore…", "Restore…")) {
                            model.restoreSave(SaveLocation(appID: game.id, kind: "Backup target", url: URL(fileURLWithPath: backup.source)), backup: URL(fileURLWithPath: backup.directory))
                        }.disabled(!exists(backup) || model.busy || model.steamRunning)
                    }
                    Text(backup.directory).font(.system(size: 10, design: .monospaced)).lineLimit(2).textSelection(.enabled).foregroundStyle(.secondary)
                    if !exists(backup) { Label(model.tr("Backup unavailable; check external drives.", "Backup unavailable; check external drives."), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Palette.amber) }
                }
            }
            if pages > 1 {
                HStack { Spacer(); Button(model.tr("Previous", "Previous")) { page -= 1 }.disabled(page == 0); Text("\(min(page, pages - 1) + 1) / \(pages)").font(.caption); Button(model.tr("Next", "Next")) { page += 1 }.disabled(page >= pages - 1) }
            }
        }.onChange(of: pages) { _, count in page = min(page, count - 1) }
    }
    private func exists(_ backup: GameSaveBackup) -> Bool { FileStore.fm.fileExists(atPath: backup.directory + "/.fluent-checksums.json") }
    private func reason(_ backup: GameSaveBackup) -> String {
        switch backup.reason { case "before-uninstall": model.tr("Before game removal", "Before game removal"); case "before-restore": model.tr("Before restoration", "Before restoration"); case "before-clear": model.tr("Before clearing", "Before clearing"); default: model.tr("Manual backup", "Manual backup") }
    }
}
