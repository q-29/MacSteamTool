import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MacSteamToolCore

struct AccountsPage: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(title: model.tr("Local Steam accounts", "Local Steam accounts"), subtitle: model.tr("Use login records saved by Steam. Quit Steam before switching.", "Use login records saved by Steam. Quit Steam before switching.")) { Button(model.tr("Open Steam", "Open Steam")) { model.launchSteam() } }
            if model.accounts.isEmpty { Panel { EmptyMessage(icon: "person.crop.circle.badge.questionmark", title: model.tr("No saved local accounts", "No saved local accounts"), detail: model.tr("Sign into Steam and enable remembered login. This app does not collect passwords.", "Sign into Steam and enable remembered login. This app does not collect passwords.")) } }
            ForEach(model.accounts) { account in
                Panel {
                    HStack(spacing: 17) {
                        Image(systemName: "person.crop.circle.fill").font(.system(size: 40)).foregroundStyle(Palette.accent.opacity(0.7))
                        VStack(alignment: .leading, spacing: 5) { Text(account.persona).font(.system(size: 16, weight: .semibold)); Text(account.name).font(.system(size: 12)).foregroundStyle(.secondary) }
                        if account.recent { Pill(text: model.tr("Most recent", "Most recent"), color: Palette.green) }
                        Spacer(); Button(model.tr("Switch & launch", "Switch & launch")) { model.switchAccount(account) }.disabled(model.busy || model.steamRunning)
                    }
                }
            }
            RuntimeFeaturesPanel()
        }
    }
}

