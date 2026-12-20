import AppKit
import ApplicationServices
import SwiftUI

enum FireMode: String, CaseIterable, Identifiable {
    case hold
    case toggle

    var id: String { rawValue }
    var title: String { self == .hold ? "Hold to fire" : "Toggle to fire" }
}

struct KeyOption: Identifiable, Hashable {
    let code: CGKeyCode
    let name: String
    var id: CGKeyCode { code }

    static let common: [KeyOption] = [
        .init(code: 3, name: "F"),
        .init(code: 49, name: "Space"),
        .init(code: 14, name: "E"),
        .init(code: 15, name: "R"),
        .init(code: 12, name: "Q"),
        .init(code: 8, name: "C"),
        .init(code: 9, name: "V"),
        .init(code: 11, name: "B"),
        .init(code: 2, name: "D"),
        .init(code: 1, name: "S"),
        .init(code: 13, name: "W"),
        .init(code: 0, name: "A")
    ]

    static func name(for code: CGKeyCode) -> String {
        common.first(where: { $0.code == code })?.name ?? "Key \(code)"
    }
}

@MainActor
final class ProbeModel: ObservableObject {
    @Published var enabled = false
    @Published var mode: FireMode = .hold
    @Published var fireKey: CGKeyCode = 3
    @Published var secondaryEnabled = true
    @Published var secondaryKey: CGKeyCode = 15
    @Published var permission = false
    @Published var status = "Bridge off"
    @Published var clickCount = 0
    @Published var rightClickCount = 0
    @Published var receivedClicks = 0
    @Published var eventTapRunning = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var primaryDown = false
    private var secondaryDown = false

    init() {
        permission = AXIsProcessTrusted()
    }

    func refreshPermission() {
        permission = AXIsProcessTrusted()
        if enabled && !permission {
            setEnabled(false)
            status = "Accessibility permission was revoked"
        }
    }

    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        permission = AXIsProcessTrustedWithOptions(options)
        if !permission {
            status = "Grant Accessibility access, then return here and refresh"
        }
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    func setEnabled(_ value: Bool) {
        if value {
            guard AXIsProcessTrusted() else {
                permission = false
                enabled = false
                status = "Grant Accessibility permission before enabling the bridge"
                return
            }
            enabled = true
            startTap()
        } else {
            enabled = false
            stopTap()
            status = "Bridge off"
        }
    }

    func releaseAll() {
        if primaryDown {
            primaryDown = false
            postMouse(.leftMouseUp, .left)
        }
        if secondaryDown {
            secondaryDown = false
            postMouse(.rightMouseUp, .right)
        }
        if enabled { status = readyStatus }
    }

    private var readyStatus: String {
        let suffix = mode == .hold ? "hold" : "press"
        let secondary = secondaryEnabled ? " · \(KeyOption.name(for: secondaryKey)) = right-click" : ""
        return "Bridge on · \(suffix) \(KeyOption.name(for: fireKey)) to fire\(secondary)"
    }

    private func startTap() {
        guard tap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: ProbeModel.tapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            enabled = false
            status = "Could not create the event tap. Check Accessibility permission and restart the probe."
            return
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTapRunning = true
        status = readyStatus
    }

    private func stopTap() {
        releaseAll()
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
        eventTapRunning = false
    }

    private static let tapCallback: CGEventTapCallBack = { _, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }
        let model = Unmanaged<ProbeModel>.fromOpaque(refcon).takeUnretainedValue()
        return model.handle(type: type, event: event)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            status = "Event tap was disabled by macOS; re-enabled"
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown || type == .keyUp else {
            return Unmanaged.passUnretained(event)
        }

        let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if key == fireKey {
            if !repeated {
                if type == .keyDown {
                    switch mode {
                    case .hold:
                        startPrimary()
                    case .toggle:
                        primaryDown ? stopPrimary() : startPrimary()
                    }
                } else if mode == .hold {
                    stopPrimary()
                }
            }
            return nil
        }

