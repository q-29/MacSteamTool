import SwiftUI
import MacSteamToolCore

struct AchievementEditorSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ViewState<String> private var filter = ""
    @ViewState<Bool> private var confirmDiscard = false
    let game: Game

    private var loaded: Bool { model.loadedAchievementApp == game.id }
    private var saveTitle: String {
        model.achievementBackend == "compatibility" ? model.tr("Save compatibility record", "Save compatibility record") : model.tr("Save to Steam", "Save to Steam")
    }
    private var matching: [Achievement] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.achievements.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let changes = model.achievementChanges.count
        VStack(spacing: 0) {
            SheetHeader(canClose: !model.busy, onClose: requestClose) {
                Image(systemName: "trophy").font(.title2).foregroundStyle(Palette.accent)
                    .frame(width: 44, height: 44).background(Palette.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 5) {
                    Text(game.name).font(.title2.bold()).lineLimit(2)
                    Text(model.tr("Achievements", "Achievements") + " · AppID \(game.id)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.steamRunning {
                    Button(loaded ? model.tr("Reload", "Reload") : model.tr("Load achievements", "Load achievements")) { model.readAchievements() }
                        .disabled(model.busy || changes > 0)
                }
            }.padding(20)
            Divider()
            if loaded && !model.achievements.isEmpty {
                HStack {
                    TextField(model.tr("Filter achievements by name or ID", "Filter achievements by name or ID"), text: $filter).textFieldStyle(.roundedBorder)
                    Menu(model.tr("Bulk edit", "Bulk edit")) {
                        Button(model.tr("Unlock all", "Unlock all")) { for index in model.achievements.indices { model.achievements[index].achieved = true } }
                        Button(model.tr("Lock all", "Lock all")) { for index in model.achievements.indices { model.achievements[index].achieved = false } }
                        Button(model.tr("Invert all", "Invert all")) { model.invertAchievements() }
                        Divider()
                        Button(model.tr("Discard edits", "Discard edits")) { model.achievements = model.originalAchievements }.disabled(changes == 0)
                    }.fixedSize().disabled(model.busy)
                }.padding(.horizontal, 20).padding(.vertical, 12)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if game.enabled || game.installed != nil { diagnostics }
                    if loaded {
                        let rows = matching
                        if model.achievements.isEmpty {
                            EmptyMessage(icon: "trophy", title: model.tr("No achievements", "No achievements"), detail: model.tr("Steam returned no achievements for this game.", "Steam returned no achievements for this game."))
                        } else if rows.isEmpty {
                            EmptyMessage(icon: "magnifyingglass", title: model.tr("No matching achievements", "No matching achievements"), detail: model.tr("Try another name or achievement ID.", "Try another name or achievement ID."))
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(rows) { row in
                                    achievementRow(row)
                                    if row.id != rows.last?.id { Divider() }
                                }
                            }
                        }
                    } else if model.busy {
                        ProgressView(model.progress).frame(maxWidth: .infinity).padding(.vertical, 50)
                    } else {
                        if !model.steamRunning {
                            EmptyMessage(icon: "person.crop.circle", title: model.tr("Sign in to Steam", "Sign in to Steam"), detail: model.tr("Launch native Steam and sign in with an account that owns this game, then load its achievements.", "Launch native Steam and sign in with an account that owns this game, then load its achievements."))
                            Button(model.tr("Launch Steam", "Launch Steam")) { model.launchSteam() }
                                .frame(maxWidth: .infinity).disabled(model.testing)
                        } else if !model.achievementStatus.isEmpty {
                            Label(model.achievementStatus, systemImage: "info.circle")
                                .foregroundStyle(.secondary).textSelection(.enabled)
                        } else {
                            Text(model.tr("Load this game's achievements to edit them.", "Load this game's achievements to edit them.")).foregroundStyle(.secondary)
                        }
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                if model.busy {
                    HStack {
                        if loaded { ProgressView().controlSize(.small); Text(model.progress).font(.caption) }
                        Spacer()
                        if model.canCancelOperation { Button(model.tr("Cancel operation", "Cancel operation")) { model.cancel() } }
                    }
                } else if loaded && !model.achievementStatus.isEmpty {
                    Text(model.achievementStatus).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    if loaded, let progress = model.achievementProgress[game.id] {
                        Text(model.tr("\(progress.unlocked)/\(progress.total) unlocked", "\(progress.unlocked)/\(progress.total) unlocked")).font(.caption).monospacedDigit()
                    }
                    Spacer()
                    Button(model.tr("Close", "Close"), action: requestClose).keyboardShortcut(.cancelAction).disabled(model.busy)
                    Button(changes == 0 ? saveTitle : "\(saveTitle) (\(changes))") { model.saveAchievements() }
                        .buttonStyle(.borderedProminent).disabled(!loaded || model.busy || changes == 0 || !model.steamRunning)
                }
            }.padding(16)
        }
        .frame(width: 720, height: 550)
        .onAppear { if model.steamRunning { model.readAchievements() } }
        .interactiveDismissDisabled(model.busy || changes > 0)
        .confirmationDialog(model.tr("Discard unsaved achievement changes?", "Discard unsaved achievement changes?"), isPresented: $confirmDiscard) {
            Button(model.tr("Discard and close", "Discard and close"), role: .destructive) {
                model.achievements = model.originalAchievements
                dismiss()
            }
            Button(model.tr("Keep editing", "Keep editing"), role: .cancel) {}
        }
    }

    private func requestClose() {
        if !model.achievementChanges.isEmpty { confirmDiscard = true } else { dismiss() }
    }

    private func achievementRow(_ row: Achievement) -> some View {
        HStack(alignment: .top, spacing: 12) {
            let title = row.name.isEmpty ? row.id : row.name
            Toggle(title, isOn: Binding(get: { row.achieved }, set: { unlocked in
                if let index = model.achievements.firstIndex(where: { $0.id == row.id }) {
                    model.achievements[index].achieved = unlocked
                }
            })).labelsHidden().toggleStyle(.checkbox).disabled(model.busy)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if !row.detail.isEmpty { Text(row.detail).font(.caption).foregroundStyle(.secondary) }
                if title != row.id { Text(row.id).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary) }
            }
            Spacer()
            if row.achieved, row.unlockedAt > 0 {
                Text(Date(timeIntervalSince1970: TimeInterval(row.unlockedAt)), style: .date).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 9)
    }

    private var diagnostics: some View {
        DisclosureGroup(model.tr("Compatibility and startup checks", "Compatibility and startup checks")) {
            VStack(alignment: .leading, spacing: 10) {
                if game.enabled {
                    Button(model.tr("Initialize compatible achievements", "Initialize compatible achievements")) { model.repairAchievements() }
                        .disabled(model.busy || !model.steamRunning || !model.achievementChanges.isEmpty)
                    Text(model.tr("If loading returns EResult=2, fetch the public achievement definitions. Restart Steam afterward, then reload.", "If loading returns EResult=2, fetch the public achievement definitions. Restart Steam afterward, then reload."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let installed = game.installed { GameStartupPanel(game: installed) }
            }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
