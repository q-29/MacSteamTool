import SwiftUI
import AppKit
import MacSteamToolCore

struct LibraryFallbackSettings: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        DisclosureGroup(model.tr("Alternate library source (advanced)", "Alternate library source (advanced)")) {
            VStack(alignment: .leading, spacing: 10) {
                Picker(model.tr("Remote repository", "Remote repository"), selection: Binding(get: { model.preferences.remotePackageMode ?? "repository" }, set: { model.preferences.remotePackageMode = $0 })) {
                    Text(model.tr("Default repository", "Default repository")).tag("repository")
                    Text(model.tr("Custom ZIP URL", "Custom ZIP URL")).tag("direct")
                }
                if model.preferences.remotePackageMode == "direct" {
                    TextField("HTTPS ZIP URL · {app}", text: Binding(get: { model.preferences.remotePackageURL ?? RemoteLuaPackage.defaultTemplate }, set: { model.preferences.remotePackageURL = $0 })).textFieldStyle(.roundedBorder)
                }
                Text(model.tr("Used automatically when needed. Usually no changes are necessary. Custom URLs require HTTPS and {app} for the AppID.", "Used automatically when needed. Usually no changes are necessary. Custom URLs require HTTPS and {app} for the AppID.")).font(.caption).foregroundStyle(.secondary)
                Text(model.tr("Import checks Steam's local depot cache first. If the remote repository leaves gaps, it tries Internet Archive, KeySteam, ManifestHub3, and the Steam-lua mirror.", "Import checks Steam's local depot cache first. If the remote repository leaves gaps, it tries Internet Archive, KeySteam, ManifestHub3, and the Steam-lua mirror.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
struct ManifestHubPanel: View {
    @EnvironmentObject var model: AppModel
    @ViewState<String> private var key = ""
    @ViewState<String> private var status = ""
    var body: some View {
        Panel {
            Picker(model.tr("Monitor and manual download source", "Monitor and manual download source"), selection: Binding(get: { model.preferences.manifestSource ?? "code" }, set: { model.preferences.manifestSource = $0; model.savePreferences(stopManifest: false) })) {
                Text("Code / CDN").tag("code"); Text("ManifestHub API Key").tag("hub")
            }.pickerStyle(.segmented).disabled(model.busy)
            if model.preferences.manifestSource == "hub" {
                HStack {
                    SecureField("ManifestHub API Key", text: $key).textFieldStyle(.roundedBorder)
                    Button(model.tr("Save key", "Save key")) {
                        do { model.stopManifestMonitor(source: "hub"); try ManifestHubCredential.save(key); key = ""; updateStatus() } catch { model.fail(error) }
                    }.disabled(key.isEmpty)
                    Button(model.tr("Forget key", "Forget key")) {
                        do { model.stopManifestMonitor(source: "hub"); try ManifestHubCredential.remove(); updateStatus() } catch { model.fail(error) }
                    }
                }
                Text(status).font(.caption).foregroundStyle(.secondary)
                Text(model.tr("Key is kept in Keychain. Local validity is 24 hours after saving, not a server expiry guarantee. A rejected key stops Hub monitoring without switching sources.", "Key is kept in Keychain. Local validity is 24 hours after saving, not a server expiry guarantee. A rejected key stops Hub monitoring without switching sources.")).font(.caption).foregroundStyle(.secondary)
            }
        }.onAppear { updateStatus() }
    }
    private func updateStatus() {
        do {
            if let credential = try ManifestHubCredential.load() { status = model.tr("Local validity until: ", "Local validity until: ") + credential.expiry.formatted(date: .numeric, time: .shortened) }
            else { status = model.tr("No saved key", "No saved key") }
        } catch { status = error.localizedDescription }
    }
}
struct DiscoveryChartsPanel: View {
    @EnvironmentObject var model: AppModel
    @Binding var isExpanded: Bool
    var body: some View { DiscoveryChartsContent(flow: model.charts, isExpanded: $isExpanded).task { model.charts.load() } }
}
private struct DiscoveryChartsContent: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var flow: DiscoveryChartsFlow
    @Binding var isExpanded: Bool
    var body: some View {
        Panel {
            HStack {
                Button { withAnimation { isExpanded.toggle() } } label: {
                    Label(model.tr("Popular · XiaoHeiHe", "Popular · XiaoHeiHe"), systemImage: isExpanded ? "chevron.down" : "chevron.right").font(.headline)
                }.buttonStyle(.plain).accessibilityValue(model.tr(isExpanded ? "Expanded" : "Collapsed", isExpanded ? "Expanded" : "Collapsed"))
                if flow.loading { ProgressView().controlSize(.small) }
                Spacer()
                Button(model.tr("Refresh charts", "Refresh charts")) { flow.load() }.disabled(flow.loading || flow.loadingMore)
            }
            if isExpanded {
                if flow.loading {
                    Text(model.tr("Loading the latest popular games…", "Loading the latest popular games…")).font(.caption).foregroundStyle(.secondary)
                } else if let updated = flow.updated {
                    Text(model.tr("Updated · ", "Updated · ") + updated.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                }
                if !flow.error.isEmpty {
                    Text(model.tr("Could not load charts: ", "Could not load charts: ") + flow.error).font(.caption).foregroundStyle(.secondary)
                }
                if !flow.popular.isEmpty { DiscoveryChartRow(flow: flow, title: model.tr("Popular", "Popular"), games: flow.popular) }
            }
        }
    }
}
struct ReleaseNotes: View {
    let markdown: String
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(markdown.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, line in
                let heading = line.hasPrefix("#")
                let content = heading ? line.drop(while: { $0 == "#" || $0 == " " }).description : line
                Text((try? AttributedString(markdown: content)) ?? AttributedString(content))
                    .font(heading ? .headline : .caption).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
