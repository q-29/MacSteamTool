import SwiftUI
import MacSteamToolCore

struct GameStartupPanel: View {
    @EnvironmentObject var model: AppModel
    let game: InstalledGame
    @ViewState<GameStartupDiagnostics.Report?> private var report: GameStartupDiagnostics.Report?
    var body: some View {
        Panel {
            HStack {
                Text(model.tr("Game startup check", "Game startup check")).font(.headline)
                Spacer()
                Button(model.tr("Check latest startup", "Check latest startup")) { report = GameStartupDiagnostics.inspect(game) }
            }
            if let report {
                Text(summary(report.status)).font(.caption).foregroundStyle(report.status == .failed ? Palette.amber : .secondary)
                if let date = report.modifiedAt { Text(model.tr("Log last modified: ", "Log last modified: ") + date.formatted()).font(.caption).foregroundStyle(.secondary) }
                Text(model.tr("This describes the game's latest log, not a current running session. Successful initialization alone does not verify achievements or notifications.", "This describes the game's latest log, not a current running session. Successful initialization alone does not verify achievements or notifications.")).font(.caption).foregroundStyle(.secondary)
                if !report.observations.isEmpty { Text(report.observations.joined(separator: "\n")).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                if let log = report.log { Button(model.tr("Reveal log in Finder", "Reveal log in Finder")) { model.reveal(log) } }
            } else {
                Text(model.tr("Read this game's startup log to distinguish Steam initialization failures from achievement issues. No game, achievement or save changes.", "Read this game's startup log to distinguish Steam initialization failures from achievement issues. No game, achievement or save changes.")).font(.caption).foregroundStyle(.secondary)
            }
        }.onChange(of: game.id) { _, _ in report = nil }
    }
    private func summary(_ status: GameStartupDiagnostics.Status) -> String {
        switch status {
        case .failed: return model.tr("Steam API initialization failed in this launch, potentially affecting achievements and Workshop. Save, exit normally and reopen from Steam. Keep the log if this recurs.", "Steam API initialization failed in this launch, potentially affecting achievements and Workshop. Save, exit normally and reopen from Steam. Keep the log if this recurs.")
        case .initialized: return model.tr("The log confirms the game's Steam API initialized.", "The log confirms the game's Steam API initialized.")
        case .unknown: return model.tr("A log was found, but it contains no recognized Steam initialization result.", "A log was found, but it contains no recognized Steam initialization result.")
        case .unavailable: return model.tr("No recognized Unity startup log found for this game; this does not indicate a launch failure.", "No recognized Unity startup log found for this game; this does not indicate a launch failure.")
        }
    }
}