struct RuntimePage: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(title: model.tr("Runtime", "Runtime environment"), subtitle: model.tr("Choose Wine or your purchased CrossOver. Native Steam integration is maintained automatically.", "Choose Wine or your purchased CrossOver. Native Steam integration is maintained automatically.")) { Button(model.tr("Check again", "Check again")) { model.refresh() } }
            RuntimeSetupPanel(flow: model.runtimePreparation)
            TranslationRuntimePanel(flow: model.runtimePreparation)
            if !model.testing { FreeRuntimeHealthPanel(flow: model.runtimePreparation) }
            Panel {
                Label(model.tr("Per-game containers", "Per-game containers"), systemImage: "shippingbox").font(.headline)
                Text(model.tr("Create a container for a game, run Windows tools, or back up and restore a whole container.", "Create a container for a game, run Windows tools, or back up and restore a whole container.")).font(.caption).foregroundStyle(.secondary)
                Button(model.tr("Manage game containers", "Manage game containers")) { model.containerAppID = nil; model.page = .containers }
            }
            DisclosureGroup(model.tr("Diagnostics and recovery (advanced)", "Diagnostics and recovery (advanced)")) {
                VStack(alignment: .leading, spacing: 22) {
                    Panel {
                        HStack(spacing: 15) {
                            Image(systemName: model.runtime.bothInjected ? "checkmark.shield" : "exclamationmark.shield").font(.system(size: 32)).foregroundStyle(model.runtime.bothInjected ? Palette.green : Palette.amber)
                            VStack(alignment: .leading, spacing: 7) {
                                Text(model.runtime.bothInjected ? model.tr("Native Steam integration is configured", "Native Steam integration is configured") : model.tr("Native Steam integration needs preparation", "Native Steam integration needs preparation")).font(.system(size: 18, weight: .semibold))
                                Text(model.tr("Built-in integration components update with this app and are initialized and maintained automatically. Configuration and loading diagnostics appear here.", "Built-in integration components update with this app and are initialized and maintained automatically. Configuration and loading diagnostics appear here.")).font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Panel {
                        Label(model.tr("Integration diagnostics", "Integration diagnostics"), systemImage: "stethoscope").font(.headline)
                        InfoLine(title: model.tr("Configuration", "Configuration"), value: model.runtime.configExists ? model.tr("Found", "Found") : model.tr("Missing", "Missing"))
                        InfoLine(title: model.tr("Current Steam compatibility data", "Current Steam compatibility data"), value: model.runtime.macSteamSignature && model.runtime.notProtonSignature ? model.tr("Found", "Found") : model.tr("Unconfirmed", "Unconfirmed"))
                        InfoLine(title: model.tr("Content integration loading", "Content integration loading"), value: model.runtime.macSteamLoaded.isEmpty ? model.tr("No success record for this process", "No success record for this process") : model.runtime.macSteamLoaded)
                        InfoLine(title: model.tr("Game launch integration loading", "Game launch integration loading"), value: model.runtime.notProtonLoaded.isEmpty ? model.tr("No success record for this process", "No success record for this process") : model.runtime.notProtonLoaded)
                        Divider().padding(.vertical, 8)
                        InfoLine(title: "Wine", value: FreeRuntime.installedRoot(model.paths) == nil ? model.tr("Not installed", "Not installed") : (FreeRuntime.graphicsReady(model.paths) ? model.tr("Ready", "Ready") : model.tr("Graphics update available", "Graphics update available")))
                        InfoLine(title: "CrossOver", value: "\(model.runtime.runners.count) " + model.tr("runners", "runners"))
                        InfoLine(title: model.tr("Per-game environments", "Per-game environments"), value: String(model.runtime.prefixCount))
                    }
                    RuntimeActions()
                    Panel {
                        Text("Steam").font(.headline)
                        InfoLine(title: model.tr("Application", "Application"), value: model.paths.steamApp.path)
                        InfoLine(title: model.tr("Data directory", "Data directory"), value: model.paths.steam.path)
                        InfoLine(title: model.tr("Client build", "Client build"), value: model.runtime.build.isEmpty ? model.tr("Unknown", "Unknown") : model.runtime.build)
                        InfoLine(title: model.tr("Running MacSteamTool architecture", "Running MacSteamTool architecture"), value: AppUpdates.architecture)
                        InfoLine(title: model.tr("Steam executable architectures", "Steam executable architectures"), value: model.runtime.steamArchitectures.isEmpty ? model.tr("Unknown", "Unknown") : model.runtime.steamArchitectures.map(\.rawValue).joined(separator: " / "))
                        if let running = model.runtime.runningSteamArchitecture {
                            InfoLine(title: model.tr("Running Steam architecture", "Running Steam architecture"), value: running.rawValue)
                        }
                        InfoLine(title: model.tr("Library folders", "Library folders"), value: SteamLibrary.libraries(model.paths).map(\.path).joined(separator: "\n"))
                        Divider().padding(.vertical, 8)
                        InfoLine(title: model.tr("Integration files", "Integration files"), value: model.runtime.bothInjected ? model.tr("Complete", "Complete") : model.tr("Awaiting automatic preparation", "Awaiting automatic preparation"))
                        HStack { Button(model.tr("Launch Steam", "Launch Steam")) { model.launchSteam() }; Button(model.tr("Restart Steam", "Restart Steam")) { model.restartSteam() }.disabled(model.busy); Spacer(); Button(model.tr("Steam logs", "Steam logs")) { model.openFolder(model.paths.steam.appendingPathComponent("logs")) } }.padding(.top, 12)
                    }
                    Panel {
                        Text(model.tr("Activity log", "Activity log")).font(.headline)
                        if !model.runtime.runtimeWarnings.isEmpty { Text(model.runtime.runtimeWarnings.joined(separator: "\n")).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.amber).textSelection(.enabled) }
                        if model.eventLog.isEmpty { Text(model.tr("No recorded operations", "No recorded operations")).foregroundStyle(.secondary).font(.caption) }
                        Text(model.eventLog.prefix(25).joined(separator: "\n")).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    SteamCompatibilityPanel()
                }.padding(.top, 12)
            }
        }
    }
}

struct SettingsPage: View {
    var standalone = false
    @EnvironmentObject var model: AppModel
    @ViewState<Bool> private var migrateLua = true
    var body: some View {
        VStack(spacing: 0) {
            if standalone {
                header.padding(.leading, windowControlsInset).padding(.trailing, 24).padding(.top, 10)
                    .background(WindowHeaderBackground())
            }
            settingsList
        }
    }

