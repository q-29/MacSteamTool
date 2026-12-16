import SwiftUI
import AppKit
import MacSteamToolCore

struct PatchTargetPanel: View {
    @EnvironmentObject var model: AppModel
    @Binding var appID: Int
    @Binding var customRoot: URL?
    @ViewState<String> private var searchText = ""
    @ViewState<String> private var manualID = ""
    @ViewState<[GameMetadata]> private var matches = []
    @ViewState<Bool> private var searched = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let customRoot {
                Text(customRoot.path).font(.caption).textSelection(.enabled)
                HStack {
                    TextField(model.tr("Game title (defaults to folder name)", "Game title (defaults to folder name)"), text: $searchText).textFieldStyle(.roundedBorder).onSubmit(search)
                    Button(model.tr("Find AppID", "Find AppID"), action: search).disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    TextField("AppID", text: $manualID).textFieldStyle(.roundedBorder).frame(width: 110).onChange(of: manualID) { _, value in appID = TextUtil.validID(value) ?? 0 }
                }
                ForEach(matches) { match in
                    HStack { Text("\(match.name) · \(match.id)").font(.caption); Spacer(); Button(model.tr("Select", "Select")) { manualID = String(match.id); appID = match.id; matches = [] } }
                }
                if searched && matches.isEmpty && appID == 0 {
                    Text(model.tr("No matches. Adjust the title or enter the AppID manually.", "No matches. Adjust the title or enter the AppID manually.")).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Picker(model.tr("Target game", "Target game"), selection: $appID) {
                    Text(model.tr("Choose installed game", "Choose installed game")).tag(0)
                    ForEach(model.games.filter { $0.installed != nil }) { Text("\($0.name) · \($0.id)").tag($0.id) }
                }
            }
            HStack {
                Button(model.tr("Choose game folder…", "Choose game folder…")) {
                    let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
                    if panel.runModal() == .OK, let folder = panel.url {
                        customRoot = folder; searchText = folder.lastPathComponent; manualID = ""; appID = 0; matches = []; searched = false
                    }
                }
                if customRoot != nil { Button(model.tr("Use installed game", "Use installed game")) { customRoot = nil; appID = 0; matches = [] } }
            }
        }.disabled(model.busy)
    }
    private func search() {
        let query = searchText
        model.run(model.tr("Find game AppID", "Find game AppID")) { matches = try await model.api.search(query, language: model.language); searched = true }
    }
}
