import SwiftUI
import AppKit
import MacSteamToolCore

struct TranslationRuntimePanel: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var flow: RuntimePreparationController
    @ViewState<Bool> private var useCrossOver = false
    @ViewState<String> private var crossOver = "/Applications/CrossOver.app"
    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                Label(model.tr("Game compatibility layers", "Game compatibility layers"), systemImage: "cpu").font(.headline)
                if flow.ready && !model.testing { Label(model.tr("Native Steam integration ready · Managed automatically", "Native Steam integration ready · Managed automatically"), systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary) }
                Picker(model.tr("Add compatibility layer", "Add compatibility layer"), selection: $useCrossOver) {
                    Text("Wine").tag(false)
                    Text(model.tr("Purchased CrossOver", "Purchased CrossOver")).tag(true)
                }.pickerStyle(.segmented)
                if useCrossOver {
                    Text(model.tr("Use CrossOver that you have purchased and activated. MacSteamTool prepares it and connects it to native Steam automatically.", "Use CrossOver that you have purchased and activated. MacSteamTool prepares it and connects it to native Steam automatically.")).font(.subheadline)
                    HStack {
                        TextField("CrossOver.app", text: $crossOver)
                        Button(model.tr("Choose…", "Choose…")) {
                            let panel = NSOpenPanel(); panel.allowedContentTypes = [.applicationBundle]
                            panel.canChooseFiles = true; panel.canChooseDirectories = false
                            if panel.runModal() == .OK, let url = panel.url { crossOver = url.path }
                        }
                    }
                    if model.testing {
                        Text(model.tr("The isolated session verifies the selected CrossOver app.", "The isolated session verifies the selected CrossOver app.")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(model.tr("The first setup needs an internet connection to prepare the required files. The user supplies the CrossOver license.", "The first setup needs an internet connection to prepare the required files. The user supplies the CrossOver license.")).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Button(model.tr("Find an existing Wine or CrossOver in the setup guide", "Find an existing Wine or CrossOver in the setup guide")) { model.page = .guide }.buttonStyle(.link)
                    Text(model.tr("Setup downloads Wine, DXVK and D3DMetal. Choose a renderer, High Resolution and other options in each game’s Steam Properties → Compatibility.", "Setup downloads Wine, DXVK and D3DMetal. Choose a renderer, High Resolution and other options in each game’s Steam Properties → Compatibility.")).font(.subheadline)
                    Link(model.tr("Wine runner source and release", "Wine runner source and release"), destination: URL(string: "https://github.com/Drustburn/steamplay-mac/releases/tag/v2026.10.13")!).font(.caption)
                    Text(FreeRuntime.installedRoot(model.testing ? model.defaults : model.paths) == nil ? model.tr("MacSteamTool Wine is not installed", "MacSteamTool Wine is not installed") : FreeRuntime.graphicsReady(model.testing ? model.defaults : model.paths) ? model.tr("Wine is installed", "Wine is installed") : model.tr("Select Use Wine to update this installation’s graphics components.", "Select Use Wine to update this installation’s graphics components.")).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(useCrossOver ? model.tr("Use CrossOver", "Use CrossOver") : model.tr("Use Wine", "Use Wine")) {
                        model.chooseTranslationBackend(useCrossOver ? .crossOver(URL(fileURLWithPath: crossOver)) : .wine)
                    }.buttonStyle(.borderedProminent)
                        .disabled(model.busy || (useCrossOver && crossOver.isEmpty))
                    if flow.pendingBackend != nil { Text(model.tr("Choice saved; automatic preparation is pending", "Choice saved; automatic preparation is pending")).font(.caption).foregroundStyle(.secondary) }
                }
                if !model.testing {
                    RuntimeCompatibilityDefaults(useCrossOver: useCrossOver, state: flow.state)
                    Text(model.tr("Your choice becomes the default backend. Games with individual runtime settings keep their choices. Wine and CrossOver use separate environments; existing saves are preserved.", "Your choice becomes the default backend. Games with individual runtime settings keep their choices. Wine and CrossOver use separate environments; existing saves are preserved.")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct RuntimeCompatibilityDefaults: View {
    @EnvironmentObject var model: AppModel
    let useCrossOver: Bool
    let state: RuntimePreparationController.State
    @ViewState<[ContainerBackend]> private var backends = []
    @ViewState<String> private var selectedID = ""
    @ViewState<[String: String]> private var settings = [:]

    var body: some View {
        Group {
            if let backend = backends.first(where: { $0.id == selectedID }) {
                let config = RunnerCompatibility(backend: backend, paths: model.paths)
                let renderer = settings["CX_GRAPHICS_BACKEND"].flatMap(GraphicsRenderer.init(rawValue:)) ?? .automatic
                DisclosureGroup(model.tr("Default compatibility settings", "Default compatibility settings")) {
                    VStack(alignment: .leading, spacing: 9) {
                        if backends.count > 1 {
                            Picker(model.tr("Runner version", "Runner version"), selection: $selectedID) {
                                ForEach(backends) { Text($0.name).tag($0.id) }
                            }
                        }
                        Text(backend.isWine
                             ? model.tr("Applies to Wine and CrossOver runners that inherit Rosetta defaults.", "Applies to Wine and CrossOver runners that inherit Rosetta defaults.")
                             : model.tr("Applies to this CrossOver version.", "Applies to this CrossOver version."))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(config.options(for: renderer)) { option in
                            let label = model.tr(option.chinese, option.english)
                            let binding = Binding(get: { option.value(in: settings) }, set: { value in
                                do { try config.set(value, for: option); settings = try config.settings() }
                                catch { model.fail(error) }
                            })
                            if let choices = option.choices {
                                Picker(label, selection: binding) {
                                    ForEach(choices, id: \.self) { Text(choiceName($0)).tag($0) }
                                }
                            } else {
                                Toggle(label, isOn: Binding(get: { binding.wrappedValue == "1" },
                                                           set: { binding.wrappedValue = $0 ? "1" : "0" }))
                            }
                        }
                        .disabled(model.busy || model.steamRunning)
                        Text(model.tr("Quit Steam to edit defaults. They apply on the next game launch. Override them per game in Steam Properties → Compatibility.", "Quit Steam to edit defaults. They apply on the next game launch. Override them per game in Steam Properties → Compatibility."))
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.top, 5)
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: useCrossOver) { _, _ in reload() }
        .onChange(of: state) { _, _ in reload() }
        .onChange(of: model.steamRunning) { _, _ in reload() }
        .onChange(of: selectedID) { _, _ in readSettings() }
    }

    private func choiceName(_ value: String) -> String {
        if value.isEmpty { return model.tr("Off", "Off") }
        if value == "auto" { return model.tr("Automatic", "Automatic") }
        return GraphicsRenderer(rawValue: value)?.name ?? value
    }
    private func reload() {
        do {
            backends = try GameContainers.backends(model.paths).filter {
                useCrossOver ? !$0.isWine : $0.runtime == .managedWine && FreeRuntime.graphicsReady(model.paths)
            }
            if !backends.contains(where: { $0.id == selectedID }) { selectedID = backends.first?.id ?? "" }
            readSettings()
        } catch { model.fail(error) }
    }
    private func readSettings() {
        guard let backend = backends.first(where: { $0.id == selectedID }) else { return }
        do { settings = try RunnerCompatibility(backend: backend, paths: model.paths).settings() }
        catch { model.fail(error) }
    }
}
