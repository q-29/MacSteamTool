import SwiftUI
import AppKit
import MacSteamToolCore

extension AppModel {
    var currentBuild: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1") ?? 1 }
    func checkForUpdates(silent: Bool = false) async {
        let text = preferences.updateFeed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let feed = AppUpdates.feedURL(text) else {
            if !silent { updateStatus = tr("Set this port's HTTPS signed feed, or import a local update.", "Set this port's HTTPS signed feed, or import a local update.") }; return
        }
        do {
            if let (signed, release) = try await AppUpdates.check(feed: feed, publicKey: AppUpdates.publicKey(), currentBuild: currentBuild) {
                availableUpdate = signed; updateStatus = tr("Update available: ", "Update available: ") + release.version + " · build \(release.build)\n" + release.notes
                if silent { log(updateStatus) }
            } else { availableUpdate = nil; updateStatus = tr("Up to date for this feed.", "Up to date for this feed.") }
        } catch { updateStatus = error.localizedDescription; if !silent { fail(error) } }
    }
    func prepareUpdate(archive: URL? = nil) {
        guard let signed = availableUpdate else { return }
        run(tr("Verify and prepare update", "Verify and prepare update")) { [self] in
            preparedUpdate = try await AppUpdates.prepare(signed, publicKey: AppUpdates.publicKey(), archive: archive, staging: paths.data.appendingPathComponent("Updates"), currentBuild: currentBuild, mirror: preferences.downloadMirror)
            updateStatus = tr("Update verified. Installing restarts MacSteamTool; Steam and games keep running.", "Update verified. Installing restarts MacSteamTool; Steam and games keep running.")
        }
    }
    func installUpdate() {
        guard let prepared = preparedUpdate else { return }
        run(tr("Install application update", "Install application update"), cancellable: false) { [self] in
            let target = Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath()
            let hash = try await Task.detached { (try AppUpdates.treeHash(prepared.application), try AppUpdates.treeHash(target)) }.value
            let plan = UpdateInstallPlan(source: prepared.application, target: target, expectedSource: hash.0, expectedTarget: hash.1, parentPID: ProcessInfo.processInfo.processIdentifier, build: prepared.release.build)
            let helper = prepared.folder.appendingPathComponent("MacSteamToolUpdater"), planURL = prepared.folder.appendingPathComponent("install.json")
            if FileStore.fm.fileExists(atPath: helper.path) { try FileStore.fm.removeItem(at: helper) }
            try FileStore.fm.copyItem(at: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/MacSteamToolUpdater"), to: helper)
            try FileStore.json(plan, to: planURL)
            let process = Process(); process.executableURL = helper; process.arguments = [planURL.path]
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice; try process.run()
            NSApp.terminate(nil)
        }
    }
}
struct UpdatePanel: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Panel {
            Text(model.tr("Application updates", "Application updates")).font(.headline)
            TextField(model.tr("HTTPS signed feed ({arch} selects the current architecture)", "HTTPS signed feed ({arch} selects the current architecture)"), text: Binding(get: { model.preferences.updateFeed ?? "" }, set: { model.preferences.updateFeed = $0 })).textFieldStyle(.roundedBorder)
            Toggle(model.tr("Check for updates on launch", "Check for updates on launch"), isOn: Binding(get: { model.preferences.automaticallyCheckUpdates == true }, set: { model.preferences.automaticallyCheckUpdates = $0 }))
            HStack {
                Button(model.tr("Check now", "Check now")) { model.run(model.tr("Check updates", "Check updates")) { await model.checkForUpdates() } }
                Button(model.tr("Import signed update…", "Import signed update…")) { importLocal() }
                if model.availableUpdate != nil { Button(model.tr("Download and verify", "Download and verify")) { model.prepareUpdate() } }
                if model.preparedUpdate != nil { Button(model.tr("Install and restart app", "Install and restart app")) { model.installUpdate() }.buttonStyle(.borderedProminent) }
            }.disabled(model.busy)
            Text(model.tr("Accepts updates signed by this port's public key. Verifies contents and code signatures, and retains the previous application for Finder recovery.", "Accepts updates signed by this port's public key. Verifies contents and code signatures, and retains the previous application for Finder recovery.")).font(.caption).foregroundStyle(.secondary)
            if !model.updateStatus.isEmpty { ReleaseNotes(markdown: model.updateStatus) }
        }
    }
    private func importLocal() {
        let p = NSOpenPanel(); p.message = model.tr("Select the signed release.json", "Select the signed release.json"); p.allowedFileTypes = ["json"]
        guard p.runModal() == .OK, let feed = p.url else { return }
        model.run(model.tr("Read local update", "Read local update")) {
            guard let (signed, _) = try await AppUpdates.check(feed: feed, publicKey: AppUpdates.publicKey(), currentBuild: model.currentBuild, allowFile: true) else { model.updateStatus = model.tr("The update is not newer than this version.", "The update is not newer than this version."); return }
            model.availableUpdate = signed
            let zip = NSOpenPanel(); zip.message = model.tr("Select the matching ZIP archive", "Select the matching ZIP archive"); zip.allowedFileTypes = ["zip"]
            guard zip.runModal() == .OK, let archive = zip.url else { return }
            model.preparedUpdate = try await AppUpdates.prepare(signed, publicKey: AppUpdates.publicKey(), archive: archive, staging: model.paths.data.appendingPathComponent("Updates"), currentBuild: model.currentBuild)
            model.updateStatus = model.tr("Local update verified and ready to install.", "Local update verified and ready to install.") + (model.preparedUpdate.map { "\n" + $0.release.notes } ?? "")
        }
    }
}
