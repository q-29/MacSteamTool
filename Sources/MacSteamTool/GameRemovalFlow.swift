import SwiftUI
import MacSteamToolCore

struct RemovalRequest: Identifiable {
    let id = UUID()
    let games: [Game]
    let plans: [GameRemovalPlan]
    let problem: String?
}
struct SaveRecoveryRequest: Identifiable {
    let id = UUID()
    let appIDs: [Int]
    var backups: [GameSaveBackup]
    var containers: [ContainerBackup] = []
}

extension AppModel {
    func requestGameRemoval(_ games: [Game]) {
        guard !busy, !games.isEmpty else { return }
        selectedGame = nil
        do { removalRequest = RemovalRequest(games: games, plans: try games.map { try GameRemoval.plan(game: $0, paths: paths) }, problem: nil) }
        catch { removalRequest = RemovalRequest(games: games, plans: [], problem: error.localizedDescription) }
    }
    func confirmGameRemoval(deleteFiles: Bool) {
        guard !busy, let request = removalRequest else { return }
        if deleteFiles && (request.problem != nil || steamRunning) { return }
        removalRequest = nil
        run(tr("Remove game", "Remove game"), cancellable: false) {
            try SaveGameMetadataStore.remember(paths: self.paths, games: request.games,
                localized: request.games.compactMap { self.metadata[$0.id] }, language: self.language)
            for game in request.games { try await self.covers.retainCached(appID: game.id, steam: self.paths.steam) }
            if deleteFiles {
                let fixture = self.testing
                var completed = 0
                do {
                    for plan in request.plans {
                        let retained = try await GameRemoval.perform(plan, paths: self.paths, requireIdle: {
                            if !fixture { try GameContainers.requireIdle() }
                        })
                        completed += 1
                        if !retained.isEmpty { self.log(self.tr("Could not move to Trash; retained at: ", "Could not move to Trash; retained at: ") + retained.map(\.path).joined(separator: "\n")) }
                    }
                } catch {
                    self.refresh()
                    throw AppFailure(self.tr("Completed \(completed)/\(request.games.count) games. ", "Completed \(completed)/\(request.games.count) games. ") + error.localizedDescription)
                }
            } else { try self.service.batch(request.games, action: .remove) }
            self.needsRestart = true; self.refresh()
        }
    }
    func offerSaveRecovery(_ ids: [Int]) {
        do {
            let records = try SaveRecovery.latest(appIDs: ids, paths: paths)
            guard !records.isEmpty || !GameContainers.removalBackups(appIDs: ids, paths: paths).isEmpty else { return }
            let combined = Array(Set(ids + (saveRecoveryRequest?.appIDs ?? []))).sorted()
            saveRecoveryRequest = SaveRecoveryRequest(appIDs: combined, backups: try SaveRecovery.latest(appIDs: combined, paths: paths), containers: GameContainers.removalBackups(appIDs: combined, paths: paths))
            remindedSaveApps.formUnion(ids)
        } catch { log(error.localizedDescription) }
    }
    func remindSaveRecoveryIfReady() {
        guard !busy, !steamRunning, pendingImport == nil, saveRecoveryRequest == nil, removalRequest == nil else { return }
        let ids = (saveManagerState.pendingReinstallRestores ?? []).filter { !remindedSaveApps.contains($0) }
        for id in ids {
            guard games.contains(where: { $0.id == id && $0.enabled }),
                  let backups = try? SaveRecovery.latest(appIDs: [id], paths: paths),
                  backups.contains(where: { (try? SaveRecovery.destination($0, paths: paths)) != nil }) ||
                  (!GameContainers.removalBackups(appIDs: [id], paths: paths).isEmpty && (try? SaveRecovery.installedGame(id, paths: paths)) != nil) else { continue }
            offerSaveRecovery([id])
        }
    }
    func deferSaveRecovery(_ later: Bool) {
        guard !busy, let request = saveRecoveryRequest else { return }
        do {
            try SaveManagerStore.remindAfterInstall(request.appIDs, enabled: later, paths: paths)
            if later {
                for id in request.appIDs {
                    let readySave = request.backups.contains { $0.appID == id && (try? SaveRecovery.destination($0, paths: paths)) != nil }
                    let readyContainer = request.containers.contains { $0.appID == id && (try? SaveRecovery.installedGame(id, paths: paths)) != nil }
                    if steamRunning || !(readySave || readyContainer) { remindedSaveApps.remove(id) }
                }
            }
            saveRecoveryRequest = nil
            refreshSaveManager()
        } catch { fail(error) }
    }
    func importRecoveredContainer(_ backup: ContainerBackup) {
        guard !busy, !steamRunning else { return }
        let paths = paths, fixture = testing
        run(tr("Restore container and saves", "Restore container and saves"), cancellable: false) {
            try await SaveRecovery.restoreContainer(backup, paths: paths, requireIdle: { if !fixture { try GameContainers.requireIdle() } })
            self.saveRecoveryRequest?.containers.removeAll { $0.id == backup.id }
            let directory = backup.runtime.subdirectory
            let marker = "/steamapps/compatdata/\(backup.appID)/" + (directory.isEmpty ? "" : directory + "/") + "pfx/"
            self.saveRecoveryRequest?.backups.removeAll { $0.appID == backup.appID && $0.source.contains(marker) }
            if self.saveRecoveryRequest?.backups.isEmpty == true && self.saveRecoveryRequest?.containers.isEmpty == true {
                if let ids = self.saveRecoveryRequest?.appIDs { try SaveManagerStore.remindAfterInstall(ids, enabled: false, paths: paths) }
                self.saveRecoveryRequest = nil
            }
            self.refresh()
        }
    }
    func importRecoveredSave(_ backup: GameSaveBackup) {
        guard !busy, !steamRunning else { return }
        let paths = paths, fixture = testing
        run(tr("Restore game saves", "Restore game saves"), cancellable: false) {
            try await Task.detached {
                try await SaveRecovery.restore(backup, paths: paths, requireIdle: { if !fixture { try GameContainers.requireIdle() } })
            }.value
            self.saveRecoveryRequest?.backups.removeAll { $0.id == backup.id }
            if self.saveRecoveryRequest?.backups.isEmpty == true && self.saveRecoveryRequest?.containers.isEmpty == true {
                if let ids = self.saveRecoveryRequest?.appIDs { try SaveManagerStore.remindAfterInstall(ids, enabled: false, paths: paths) }
                self.saveRecoveryRequest = nil
            }
            self.saveManagerStatus = self.tr("Saves restored; launch the game to continue.", "Saves restored; launch the game to continue.")
            self.refresh()
        }
    }
}