        if secondaryEnabled && secondaryKey != fireKey && key == secondaryKey {
            if !repeated {
                if type == .keyDown { startSecondary() } else { stopSecondary() }
            }
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    private func startPrimary() {
        guard !primaryDown else { return }
        primaryDown = true
        postMouse(.leftMouseDown, .left)
        clickCount += 1
        status = "Firing · left mouse down"
    }

    private func stopPrimary() {
        guard primaryDown else { return }
        primaryDown = false
        postMouse(.leftMouseUp, .left)
        status = enabled ? readyStatus : "Bridge off"
    }

    private func startSecondary() {
        guard !secondaryDown else { return }
        secondaryDown = true
        postMouse(.rightMouseDown, .right)
        rightClickCount += 1
        status = "Aiming · right mouse down"
    }

    private func stopSecondary() {
        guard secondaryDown else { return }
        secondaryDown = false
        postMouse(.rightMouseUp, .right)
        status = enabled ? readyStatus : "Bridge off"
    }

    private func postMouse(_ type: CGEventType, _ button: CGMouseButton) {
        let location = CGEvent(source: nil)?.location ?? .zero
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                  mouseCursorPosition: location, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
    }

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct TrackpadFireProbeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = ProbeModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
        .windowResizability(.contentSize)
    }
}

struct ContentView: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            permissionCard
            settingsCard
            testCard
            Spacer(minLength: 0)
            Text("Standalone probe · no game or MacSteamTool files are modified. Rebuilding the app can require granting Accessibility again.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 640, height: 720)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Trackpad Fire Probe").font(.largeTitle.bold())
                Text("Aim with the trackpad. Press a key to click the left mouse button.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(model.enabled ? "ACTIVE" : "OFF")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background((model.enabled ? Color.green : Color.secondary).opacity(0.15), in: Capsule())
                .foregroundStyle(model.enabled ? .green : .secondary)
        }
    }

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(model.permission ? "Accessibility granted" : "Accessibility permission required",
                      systemImage: model.permission ? "checkmark.seal.fill" : "lock.fill")
                    .foregroundStyle(model.permission ? .green : .orange)
                Spacer()
                Button("Refresh") { model.refreshPermission() }
            }
            if !model.permission {
                Text("This probe needs Accessibility access to intercept the fire key and send mouse clicks.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Request Access") { model.requestPermission() }.buttonStyle(.borderedProminent)
                    Button("Open Accessibility Settings") { model.openAccessibilitySettings() }
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Enable bridge", isOn: Binding(get: { model.enabled }, set: { model.setEnabled($0) }))
                .font(.headline)
            HStack(spacing: 20) {
                Picker("Mode", selection: $model.mode) {
                    ForEach(FireMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }.pickerStyle(.segmented).frame(width: 260)
                Picker("Fire key", selection: $model.fireKey) {
                    ForEach(KeyOption.common) { key in
                        Text(key.name).tag(key.code)
                    }
                }.frame(width: 180)
            }
            HStack(spacing: 12) {
                Toggle("Secondary right-click key", isOn: $model.secondaryEnabled)
                Picker("Aim key", selection: $model.secondaryKey) {
                    ForEach(KeyOption.common) { key in
                        Text(key.name).tag(key.code)
                    }
                }.frame(width: 180).disabled(!model.secondaryEnabled)
            }
            Text("Hold mode fires while the key is held. Toggle mode starts firing on one press and stops on the next.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .onChange(of: model.mode) { _, _ in model.releaseAll() }
        .onChange(of: model.fireKey) { _, _ in model.releaseAll() }
        .onChange(of: model.secondaryKey) { _, _ in model.releaseAll() }
    }

    private var testCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Click test").font(.headline)
                Spacer()
                Button("Release mouse buttons") { model.releaseAll() }
            }
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.accentColor.opacity(0.08))
                VStack(spacing: 4) {
                    Text("\(model.receivedClicks)").font(.system(size: 42, weight: .bold, design: .rounded))
                    Text("clicks received here").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(height: 110)
            .contentShape(Rectangle())
            .onTapGesture { model.receivedClicks += 1 }

            HStack(spacing: 18) {
                Label("Synthetic left clicks: \(model.clickCount)", systemImage: "cursorarrow.click")
                Label("Right clicks: \(model.rightClickCount)", systemImage: "cursorarrow.click.2")
            }
            .font(.caption).foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Circle().fill(model.eventTapRunning ? Color.green : Color.secondary).frame(width: 8, height: 8)
                Text(model.status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }
}
