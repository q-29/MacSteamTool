import SwiftUI

extension RuntimePreparationController {
    func statusTitle(_ model: AppModel) -> String {
        switch state {
        case .wineNotInstalled: model.tr("Choose a game translation backend", "Choose a game translation backend")
        case .ready where model.testing && model.previewCrossOver != nil: model.tr("CrossOver app verified", "CrossOver app verified")
        case .ready where model.testing: model.tr("Wine is ready", "Wine is ready")
        case .checking: model.tr("Checking the runtime", "Checking the runtime")
        case .preparing: model.tr("Preparing setup files", "Preparing setup files")
        case .installing: model.tr("Installing the runtime", "Installing the runtime")
        case .waitingForSteam: model.tr("Waiting for Steam to quit", "Waiting for Steam to quit")
        case .needsRosetta: model.tr("Rosetta 2 needs approval", "Rosetta 2 needs approval")
        case .failed: model.tr("Runtime setup incomplete", "Runtime setup incomplete")
        case .ready: ready ? model.tr("Runtime ready", "Runtime ready") : model.tr("Checking the selected backend", "Checking the selected backend")
        }
    }
}

struct RuntimeSetupPanel: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var flow: RuntimePreparationController
    @ViewState<Bool> private var consent = false
    var body: some View {
        Panel {
            HStack(spacing: 9) {
                if flow.working || flow.state == .checking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: flow.ready ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(flow.ready ? Palette.green : Palette.amber)
                }
                Text(flow.statusTitle(model)).font(.headline)
            }
            Text(instructions).font(.callout).foregroundStyle(.secondary)
            switch flow.state {
            case .waitingForSteam:
                Button(model.tr("Quit Steam and continue", "Quit Steam and continue")) { model.quitSteamForPreparation() }
            case .needsRosetta:
                Link(model.tr("Read the Apple software license", "Read the Apple software license"), destination: URL(string: "https://www.apple.com/legal/sla/")!)
                Toggle(model.tr("I have read and accept Apple's Rosetta 2 license", "I have read and accept Apple's Rosetta 2 license"), isOn: $consent)
                Button(model.tr("Authorize and continue", "Authorize and continue")) { Task { await flow.grantRosettaConsent() } }
                    .disabled(!consent || model.busy)
            case .failed(let error):
                Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button(model.tr("Retry", "Retry")) { model.reconcileRuntimePreparation(retry: true) }
                    if model.runtime.steamInstalled && !model.testing {
                        Button(model.tr("Open Steam", "Open Steam")) { model.launchSteam() }
                    }
                }.disabled(model.busy)
            case .ready where flow.ready && !model.testing:
                Button(model.tr("Open Steam", "Open Steam")) { model.launchSteam() }.disabled(model.busy)
            default: EmptyView()
            }
            if (flow.working || flow.state == .needsRosetta) && !flow.detail.isEmpty {
                Text(flow.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .buttonStyle(.borderedProminent)
        .onChange(of: flow.state) { _, state in if state != .needsRosetta { consent = false } }
    }

    private var instructions: String {
        switch flow.state {
        case .wineNotInstalled:
            model.tr("Choose an existing backend in the setup guide or install Wine.", "Choose an existing backend in the setup guide or install Wine.")
        case .ready where model.testing && model.previewCrossOver != nil:
            model.tr("CrossOver is selected for this preview.", "CrossOver is selected for this preview.")
        case .ready where model.testing:
            model.tr("The selected Wine is ready for this isolated session.", "The selected Wine is ready for this isolated session.")
        case .installing where model.testing:
            model.tr("Keep the app open while Wine is being installed in the isolated directory.", "Keep the app open while Wine is being installed in the isolated directory.")
        case .checking, .preparing:
            model.tr("Stay connected to the internet while MacSteamTool checks your Steam installation and prepares the files it needs.", "Stay connected to the internet while MacSteamTool checks your Steam installation and prepares the files it needs.")
        case .installing:
            model.tr("Keep MacSteamTool open. When setup finishes, the bottom of the sidebar will show your multiplayer status.", "Keep MacSteamTool open. When setup finishes, the bottom of the sidebar will show your multiplayer status.")
        case .waitingForSteam:
            model.tr("Save and close your game, then use the button below to quit Steam. Setup will resume automatically.", "Save and close your game, then use the button below to quit Steam. Setup will resume automatically.")
        case .needsRosetta:
            model.tr("This Mac needs Rosetta 2 to run Intel components. Read the license, choose Authorize and continue, then follow the macOS prompts.", "This Mac needs Rosetta 2 to run Intel components. Read the license, choose Authorize and continue, then follow the macOS prompts.")
        case .failed:
            model.tr("Review the issue below, then choose Retry to continue setup.", "Review the issue below, then choose Retry to continue setup.")
        case .ready:
            flow.ready ? model.tr("Open Steam and sign in to choose a game from your library or play with friends.", "Open Steam and sign in to choose a game from your library or play with friends.") :
                model.tr("MacSteamTool is checking your backend choice. Setup progress will appear here.", "MacSteamTool is checking your backend choice. Setup progress will appear here.")
        }
    }
}
