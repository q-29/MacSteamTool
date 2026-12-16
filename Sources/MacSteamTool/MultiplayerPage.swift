import SwiftUI
import AppKit
import MacSteamToolCore

struct MultiplayerPage: View {
    @EnvironmentObject var model: AppModel
    var body: some View { ConnectToolPage(client: model.multiplayer) }
}
private struct ConnectToolPage: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController
    @ViewState<String> private var section = "room"
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: model.tr("Multiplayer", "Multiplayer"), subtitle: model.tr("通过 Steam 网络与 Windows connecttool-qt 玩家连接。", "Connect with Windows connecttool-qt players through Steam networking.")) {
                MultiplayerServiceToggle(client: client)
            }
            HStack {
                Circle().fill(client.state.steamReady == true ? Palette.green : Palette.amber).frame(width: 8, height: 8)
                Text(client.statusText(model))
                Spacer()
                if let id = client.state.selfSteamId, !id.isEmpty { Text("SteamID \(id)").font(.caption.monospaced()).textSelection(.enabled) }
            }.font(.callout)
            MultiplayerSteamPrompt(client: client)
            MultiplayerFailureNotice(client: client)
            Picker("", selection: $section) {
                Text(model.tr("Room", "Room")).tag("room")
                Text(model.tr("Lobbies", "Lobbies")).tag("lobbies")
                Text(model.tr("Network", "Network")).tag("network")
                Text(model.tr("About", "About")).tag("about")
            }.pickerStyle(.segmented).labelsHidden()
            switch section {
            case "lobbies": ConnectLobbies(client: client)
            case "network": ConnectNetwork(client: client)
            case "about": ConnectAbout(client: client)
            default:
                ConnectSession(client: client)
                HStack(alignment: .top, spacing: 18) {
                    ConnectChatPanel(client: client).frame(maxWidth: .infinity)
                    ConnectPeople(client: client).frame(width: 320)
                }
            }
        }
    }
}
private struct ConnectSession: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController
    var body: some View {
        Panel {
            HStack {
                Picker(model.tr("Mode", "Mode"), selection: $client.mode) {
                    Text(model.tr("TCP forwarding", "TCP forwarding")).tag(0)
                    Text(model.tr("TUN virtual LAN", "TUN virtual LAN")).tag(1)
                }.frame(width: 260).disabled(client.state.active || client.starting)
                Spacer()
                if client.state.active || client.starting {
                    Button(model.tr("Disconnect", "Disconnect")) { client.disconnect() }.buttonStyle(.borderedProminent)
                } else {
                    Button(model.tr("Create room", "Create room")) { client.connect(host: true) }.disabled(client.state.steamReady != true)
                    Button(model.tr("Join room", "Join room")) { client.connect(host: false) }.buttonStyle(.borderedProminent).disabled(client.state.steamReady != true || client.target.isEmpty)
                }
            }
            HStack {
                TextField(model.tr("房间 ID 或房主 SteamID64", "Room ID or host SteamID64"), text: $client.target).textFieldStyle(.roundedBorder)
                TextField(model.tr("创建房间的名称", "Name for your room"), text: $client.roomName).textFieldStyle(.roundedBorder)
                Toggle(model.tr("Public room", "Public room"), isOn: $client.published)
            }.disabled(client.state.active || client.starting)
            if client.mode == 0 {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.tr("Host game port", "Host game port")).font(.caption).foregroundStyle(.secondary)
                        TextField("25565", text: $client.port).textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.tr("Local listening port", "Local listening port")).font(.caption).foregroundStyle(.secondary)
                        TextField("8888", text: $client.bindPort).textFieldStyle(.roundedBorder)
                    }
                    Text(model.tr("加入后连接 localhost:", "After joining, connect to localhost:") + (client.state.active ? String(client.state.localBindPort ?? 8888) : client.bindPort)).font(.caption).textSelection(.enabled)
                }.disabled(client.state.active || client.starting)
            } else if client.running {
                ConnectTunSetup(setup: client.tun, active: client.state.active)
                if let ip = client.state.tunLocalIp, !ip.isEmpty { CopyValue(title: model.tr("Local IP", "Local IP"), value: ip) }
            }
            if client.state.active {
                Divider()
                HStack {
                    VStack(alignment: .leading) { Text(client.state.lobbyName ?? "").font(.headline); Text(client.state.isHost == true ? model.tr("你是房主", "You are hosting") : model.tr("已加入房间", "Joined room")).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    CopyValue(title: model.tr("Room ID", "Room ID"), value: client.state.lobbyId ?? "")
                    CopyValue(title: model.tr("Host", "Host"), value: client.state.hostSteamId ?? "")
                }
            }
        }
    }
}
private struct ConnectTunSetup: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var setup: TunHelperController
    let active: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.tr("macOS 自带虚拟网卡，无需下载驱动。首次启用需要授权安装网络助手。", "macOS includes the virtual network interface. Authorize the helper once; no driver download is needed.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                if setup.busy { ProgressView().controlSize(.small) }
                Image(systemName: setup.ready ? "checkmark.circle.fill" : "network").foregroundStyle(setup.ready ? Palette.green : Palette.amber)
                Text(setup.message).font(.caption).textSelection(.enabled)
                Spacer()
                Button(model.tr("Check again", "Check again")) { Task { await setup.check() } }.disabled(setup.busy || active)
                Button(model.tr(setup.ready ? "Repair helper…" : "Enable / repair virtual network…", setup.ready ? "Repair helper…" : "Enable / repair virtual network…")) { Task { await setup.repair() } }.disabled(setup.busy || active)
            }
            if !setup.detail.isEmpty { Text(setup.detail).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled) }
        }.task { if !model.testing && !setup.checked { await setup.check() } }
    }
}
struct CopyValue: View {
    @EnvironmentObject var model: AppModel
    let title: String
    let value: String
    var buttonTitle: String? = nil
    @ViewState private var copied = false