    private var header: some View {
        PageHeader(title: model.tr("Make it yours", "Make it yours"), subtitle: model.tr("Appearance, locations and content sources. Save to apply changes.", "Appearance, locations and content sources. Save to apply changes.")) {
            Button(model.tr("Save settings", "Save settings")) { model.savePreferences(migrateLua: migrateLua) }
                .buttonStyle(.borderedProminent).disabled(model.busy)
        }
    }

    private var settingsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !standalone { header }
                Panel {
                    Text(model.tr("Appearance & behavior", "Appearance & behavior")).font(.headline)
                    Picker(model.tr("Language", "Language"), selection: $model.preferences.language) { Text("Simplified Chinese").tag("zh"); Text("English").tag("en") }.frame(maxWidth: 330)
                    Picker(model.tr("Theme", "Theme"), selection: $model.preferences.theme) { Text(model.tr("System", "System")).tag("system"); Text(model.tr("Light", "Light")).tag("light"); Text(model.tr("Dark", "Dark")).tag("dark") }.pickerStyle(.segmented).frame(maxWidth: 420)
                    Toggle(model.tr("Translucent background", "Translucent background"), isOn: Binding(get: { model.preferences.materialBackground == true }, set: { model.preferences.materialBackground = $0 }))
                    Toggle(model.tr("Refresh when files change", "Refresh when files change"), isOn: $model.preferences.autoRefresh)
                    Toggle(model.tr("Fetch game names automatically", "Fetch game names automatically"), isOn: $model.preferences.autoMetadata)
                }
                Panel {
                    Text(model.tr("Local folders", "Local folders")).font(.headline)
                    pathField("Steam.app", value: $model.preferences.steamAppPath, placeholder: model.defaults.steamApp.path, app: true)
                    pathField(model.tr("Steam data", "Steam data"), value: $model.preferences.steamPath, placeholder: model.defaults.steam.path)
                    pathField("Lua", value: $model.preferences.luaPath, placeholder: model.defaults.lua.path)
                    Toggle(model.tr("Migrate Lua files, including disabled games, when changing or resetting the folder", "Migrate Lua files, including disabled games, when changing or resetting the folder"), isOn: $migrateLua)
                    Text(model.tr("Leave blank for the default folder. Quit Steam before migration. Switch only after copy verification; originals are retained and conflicts are not overwritten.", "Leave blank for the default folder. Quit Steam before migration. Switch only after copy verification; originals are retained and conflicts are not overwritten.")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Panel {
                    Text(model.tr("Content sources", "Content sources")).font(.headline)
                    Text("Depot keys · HTTPS").font(.caption).foregroundStyle(.secondary)
                    TextField("https://…/depotkeys.json", text: $model.preferences.depotKeysURL).textFieldStyle(.roundedBorder)
                    Text("Manifest request code · {depot} / {manifest}").font(.caption).foregroundStyle(.secondary)
                    TextField("https://…/{depot}/{manifest}", text: $model.preferences.manifestURL).textFieldStyle(.roundedBorder)
                    Toggle(model.tr("Try other built-in HTTPS sources and Steam CDNs on failure", "Try other built-in HTTPS sources and Steam CDNs on failure"), isOn: Binding(get: { model.preferences.manifestFallbacks != false }, set: { model.preferences.manifestFallbacks = $0 }))
                    HStack {
                        Button(model.tr("Update depot key cache", "Update depot key cache")) {
                            model.run(model.tr("Update depot keys", "Update depot keys")) { let count = try await model.content.refreshKeys(preferences: model.preferences); model.log("\(count) depot keys") }
                        }.disabled(model.busy)
                        Button(model.tr("Open cache", "Open cache")) { model.openFolder(model.paths.cache) }
                    }.padding(.top, 8)
                    LibraryFallbackSettings()
                }
                Panel {
                    Text(model.tr("MCP server", "MCP server")).font(.headline)
                    Toggle(model.tr("Enable built-in MCP server", "Enable built-in MCP server"), isOn: Binding(
                        get: { model.preferences.mcpEnabled == true },
                        set: { model.preferences.mcpEnabled = $0 }
                    ))
                    Text(model.tr("Exposes local Steam library diagnostics over Streamable HTTP on 127.0.0.1 only. Disabled by default. Save settings to start or stop the server.", "Exposes local Steam library diagnostics over Streamable HTTP on 127.0.0.1 only. Disabled by default. Save settings to start or stop the server.")).font(.system(size: 11)).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Text(model.tr("Port", "Port")).font(.system(size: 11))
                        TextField("48765", value: Binding(
                            get: { model.preferences.mcpPort ?? Preferences.defaultMCPPort },
                            set: { model.preferences.mcpPort = $0 }
                        ), format: .number).textFieldStyle(.roundedBorder).frame(width: 86)
                        Toggle(model.tr("Allow write tool", "Allow write tool"), isOn: Binding(
                            get: { model.preferences.mcpAllowWrites == true },
                            set: { model.preferences.mcpAllowWrites = $0 }
                        )).disabled(model.preferences.mcpEnabled != true)
                        Spacer()
                        Text(model.mcpStatus).font(.caption).foregroundStyle(model.mcpEndpoint.isEmpty ? Color.secondary : Color.green)
                    }
                    if !model.mcpEndpoint.isEmpty {
                        HStack {
                            Text("Endpoint").font(.system(size: 11)).foregroundStyle(.secondary)
                            Text(model.mcpEndpoint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    if !model.mcpToken.isEmpty {
                        HStack {
                            Text("Bearer token").font(.system(size: 11)).foregroundStyle(.secondary)
                            Text(model.mcpToken).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    HStack {
                        Button(model.tr("Copy agent setup", "Copy agent setup")) { model.copyMCPAgentSetup() }.disabled(model.mcpEndpoint.isEmpty)
                            .help(model.tr("Copies a ready-to-send prompt with MCP connection details and a built-in system prompt", "Copies a ready-to-send prompt with MCP connection details and a built-in system prompt"))
                        Button(model.tr("Copy MCP configuration", "Copy MCP configuration")) { model.copyMCPConfiguration() }.disabled(model.mcpEndpoint.isEmpty)
                        Button(model.tr("Copy token", "Copy token")) { model.copyMCPToken() }.disabled(model.mcpToken.isEmpty)
                        Button(model.tr("Regenerate token", "Regenerate token")) { model.rotateMCPToken() }.disabled(model.preferences.mcpEnabled != true)
                    }
                    Text(model.tr("Clients authenticate with Authorization: Bearer <token>. Copy agent setup copies a prompt with connection details and the built-in system prompt. Write tools are off unless allowed above; enabling or disabling a game creates a backup first. Restart Steam after changing a game.", "Clients authenticate with Authorization: Bearer <token>. Copy agent setup copies a prompt with connection details and the built-in system prompt. Write tools are off unless allowed above; enabling or disabling a game creates a backup first. Restart Steam after changing a game.")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                DownloadPreferencesPanel()
                CachePanel()
                UpdatePanel()
                FeedbackPanel()
                Panel {
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
                    Text(model.tr("Version \(version)", "Version \(version)")).font(.headline)
                }
            }.padding(standalone ? 24 : 0)
        }
    }
    private func pathField(_ label: String, value: Binding<String>, placeholder: String, app: Bool = false) -> some View {
        HStack {
            Text(label).font(.system(size: 11)).frame(width: 95, alignment: .leading)
            TextField(placeholder, text: value).textFieldStyle(.roundedBorder).font(.system(size: 10))
            Button { let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = app; if panel.runModal() == .OK, let url = panel.url { value.wrappedValue = url.path } } label: { Image(systemName: "folder") }
        }.padding(.vertical, 3)
    }
}
