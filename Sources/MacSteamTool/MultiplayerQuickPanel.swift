import SwiftUI
import MacSteamToolCore

extension MultiplayerController {
    func statusText(_ model: AppModel) -> String {
        if starting { return model.tr("Opening room…", "Opening room…") }
        guard running else { return model.tr("Off", "Off") }
        guard state.steamReady == true else { return model.tr("Waiting for Steam sign-in…", "Waiting for Steam sign-in…") }
        guard state.active else { return model.tr("Steam connected · No room joined", "Steam connected · No room joined") }
        return state.isHost == true ? model.tr("Hosting", "Hosting") : model.tr("Room joined", "Room joined")
    }
}

struct MultiplayerServiceToggle: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController

    var body: some View {
        Toggle(model.tr("Multiplayer service", "Multiplayer service"), isOn: Binding(
            get: { client.starting || client.running },
            set: { enabled in
                if enabled { client.start(steamRunning: model.steamRunning) } else { client.stop() }
            }
        ))
        .labelsHidden()
        .toggleStyle(.switch)
        .accessibilityIdentifier("multiplayer-service-toggle")
    }
}

struct MultiplayerSteamPrompt: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController

    var body: some View {
        if !client.running {
            Text(model.tr("Turning on multiplayer opens Steam. Sign in to your Steam account to connect.", "Turning on multiplayer opens Steam. Sign in to your Steam account to connect."))
                .font(.caption).foregroundStyle(.secondary)
        } else if client.state.steamReady != true {
            HStack {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.tr("Sign in to Steam. The app checks the connection every 3 seconds.", "Sign in to Steam. The app checks the connection every 3 seconds."))
                        .help(client.state.status ?? "")
                    if let error = client.steamLaunchError {
                        Text(error).foregroundStyle(.red).textSelection(.enabled)
                    }
                }
                Spacer()
                Button(model.tr("Open Steam", "Open Steam")) { client.requestSteamLaunch() }
            }.font(.callout)
        }
    }
}

struct MultiplayerFailureNotice: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController

    var body: some View {
        if let failure = client.failure {
            HStack {
                Text(failure).foregroundStyle(.red).textSelection(.enabled)
                Spacer()
                Button(model.tr("Dismiss", "Dismiss")) { client.failure = nil }
            }.font(.caption)
        }
    }
}

struct MultiplayerQuickPanel: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController

    var body: some View {
        Panel(padding: 14) {
            HStack(spacing: 12) {
                Label(model.tr("Multiplayer", "Multiplayer"), systemImage: "network").font(.headline)
                Text(client.statusText(model)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if client.running {
                    Button(model.tr("Manage rooms", "Manage rooms")) { model.page = .multiplayer }
                }
                MultiplayerServiceToggle(client: client)
            }
            MultiplayerSteamPrompt(client: client)
            if client.running && client.state.active {
                Divider()
                roomInfo(client.state)
            }
            MultiplayerFailureNotice(client: client)
        }
    }

    private func roomInfo(_ state: ConnectState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if let name = state.lobbyName, !name.isEmpty {
                    Text(name).font(.headline).lineLimit(1).textSelection(.enabled)
                }
                if let mode = state.connectionMode { Text(mode == 1 ? "TUN" : "TCP") }
                Spacer()
                if let members = state.members {
                    Label(model.tr("Members: \(members.count)", "Members: \(members.count)"), systemImage: "person.2")
                        .font(.callout.weight(.medium)).monospacedDigit()
                }
            }.font(.caption)
            if let id = state.lobbyId, !id.isEmpty {
                CopyValue(title: model.tr("Room ID", "Room ID"), value: id,
                          buttonTitle: model.tr("Copy room ID", "Copy room ID"))
            } else if let host = state.hostSteamId, !host.isEmpty {
                CopyValue(title: model.tr("Direct host Steam ID", "Direct host Steam ID"), value: host,
                          buttonTitle: model.tr("Copy Steam ID", "Copy Steam ID"))
            }
            if let address = state.gameAddress {
                let title = state.connectionMode == 1 ? model.tr("Host virtual IP", "Host virtual IP") : model.tr("Local game address", "Local game address")
                CopyValue(title: title, value: address)
            }
        }
    }
}
