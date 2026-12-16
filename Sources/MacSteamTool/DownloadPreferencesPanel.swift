import SwiftUI
import MacSteamToolCore
struct DownloadPreferencesPanel: View {
    @EnvironmentObject var model: AppModel
    @ViewState<[DownloadSources.Measurement]> private var results = []
    @ViewState<[DownloadSources.Measurement]> private var cdnResults = []
    @ViewState<[DownloadSources.Measurement]> private var manifestResults = []
    @ViewState<String> private var depot = ""
    @ViewState<String> private var manifest = ""
    var body: some View {
        Panel {
            Text(model.tr("Download preferences", "Download preferences")).font(.headline)
            Picker(model.tr("Public GitHub assets", "Public GitHub assets"), selection: Binding(get: { model.preferences.downloadMirror ?? "direct" }, set: { model.preferences.downloadMirror = $0 })) {
                ForEach(DownloadSources.mirrors, id: \.self) { source in Text(source == "direct" ? model.tr("Direct", "Direct") : source).tag(source) }
            }
            Text(model.tr("Offline tools try the preferred source first, then direct and other mirrors on download or verification failure. Signed updates also use this preference. Account and token requests use direct connections.", "Offline tools try the preferred source first, then direct and other mirrors on download or verification failure. Signed updates also use this preference. Account and token requests use direct connections.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField(model.tr("Preferred Steam CDN host; blank for automatic", "Preferred Steam CDN host; blank for automatic"), text: Binding(get: { model.preferences.preferredCDN ?? "" }, set: { model.preferences.preferredCDN = $0 })).textFieldStyle(.roundedBorder)
                Button(model.tr("Test GitHub sources", "Test GitHub sources")) { model.run(model.tr("Test download sources", "Test download sources")) { results = await DownloadSources.measureMirrors() } }.disabled(model.busy)
            }
            ForEach(results) { result in
                HStack { Text(result.id == "direct" ? model.tr("Direct", "Direct") : result.id); Spacer(); Text(result.error ?? "\(result.milliseconds) ms · \(result.bytes / 1024) KiB").foregroundStyle(result.error == nil ? .secondary : Color.orange) }.font(.caption)
            }
            Divider()
            Button(model.tr("Test cover CDNs", "Test cover CDNs")) { model.run(model.tr("Testing cover CDNs", "Testing cover CDNs")) { cdnResults = await DownloadSources.measureImageCDNs() } }.disabled(model.busy)
            measurements(cdnResults)
            Text(model.tr("Tests a public cover and reports latency and size; this is not a game download bandwidth test.", "Tests a public cover and reports latency and size; this is not a game download bandwidth test.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Depot ID", text: $depot).textFieldStyle(.roundedBorder)
                TextField("Manifest ID", text: $manifest).textFieldStyle(.roundedBorder)
                Menu(model.tr("Use an installed game", "Use an installed game")) {
                    ForEach(model.games.filter { $0.installed != nil }) { game in
                        Menu(game.name) {
                            ForEach((game.installed?.depots.keys.sorted() ?? []), id: \.self) { id in
                                Button(String(id)) { depot = String(id); manifest = game.installed?.depots[id] ?? "" }
                            }
                        }
                    }
                }
            }
            Button(model.tr("Test each manifest source", "Test each manifest source")) {
                model.run(model.tr("Testing manifest sources", "Testing manifest sources")) {
                    manifestResults = try await DownloadSources.probeManifests(depot: Int(depot) ?? 0, manifest: manifest, preferred: model.preferences.manifestURL, content: model.content)
                }
            }.disabled(model.busy || depot.isEmpty || manifest.isEmpty)
            measurements(manifestResults)
            Text(model.tr("Checks each source against the selected manifest and validates the content without writing Steam cache. Failure for one game does not prove a provider is unavailable for all games.", "Checks each source against the selected manifest and validates the content without writing Steam cache. Failure for one game does not prove a provider is unavailable for all games.")).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func measurements(_ values: [DownloadSources.Measurement]) -> some View {
        ForEach(values) { result in
            VStack(alignment: .leading) {
                Text(result.id).lineLimit(1)
                Text(result.error ?? "\(result.milliseconds) ms · \(result.bytes / 1024) KiB").foregroundStyle(result.error == nil ? .secondary : Color.orange).lineLimit(3)
            }.font(.caption).textSelection(.enabled)
        }
    }
}
