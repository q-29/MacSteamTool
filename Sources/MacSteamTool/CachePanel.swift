import SwiftUI
import MacSteamToolCore

struct CachePanel: View {
    @EnvironmentObject var model: AppModel
    @ViewState<String> private var status = ""
    @ViewState<Bool> private var confirm = false
    var body: some View {
        Panel {
            Text(model.tr("Cache maintenance", "Cache maintenance")).font(.headline)
            Text(model.tr("Clears metadata, key cache, temporary patches and runtime installers. Keeps game lists, saves, backups, downloaded tools and Steam cache.", "Clears metadata, key cache, temporary patches and runtime installers. Keeps game lists, saves, backups, downloaded tools and Steam cache.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(model.tr("Calculate disposable cache", "Calculate disposable cache")) { measure() }
                Button(model.tr("Clear cache…", "Clear cache…")) { confirm = true }
                Button(model.tr("Storage dashboard", "Storage dashboard")) { model.page = .storage }
                Text(status).font(.caption)
            }.disabled(model.busy)
        }.confirmationDialog(model.tr("Clear downloadable app cache?", "Clear downloadable app cache?"), isPresented: $confirm) {
            Button(model.tr("Clear", "Clear"), role: .destructive) {
                model.run(model.tr("Clear app cache", "Clear app cache"), cancellable: false) {
                    model.stopManifestMonitor(); model.metadataTask?.cancel(); model.metadataTask = nil
                    let paths = model.paths
                    let result = try await Task.detached { try CacheMaintenance.clear(paths: paths) }.value
                    model.metadata.removeAll(); status = description(result); model.refresh()
                }
            }
        }
    }
    private func description(_ result: CacheMaintenance.Summary) -> String { "\(result.entries) " + model.tr("files", "files") + " · " + ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file) }
    private func measure() {
        let paths = model.paths
        model.run(model.tr("Measure cache", "Measure cache")) { status = description(try await Task.detached { try CacheMaintenance.summary(paths: paths) }.value) }
    }
}
