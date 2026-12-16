import SwiftUI
import AppKit
import MacSteamToolCore

struct GameSaveSettings: View {
    @EnvironmentObject var model: AppModel
    let game: ManagedSaveGame
    @ViewState<GameSaveOptions> private var options = .init()
    @ViewState<GameSaveOptions> private var savedOptions = .init()
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Panel {
                Label(model.tr("Backup destination", "Backup destination"), systemImage: "externaldrive").font(.headline)
                Text(model.tr("Used only for this game's manual backups. Leave empty to choose each time. Each backup creates a separate copy.", "Used only for this game's manual backups. Leave empty to choose each time. Each backup creates a separate copy.")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField(model.tr("Ask each time…", "Ask each time…"), text: $options.backupDirectory).textFieldStyle(.roundedBorder).accessibilityIdentifier("save-backup-directory")
                    Button(model.tr("Choose…", "Choose…")) { if let url = chooseFolder() { options.backupDirectory = url.path } }
                    Button(model.tr("Reset", "Reset")) { options.backupDirectory = "" }.disabled(options.backupDirectory.isEmpty)
                }
            }
            Panel {
                HStack {
                    Label(model.tr("Custom save folders", "Custom save folders"), systemImage: "folder.badge.plus").font(.headline)
                    Spacer()
                    Button(model.tr("Add folder…", "Add folder…")) {
                        if let url = chooseFolder(), !options.customFolders.contains(url.path) { options.customFolders.append(url.path) }
                    }
                }
                Text(model.tr("Choose the folders this game uses for local backup and restore.", "Choose the folders this game uses for local backup and restore.")).font(.caption).foregroundStyle(.secondary)
                if options.customFolders.isEmpty { Text(model.tr("No custom folders added", "No custom folders added")).font(.caption).foregroundStyle(.secondary).padding(.vertical, 6) }
                ForEach(options.customFolders, id: \.self) { path in
                    HStack {
                        Text(path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                        Spacer()
                        Button { options.customFolders.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                            .help(model.tr("Unlink only; do not delete files", "Unlink only; do not delete files"))
                    }
                }
            }
            HStack {
                Text(model.tr("Settings apply only to this game. Removing a folder only unlinks it.", "Settings apply only to this game. Removing a folder only unlinks it.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(model.tr("Save folder settings", "Save folder settings")) { model.saveGameOptions(options, appID: game.id) }
                    .buttonStyle(.borderedProminent).disabled(model.busy || options == savedOptions).accessibilityIdentifier("save-folder-settings")
            }
        }
        .onAppear { reloadOptions() }
        .onChange(of: model.saveManagerState.options(for: game.id)) { _, _ in reloadOptions() }
    }
    private func reloadOptions() { options = model.saveManagerState.options(for: game.id); savedOptions = options }
    private func chooseFolder() -> URL? {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false; panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}