struct GameRemovalSheet: View {
    @EnvironmentObject var model: AppModel
    let request: RemovalRequest
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(canClose: !model.busy, onClose: { model.removalRequest = nil }) {
                Text(model.tr("Also remove installed game files?", "Also remove installed game files?")).font(.title2.bold())
            }
            Text(request.games.map(\.name).joined(separator: "、"))
            Text(model.tr("Removing entries keeps games and saves. Full removal verifies local save backups and backs up containers, then moves installed games, containers and detected save folders to Trash. Cloud saves are retained.", "Removing entries keeps games and saves. Full removal verifies local save backups and backs up containers, then moves installed games, containers and detected save folders to Trash. Cloud saves are retained.")).font(.callout)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(request.plans, id: \.game.id) { plan in
                        Text(plan.game.name).font(.headline)
                        ForEach(plan.targets, id: \.path) { Text($0.path).font(.caption.monospaced()).textSelection(.enabled) }
                        Text(model.tr("Detected \(plan.saves.count) save folders. Add any unlisted custom saves in Save management first.", "Detected \(plan.saves.count) save folders. Add any unlisted custom saves in Save management first.")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let problem = request.problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.steamRunning { Text(model.tr("Quit Steam and games before full removal.", "Quit Steam and games before full removal.")).foregroundStyle(.orange) }
            HStack {
                Button(model.tr("Cancel", "Cancel")) { model.removalRequest = nil }
                Spacer()
                Button(model.tr("Remove entries only", "Remove entries only")) { model.confirmGameRemoval(deleteFiles: false) }
                Button(model.tr("Back up saves and remove files", "Back up saves and remove files"), role: .destructive) { model.confirmGameRemoval(deleteFiles: true) }
                    .disabled(request.problem != nil || model.steamRunning)
            }.disabled(model.busy)
        }.padding(24).frame(width: 760, height: 530).interactiveDismissDisabled(model.busy)
    }
}

struct ReinstallSaveRecoverySheet: View {
    @EnvironmentObject var model: AppModel
    let request: SaveRecoveryRequest
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(canClose: !model.busy, onClose: { model.deferSaveRecovery(false) }) {
                Text(model.tr("Previous save backups found", "Previous save backups found")).font(.title2.bold())
            }
            Text(model.tr("Import a backup to continue your progress? The latest backup for each original folder is shown. Backups are verified and current saves are backed up before replacement.", "Import a backup to continue your progress? The latest backup for each original folder is shown. Backups are verified and current saves are backed up before replacement."))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(request.containers) { backup in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("AppID \(backup.appID) · " + (backup.isWine ? "Wine" : "CrossOver")).font(.headline)
                            Text(model.tr("Full container backup includes registry saves and settings. Restoring replaces the container after backing up the current one. Alternatively, restore individual save folders below.", "Full container backup includes registry saves and settings. Restoring replaces the container after backing up the current one. Alternatively, restore individual save folders below.")).font(.caption)
                            Button(model.tr("Restore full container and saves", "Restore full container and saves")) { model.importRecoveredContainer(backup) }
                                .disabled(model.busy || model.steamRunning || (try? SaveRecovery.installedGame(backup.appID, paths: model.paths)) == nil)
                        }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                    ForEach(request.backups) { backup in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("AppID \(backup.appID) · \(backup.created.formatted()) · \(backup.fileCount) files").font(.headline)
                            Text(backup.source).font(.caption.monospaced()).textSelection(.enabled)
                            if let target = try? SaveRecovery.destination(backup, paths: model.paths) {
                                Text(model.tr("Restore to: ", "Restore to: ") + target.path).font(.caption)
                                Button(model.tr("Import this save backup", "Import this save backup")) { model.importRecoveredSave(backup) }.disabled(model.steamRunning || model.busy)
                            } else { Text(model.tr("Install the game and prepare its container before restoring.", "Install the game and prepare its container before restoring.")).font(.caption).foregroundStyle(.orange) }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            if model.steamRunning { Text(model.tr("Quit Steam and games before restoring saves.", "Quit Steam and games before restoring saves.")).foregroundStyle(.orange) }
            if let message = model.message { Text(message.detail).font(.caption).foregroundStyle(.red) }
            HStack {
                Button(model.tr("Not now", "Not now")) { model.deferSaveRecovery(false) }
                Spacer()
                Button(model.tr("Remind me after installation", "Remind me after installation")) { model.deferSaveRecovery(true) }
            }.disabled(model.busy)
        }.padding(24).frame(width: 760, height: 550).interactiveDismissDisabled()
    }
}
