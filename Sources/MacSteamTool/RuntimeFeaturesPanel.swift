import SwiftUI
import AppKit
import MacSteamToolCore

struct RuntimeFeaturesPanel: View {
    @EnvironmentObject var model: AppModel
    @ViewState<RuntimeFeatures> private var config = .init()
    @ViewState<String> private var ids = ""
    @ViewState<String> private var status = ""
    @ViewState<RuntimeFeatureStatus?> private var runtimeStatus = nil
    var body: some View {
        Panel {
            Text(model.tr("Ticket consumption and friend presence", "Ticket consumption and friend presence")).font(.headline)
            Text(model.tr("The native extension handles Steam requests from macSteam and NotProton games. You can import tickets saved on this Mac.", "The native extension handles Steam requests from macSteam and NotProton games. You can import tickets saved on this Mac.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(model.tr("Install / update native extension", "Install / update native extension")) { deploy() }.disabled(model.busy || model.steamRunning)
                Text(model.tr("Quit Steam before installing. The original app is backed up.", "Quit Steam before installing. The original app is backed up.")).font(.caption).foregroundStyle(.secondary)
            }
            if let s = runtimeStatus {
                Text("PID \(s.pid) · " + model.tr("Tickets \(s.tickets ? "hooked" : "inactive") · Presence \(s.presence ? "hooked" : "inactive") · Playtime writer \(s.playtimeWriter ? "ready" : "waiting for Steam user")", "Tickets \(s.tickets ? "hooked" : "inactive") · Presence \(s.presence ? "hooked" : "inactive") · Playtime writer \(s.playtimeWriter ? "ready" : "waiting for Steam user")")).font(.caption)
                Text(model.tr("Ownership \(s.ownershipServed) · Encrypted \(s.encryptedServed) · Callbacks \(s.callbacksServed) · Game messages \(s.gamesObserved) · Presence changes \(s.presenceChanged)", "Ownership \(s.ownershipServed) · Encrypted \(s.encryptedServed) · Callbacks \(s.callbacksServed) · Game messages \(s.gamesObserved) · Presence changes \(s.presenceChanged)")).font(.caption).foregroundStyle(.secondary)
                if let sent = s.presenceSent, let count = s.presenceAppsLoaded {
                    Text(model.tr("Active scope: \(count) games · Submitted to Steam: \(sent) · Failed: \(s.presenceFailures ?? 0)", "Active scope: \(count) games · Submitted to Steam: \(sent) · Failed: \(s.presenceFailures ?? 0)")).font(.caption)
                    if let id = s.presenceLastAppID, id > 0, let time = s.presenceLastSentAt, time > 0 {
                        Text(model.tr("Last submission: App \(id) · ", "Last submission: App \(id) · ") + Date(timeIntervalSince1970: Double(time)).formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
                        if let gameID = s.presenceLastGameID {
                            Text(gameID == 0 ? model.tr("Selected game was hidden in that message", "Selected game was hidden in that message") : model.tr("GameID in the outgoing message: \(gameID)", "GameID in the outgoing message: \(gameID)")).font(.caption)
                            if gameID == 480 && id != 480 { Text(model.tr("This message used Spacewar with the game title; Steam may record Spacewar playtime.", "This message used Spacewar with the game title; Steam may record Spacewar playtime.")).font(.caption).foregroundStyle(Palette.amber) }
                            else if (gameID >> 24) & 0xff == 2 { Text(model.tr("This message used a non-Steam shortcut with the game title.", "This message used a non-Steam shortcut with the game title.")).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    Text(model.tr("Friend notifications passed user acceptance. Display and popups follow Steam privacy and notification settings.", "Friend notifications passed user acceptance. Display and popups follow Steam privacy and notification settings.")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(model.tr("Update the native extension and restart Steam to enable automatic presence and send diagnostics.", "Update the native extension and restart Steam to enable automatic presence and send diagnostics.")).font(.caption).foregroundStyle(Palette.amber)
                }
                if s.presenceIdentity != "shortcut-or-spacewar" {
                    Text(model.tr("The loaded extension lacks shortcut-first compatibility presence. Quit Steam, update the extension, then relaunch.", "The loaded extension lacks shortcut-first compatibility presence. Quit Steam, update the extension, then relaunch.")).font(.caption).foregroundStyle(Palette.amber)
                } else if let count = s.presenceShortcutsLoaded, config.presence == .automatic || config.presence == .selected {
                    Text(count > 0 ? model.tr("Non-Steam shortcuts for the current account: \(count)", "Non-Steam shortcuts for the current account: \(count)") : model.tr("No usable non-Steam shortcut for this account; compatibility presence will use Spacewar.", "No usable non-Steam shortcut for this account; compatibility presence will use Spacewar.")).font(.caption).foregroundStyle(.secondary)
                }
            } else { Text(model.tr("The current Steam process has not loaded this extension.", "The current Steam process has not loaded this extension.")).font(.caption).foregroundStyle(Palette.amber) }
            Button(model.tr("Refresh runtime status", "Refresh runtime status")) { runtimeStatus = RuntimeFeatureStatus.current(paths: model.paths) }
            Text(model.tr("Lua addtoken follows import, enable and disable. Sync older Lua files on the Runtime page. Access tokens are sent only to Steam for matching enabled AppIDs.", "Lua addtoken follows import, enable and disable. Sync older Lua files on the Runtime page. Access tokens are sent only to Steam for matching enabled AppIDs.")).font(.caption).foregroundStyle(.secondary)
            if let s = runtimeStatus, let loaded = s.accessTokensLoaded { Text(model.tr("Access tokens: \(loaded) · Applied requests: \(s.accessTokenRequests ?? 0)", "Access tokens: \(loaded) · Applied requests: \(s.accessTokenRequests ?? 0)")).font(.caption) }
            ManifestProviderPanel()
            Divider().padding(.vertical, 5)
            Text(model.tr("Friend game status", "Friend game status")).font(.subheadline.bold())
            Picker(model.tr("Presence mode", "Presence mode"), selection: $config.presence) {
                Text(model.tr("Automatic compatibility presence", "Automatic compatibility presence")).tag(FriendPresence.automatic)
                Text(model.tr("Follow Steam", "Follow Steam")).tag(FriendPresence.unchanged)
                Text(model.tr("Compatibility presence for selected games", "Compatibility presence for selected games")).tag(FriendPresence.selected)
                Text(model.tr("Hide selected games", "Hide selected games")).tag(FriendPresence.none)
            }
            if config.presence == .automatic {
                Text(model.tr("Follows enabled Lua/macSteam games and handles the most recently started game. Uses an existing non-Steam shortcut for this account first, then Spacewar if unavailable. Sent titles follow this app's language and loaded store metadata.", "Follows enabled Lua/macSteam games and handles the most recently started game. Uses an existing non-Steam shortcut for this account first, then Spacewar if unavailable. Sent titles follow this app's language and loaded store metadata.")).font(.caption).foregroundStyle(.secondary)
            } else if config.presence != .unchanged {
                TextField(model.tr("Selected AppIDs, separated by commas", "Selected AppIDs, separated by commas"), text: $ids).textFieldStyle(.roundedBorder)
            }
            if config.presence == .automatic || config.presence == .selected {
                Text(model.tr("Compatibility presence shows the game title using a different identity. The Spacewar fallback may record Spacewar playtime and show Spacewar in notifications. Steam handles friend-side display and notifications.", "Compatibility presence shows the game title using a different identity. The Spacewar fallback may record Spacewar playtime and show Spacewar in notifications. Steam handles friend-side display and notifications.")).font(.caption).foregroundStyle(.secondary)
            }
            Button(model.tr("Save presence settings", "Save presence settings")) { savePresence() }.disabled(model.busy)
            Text(model.tr("Automatic presence is on by default; saved hidden/native settings are preserved. Changes apply on the next game-status message, normally when a game exits or starts.", "Automatic presence is on by default; saved hidden/native settings are preserved. Changes apply on the next game-status message, normally when a game exits or starts.")).font(.caption).foregroundStyle(.secondary)
            Divider().padding(.vertical, 5)
            HStack {
                Text(model.tr("Cached tickets", "Cached tickets")).font(.subheadline.bold()); Spacer()
                Button(model.tr("Import ticket text…", "Import ticket text…")) { importText() }
                Button(model.tr("Import ticket folder…", "Import ticket folder…")) { importFolder() }
            }.disabled(model.busy)
            if config.tickets.isEmpty { Text(model.tr("No tickets. Import a ticket file from this Mac.", "No tickets. Import a ticket file from this Mac.")).font(.caption).foregroundStyle(.secondary) }
            ForEach(config.tickets.keys.sorted(), id: \.self) { key in
                HStack {
                    Text("App \(key)").font(.system(.body, design: .monospaced))
                    Toggle(model.tr("Enable consumption", "Enable consumption"), isOn: Binding(get: { config.tickets[key]?.enabled ?? false }, set: { enabled in updateTicket(key, enabled: enabled) })).toggleStyle(.checkbox)
                    Spacer()
                    Text(model.tr("Bound to ticket account", "Bound to ticket account")).font(.caption).foregroundStyle(.secondary)
                    Button(model.tr("Remove", "Remove")) { updateTicket(key, enabled: nil) }
                }
            }
            Text(model.tr("Tickets are stored in an owner-only local file and consumed only by the matching Steam account. Tickets can expire; importing them does not verify a protected game's launch.", "Tickets are stored in an owner-only local file and consumed only by the matching Steam account. Tickets can expire; importing them does not verify a protected game's launch.")).font(.caption).foregroundStyle(.secondary)
            if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
        }.task { reload() }
    }
    private func reload() {
        do { runtimeStatus = RuntimeFeatureStatus.current(paths: model.paths); config = try RuntimeFeatures.load(paths: model.paths); ids = config.presenceApps.keys.sorted().joined(separator: ", ") }
        catch { model.fail(error) }
    }
    private func savePresence() {
        do {
            let parts = ids.split { $0 == "," || $0 == "，" || $0.isWhitespace }.map(String.init), apps = parts.compactMap(TextUtil.validID)
            let manual = config.presence == .selected || config.presence == .none
            guard !manual || (parts.count == apps.count && !apps.isEmpty) else { throw AppFailure("Select AppIDs for presence control") }
            var fresh = try RuntimeFeatures.load(paths: model.paths); fresh.presence = config.presence
            if manual { fresh.presenceApps = Dictionary(uniqueKeysWithValues: Set(apps).map { id in (String(id), model.games.first(where: { $0.id == id })?.name ?? "App \(id)") }) }
            try fresh.save(paths: model.paths); config = fresh; status = model.tr("Saved. Applies to the next game-status message.", "Saved. Applies to the next game-status message.")
            if fresh.presence == .automatic || fresh.presence == .selected { model.refresh() }
        } catch { model.fail(error) }
    }
    private func updateTicket(_ key: String, enabled: Bool?) {
        do { var fresh = try RuntimeFeatures.load(paths: model.paths); if let enabled { fresh.tickets[key]?.enabled = enabled } else { fresh.tickets.removeValue(forKey: key) }; try fresh.save(paths: model.paths); config = fresh }
        catch { model.fail(error) }
    }
    private func store(_ ticket: CachedSteamTicket) throws {
        var fresh = try RuntimeFeatures.load(paths: model.paths); fresh.tickets[String(ticket.appID)] = ticket; try fresh.save(paths: model.paths); config = fresh
        status = model.tr("Imported and disabled by default. Enable consumption when ready.", "Imported and disabled by default. Enable consumption when ready.")
    }
    private func importText() {
        let p = NSOpenPanel(); p.canChooseDirectories = false
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try store(CachedSteamTicket.parse(FileStore.text(url))) } catch { model.fail(error) }
    }
    private func importFolder() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
        guard p.runModal() == .OK, let folder = p.url else { return }
        do {
            let files = try FileStore.fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "appticket" }
            guard files.count == 1, let file = files.first, let id = TextUtil.validID(file.deletingPathExtension().lastPathComponent) else { throw AppFailure("Select a folder containing one pair of AppID.appticket and AppID.eticket files") }
            try store(CachedSteamTicket(appID: id, ownership: FileStore.read(file), encrypted: FileStore.read(folder.appendingPathComponent("\(id).eticket"))))
        } catch { model.fail(error) }
    }
    private func deploy() {
        model.run(model.tr("Install native extension", "Install native extension"), cancellable: false) {
            let library = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Cloud/cloud_redirect.dylib")
            let backup = try await KernelDeployment.deploy(name: "cloud_redirect.dylib", source: library, paths: model.paths)
            model.needsRestart = true; model.refresh(); status = model.tr("Installed. Backup: ", "Installed. Backup: ") + backup.path
        }
    }
}
