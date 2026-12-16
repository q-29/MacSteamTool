import SwiftUI
import MacSteamToolCore

struct LocalManifestList: View {
    @EnvironmentObject private var model: AppModel
    @ViewState<LocalManifestCatalog?> private var catalog = nil
    @ViewState<String> private var search = ""

    private struct Refresh: Equatable {
        let cache: URL
        let games: [Game]
        let lastRefresh: Date
        let completed: Int
        let hubCompleted: Int
    }

    var body: some View {
        let refresh = Refresh(cache: model.paths.depotCache, games: model.games, lastRefresh: model.lastRefresh,
                              completed: model.monitorCompleted, hubCompleted: model.hubMonitorCompleted)
        Panel {
            HStack {
                Text(model.tr("Local manifests", "Local manifests")).font(.headline)
                if let catalog {
                    Text(model.tr("\(catalog.games.count) games · \(catalog.fileCount) manifests",
                                  "\(catalog.games.count) games · \(catalog.fileCount) manifests"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let catalog, !catalog.games.isEmpty {
                    TextField(model.tr("Search by game or AppID", "Search by game or AppID"), text: $search)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                }
            }
            if let catalog {
                if catalog.fileCount == 0 {
                    EmptyMessage(icon: "tray", title: model.tr("No cached manifests", "No cached manifests"),
                                 detail: model.tr("Manifests cached by Steam or imported from a file appear here.", "Manifests cached by Steam or imported from a file appear here."))
                } else {
                    gameRows(catalog)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: refresh) {
            if let result = try? await LocalManifestCatalog.load(paths: model.paths, games: refresh.games), !Task.isCancelled {
                catalog = result
            }
        }
    }

    @ViewBuilder private func gameRows(_ catalog: LocalManifestCatalog) -> some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let games = catalog.games.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || String($0.id).contains(query) }
        let showUnidentified = !catalog.unidentified.isEmpty && (query.isEmpty || catalog.games.isEmpty)
        ForEach(games) { game in
            ManifestGroupRow(title: game.name, appID: game.id, entries: game.entries)
        }
        if showUnidentified {
            ManifestGroupRow(title: model.tr("Unidentified game", "Unidentified game"), appID: nil, entries: catalog.unidentified)
        }
        if games.isEmpty && !showUnidentified {
            Text(model.tr("No matching games", "No matching games")).foregroundStyle(.secondary).padding(.vertical, 12)
        }
    }
}

private struct ManifestGroupRow: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let appID: Int?
    let entries: [LocalManifestCatalog.Entry]

    var body: some View {
        Divider()
        DisclosureGroup {
            ForEach(entries) { entry in
                HStack {
                    Text(entry.file.lastPathComponent).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    if entry.shared { Pill(text: model.tr("Shared", "Shared")) }
                    Spacer()
                    Button(model.tr("Show in Finder", "Show in Finder")) { model.reveal(entry.file) }
                        .controlSize(.small)
                }.padding(.vertical, 3)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: appID == nil ? "questionmark.folder" : "gamecontroller").foregroundStyle(.secondary)
                Text(title).font(.body.weight(.semibold))
                if let appID { Text("AppID \(String(appID))").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(model.tr("\(entries.count) manifests", "\(entries.count) manifests"))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 5)
        }
    }
}
