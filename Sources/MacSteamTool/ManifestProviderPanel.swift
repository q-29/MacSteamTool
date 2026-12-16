import SwiftUI
import MacSteamToolCore

struct ManifestProviderPanel: View {
    @EnvironmentObject var model: AppModel
    @ViewState<ManifestProviderConfiguration> private var config = .init()
    @ViewState<String> private var ids = ""
    @ViewState<String> private var status = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().padding(.vertical, 5)
            Text(model.tr("Kernel manifest provider", "Kernel manifest provider")).font(.subheadline.bold())
            Picker(model.tr("Request-code provider", "Request-code provider"), selection: $config.mode) {
                Text(model.tr("macSteam default", "macSteam default")).tag(ManifestProviderConfiguration.Mode.macsteam)
                Text(model.tr("Steam native", "Steam native")).tag(ManifestProviderConfiguration.Mode.steam)
                Text(model.tr("Custom service", "Custom service")).tag(ManifestProviderConfiguration.Mode.custom)
            }
            if config.mode != .macsteam {
                TextField(model.tr("AppIDs, comma separated", "AppIDs, comma separated"), text: $ids).textFieldStyle(.roundedBorder)
            }
            if config.mode == .custom {
                TextField("https://…/{app}/{depot}/{manifest}", text: $config.url).textFieldStyle(.roundedBorder)
                Text(model.tr("Accepts a decimal UInt64 or a manifest_request_code / content JSON field. Five-second timeout; failures and beta branches use Steam.", "Accepts a decimal UInt64 or a manifest_request_code / content JSON field. Five-second timeout; failures and beta branches use Steam.")).font(.caption).foregroundStyle(.secondary)
            }
            Button(model.tr("Save and apply live", "Save and apply live")) {
                do {
                    config.apps = Array(Set(ids.split { $0 == "," || $0 == "，" || $0.isWhitespace }.map(String.init))).sorted()
                    var current = try RuntimeFeatures.load(paths: model.paths); current.manifestProvider = config; try current.save(paths: model.paths)
                    status = model.tr("Saved. Steam with the updated extension reloads it within one second.", "Saved. Steam with the updated extension reloads it within one second.")
                } catch { model.fail(error) }
            }.disabled(model.busy)
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
        }.task {
            do { config = try RuntimeFeatures.load(paths: model.paths).manifestProvider ?? .init(); ids = config.apps.joined(separator: ", ") }
            catch { model.fail(error) }
        }
    }
}