    func copy(to pasteboard: NSPasteboard) -> Bool {
        guard !value.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(value, forType: .string)
    }

    var body: some View {
        HStack(spacing: buttonTitle == nil ? 6 : 14) {
            VStack(alignment: .leading) { Text(title).font(.caption).foregroundStyle(.secondary); Text(value.isEmpty ? "—" : value).font(.caption.monospaced()).textSelection(.enabled) }
            let label = copied ? model.tr("Copied", "Copied") : (buttonTitle ?? model.tr("Copy", "Copy"))
            let button = Button {
                copied = copy(to: .general)
            } label: {
                Label(label, systemImage: copied ? "checkmark" : "doc.on.doc")
            }.disabled(value.isEmpty).help(label)
                .accessibilityLabel(copied ? label : model.tr("Copy \(title)", "Copy \(title)"))
            if buttonTitle != nil {
                button.buttonStyle(.bordered).controlSize(.small)
            } else {
                button.labelStyle(.iconOnly).buttonStyle(.plain)
            }
        }
        .onChange(of: value) { _, _ in copied = false }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }
}
private struct ConnectChatPanel: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController
    var body: some View {
        Panel {
            HStack { Text(model.tr("Room chat", "Room chat")).font(.headline); Spacer(); Toggle(model.tr("Reminders", "Reminders"), isOn: $client.reminders).font(.caption) }
            if let pin = client.state.pinned, let text = pin.message, !text.isEmpty {
                HStack(alignment: .top) {
                    Image(systemName: "pin.fill").foregroundStyle(Palette.accent)
                    VStack(alignment: .leading) { Text(pin.displayName ?? "").font(.caption.bold()); Text(text).font(.callout).textSelection(.enabled) }
                    Spacer()
                    if client.state.isHost == true { Button(model.tr("Unpin", "Unpin")) { client.clearPin() }.font(.caption) }
                }.padding(10).background(Palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if (client.state.messages ?? []).isEmpty { Text(model.tr("Join a room to chat with its members.", "Join a room to chat with its members.")).foregroundStyle(.secondary).padding(.vertical, 20) }
                        ForEach(client.state.messages ?? []) { message in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack { Text(message.displayName ?? "").font(.caption.bold()); if message.isSelf == true { Text(model.tr("You", "You")).font(.caption).foregroundStyle(.secondary) }; Spacer(); Text(message.timestamp.map { String($0.prefix(19).suffix(8)) } ?? "").font(.caption2).foregroundStyle(.secondary) }
                                Text(message.message ?? "").textSelection(.enabled).font(.callout)
                            }.id(message.id).contextMenu {
                                Button(model.tr("Copy message", "Copy message")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(message.message ?? "", forType: .string) }
                                if client.state.isHost == true { Button(model.tr("Pin message", "Pin message")) { client.pin(message) } }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 300)
                .onChange(of: client.state.messages?.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
            }
            HStack {
                TextField(model.tr("输入消息…", "Message…"), text: $client.draft).textFieldStyle(.roundedBorder).onSubmit { client.sendChat() }
                Button(model.tr("Send", "Send")) { client.sendChat() }.disabled(client.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.disabled((client.state.lobbyId ?? "").isEmpty)
        }
    }
}
private struct ConnectPeople: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController
    @ViewState<Bool> private var friends = false
    var body: some View {
        Panel {
            Picker("", selection: $friends) {
                Text(model.tr("Members", "Members")).tag(false)
                Text(model.tr("Friends", "Friends")).tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                if friends { TextField(model.tr("搜索好友", "Find friends"), text: $client.friendFilter).textFieldStyle(.roundedBorder).onChange(of: client.friendFilter) { _, _ in client.refreshFriends() } }
                Spacer(); Button { if friends { client.refreshFriends() } else { client.refreshMembers() } } label: { Image(systemName: "arrow.clockwise") }.disabled(!client.running)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    let people = friends ? client.state.friends ?? [] : client.state.members ?? []
                    if people.isEmpty { Text(model.tr("No members", "No members")).foregroundStyle(.secondary) }
                    ForEach(people) { person in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                ConnectAvatar(value: person.avatar)
                                VStack(alignment: .leading) {
                                    Text(person.displayName).font(.callout.bold()).lineLimit(1)
                                    Text(person.status ?? (person.isSelf == true ? model.tr("You", "You") : person.steamId == client.state.hostSteamId ? model.tr("Host", "Host") : model.tr("Member", "Member"))).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if friends {
                                    Button((person.inviteCooldown ?? 0) > 0 ? "\(person.inviteCooldown!)s" : model.tr("Invite", "Invite")) { client.invite(person.steamId) }.disabled((client.state.lobbyId ?? "").isEmpty || (person.inviteCooldown ?? 0) > 0)
                                } else if person.isFriend != true && person.isSelf != true,
                                          let steamID = UInt64(person.steamId),
                                          let url = URL(string: "https://steamcommunity.com/profiles/\(steamID)/") {
                                    Link(destination: url) {
                                        Label(model.tr("Add friend", "Add friend"), systemImage: "person.badge.plus").labelStyle(.iconOnly)
                                    }.help(model.tr("Add friend", "Add friend"))
                                }
                            }
                            Text(person.steamId).font(.caption2.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                            if let ip = person.ip, !ip.isEmpty { CopyValue(title: "IP", value: ip) }
                            if let ping = person.ping { Text((ping >= 0 ? "\(ping) ms" : "—") + "  " + (person.relay ?? "")).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 330)
        }
    }
}
private struct ConnectAvatar: View {
    let value: String?
    var body: some View {
        Group {
            if let value, let comma = value.firstIndex(of: ","), value.hasPrefix("data:image/"), let bytes = Data(base64Encoded: String(value[value.index(after: comma)...])), let image = NSImage(data: bytes) {
                Image(nsImage: image).resizable()
            } else { Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary) }
        }.frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
private struct ConnectLobbies: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController
    private func filter() { client.filterLobbies() }
    var body: some View {
        Panel {
            HStack {
                TextField(model.tr("搜索房间或房主", "Find room or host"), text: $client.lobbyFilter).textFieldStyle(.roundedBorder).onChange(of: client.lobbyFilter) { _, _ in filter() }
                Picker(model.tr("Sort", "Sort"), selection: $client.lobbySort) {
                    Text(model.tr("Members", "Members")).tag(0); Text(model.tr("Name", "Name")).tag(1); Text(model.tr("Latency", "Latency")).tag(2)
                }.frame(width: 180).onChange(of: client.lobbySort) { _, _ in filter() }
                Button(client.state.lobbyRefreshing == true ? model.tr("Refreshing…", "Refreshing…") : model.tr("Refresh lobbies", "Refresh lobbies")) { client.refreshLobbies() }.disabled(client.state.steamReady != true || client.state.lobbyRefreshing == true)
            }
            if (client.state.lobbies ?? []).isEmpty { Text(model.tr("No public rooms found. Join private rooms by ID or invitation.", "No public rooms found. Join private rooms by ID or invitation.")).foregroundStyle(.secondary).padding(.vertical, 24) }
            ForEach(client.state.lobbies ?? []) { room in
                HStack {
                    VStack(alignment: .leading, spacing: 4) { Text(room.name).font(.headline); Text(room.hostName + " · " + room.lobbyId).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    Spacer(); Text("\(room.members) " + model.tr("members", "members")).font(.caption)
                    Text(room.ping >= 0 ? "\(room.ping) ms" : "—").font(.caption).frame(width: 75)
                    Button(model.tr("Join", "Join")) { client.target = room.lobbyId; client.connect(host: false) }.disabled(client.state.active || client.starting)
                }.padding(.vertical, 8)
            }
        }.onAppear { if client.state.steamReady == true { client.refreshLobbies() } }
    }
}
private struct ConnectNetwork: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController
    var body: some View {
        Panel {
            Text(model.tr("Connection status", "Connection status")).font(.headline)
            LabeledContent("Steam", value: client.state.steamReady == true ? model.tr("已连接", "Connected") : model.tr("未连接", "Disconnected"))
            LabeledContent(model.tr("Current mode", "Current mode"), value: client.state.connectionMode == 1 ? "TUN" : "TCP")
            LabeledContent(model.tr("Best relay latency", "Best relay latency"), value: (client.state.relayPing ?? -1) >= 0 ? "\(client.state.relayPing!) ms" : "—")
            LabeledContent(model.tr("TCP clients", "TCP clients"), value: String(client.state.tcpClients ?? 0))
            LabeledContent(model.tr("TUN interface", "TUN interface"), value: client.state.tunDeviceName ?? "—")
            CopyValue(title: model.tr("Virtual IP", "Virtual IP"), value: client.state.tunLocalIp ?? "")
            Divider(); Text(model.tr("Steam relay locations", "Steam relay locations")).font(.headline)
            if (client.state.relayPops ?? []).isEmpty { Text(model.tr("等待 Steam 网络测量…", "Waiting for Steam network measurements…")).foregroundStyle(.secondary) }
            ForEach(client.state.relayPops ?? []) { pop in
                HStack { Text(pop.name).font(.system(.body, design: .monospaced)); Spacer(); if let via = pop.via { Text("via " + via).foregroundStyle(.secondary) }; Text(pop.ping >= 0 ? "\(pop.ping) ms" : "—").frame(width: 85, alignment: .trailing) }
            }
        }
    }
}
private struct ConnectAbout: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: MultiplayerController
    var body: some View {
        Panel {
            Text("ConnectTool 1.6.0 · Steamworks").font(.headline)
            Text(model.tr("房间、聊天与网络服务直接集成在本页。Windows 玩家使用 connecttool-qt，双方登录 Steam 后使用同一种模式加入房间。", "Rooms, chat and networking are integrated into this page. Windows players use connecttool-qt. Sign into Steam and join a room using the same mode."))
            Text(model.tr("TCP：房主填写游戏监听端口，加入方连接本地映射端口。TUN：在游戏中连接房主的虚拟 IP。游戏版本及跨平台局域网/直连支持须相互兼容。", "TCP: the host enters the game port, and guests connect to the local forwarded port. TUN: connect to the host's virtual IP in the game. Game versions and cross-platform LAN/direct connection support must be compatible."))
            Text(model.tr("切换页面或关闭主窗口后仍会保持连接，退出本程序后断开。首次配置 TUN 需要管理员授权。", "Connections stay active across page changes and when the window closes. Quitting disconnects. Initial TUN setup requires administrator authorization.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Link(model.tr("Windows download / project", "Windows download / project"), destination: URL(string: "https://github.com/moeleak/connecttool-qt/releases/tag/v1.6.0")!)
            }
        }
    }
}
