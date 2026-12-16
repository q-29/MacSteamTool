import SwiftUI
import MacSteamToolCore

struct SavesPage: View {
    @EnvironmentObject var model: AppModel
    @ViewState<String> private var query = ""
    @ViewState<Bool> private var onlyWithSaves = false
    @ViewState<Int> private var page = 0
    private let pageSize = 8
    private var games: [ManagedSaveGame] { SaveManagement.filtered(model.managedSaveGames, query: query, onlyWithSaves: onlyWithSaves) }
    private var pages: Int { max(1, (games.count + pageSize - 1) / pageSize) }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: model.tr("Save manager", "Save manager"), subtitle: model.tr("Browse, back up and restore local saves by game.", "Browse, back up and restore local saves by game.")) {
                SaveManagerShortcut().buttonStyle(.borderedProminent)
            }
            HStack(spacing: 16) {
                Panel(padding: 16) {
                    Label(model.tr("Save folders", "Save folders"), systemImage: "folder")
                    Text(model.tr("\(model.managedSaveGames.filter { !$0.locations.isEmpty }.count) games · \(model.saves.count) candidate folders", "\(model.managedSaveGames.filter { !$0.locations.isEmpty }.count) games · \(model.saves.count) candidate folders")).font(.caption).foregroundStyle(.secondary)
                }
                Panel(padding: 16) {
                    HStack { Label(model.tr("\(model.saveManagerState.backups.count) save backups", "\(model.saveManagerState.backups.count) save backups"), systemImage: "clock.arrow.circlepath"); Spacer(); SaveManagerShortcut(section: .history) }
                    Text(model.tr("Game saves and configuration rollback are separate", "Game saves and configuration rollback are separate")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Panel(padding: 16) {
                HStack {
                    Label(model.tr("Games", "Games"), systemImage: "gamecontroller").font(.headline)
                    Spacer()
                    Toggle(model.tr("With saves / backups", "With saves / backups"), isOn: $onlyWithSaves).toggleStyle(.checkbox)
                    TextField(model.tr("Name or AppID", "Name or AppID"), text: $query).textFieldStyle(.roundedBorder).frame(width: 210)
                }
                if games.isEmpty {
                    EmptyMessage(icon: "folder.badge.questionmark", title: model.tr("No matching games", "No matching games"), detail: model.tr("Try another search or clear the filter. Add folders in the manager for games without detected saves.", "Try another search or clear the filter. Add folders in the manager for games without detected saves."))
                } else {
                    ForEach(Array(games.dropFirst(min(page, pages - 1) * pageSize).prefix(pageSize))) { game in
                        HStack(spacing: 14) {
                            Cover(id: game.id, name: game.name, height: 42, imageURL: game.image, retainForSaves: true)
                                .frame(width: 86).clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(game.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text("App \(game.id) · " + model.tr("\(game.locations.count) folders · \(game.backupCount) backups", "\(game.locations.count) folders · \(game.backupCount) backups")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            SaveManagerShortcut(appID: game.id)
                        }.padding(.vertical, 8)
                        Divider()
                    }
                    HStack {
                        Text(model.tr("\(games.count) games · \(pageSize) per page", "\(games.count) games · \(pageSize) per page")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button { page = max(0, page - 1) } label: { Image(systemName: "chevron.left") }.disabled(page == 0).help(model.tr("Previous page", "Previous page"))
                        Text("\(min(page, pages - 1) + 1) / \(pages)").font(.caption).monospacedDigit().frame(width: 55)
                        Button { page = min(pages - 1, page + 1) } label: { Image(systemName: "chevron.right") }.disabled(page >= pages - 1).help(model.tr("Next page", "Next page"))
                    }
                }
            }
        }
        .onChange(of: query) { _, _ in page = 0 }
        .onChange(of: onlyWithSaves) { _, _ in page = 0 }
        .onChange(of: pages) { _, value in page = min(page, value - 1) }
    }
}
