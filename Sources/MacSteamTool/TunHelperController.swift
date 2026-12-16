import Foundation
import MacSteamToolCore

@MainActor final class TunHelperController: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var ready = false
    @Published private(set) var checked = false
    @Published private(set) var message = "Checking virtual network helper…"
    @Published private(set) var detail = ""
    let helper: URL
    let plist: URL
    var run: (URL, [String]) async throws -> (Int32, String) = { executable, arguments in
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "CONNECTTOOL_TUN_HELPER_SOCKET")
        for key in Array(environment.keys) where key.hasPrefix("DYLD_") { environment.removeValue(forKey: key) }
        return try await ProcessRunner.run(executable, arguments, environment: environment)
    }

    init(resources: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Helpers/ConnectTool/Resources")) {
        helper = resources.appendingPathComponent("connecttool-tun-daemon")
        plist = resources.appendingPathComponent("com.connecttool.tunhelper.plist")
    }
    func check() async {
        guard !busy else { return }
        busy = true; defer { busy = false; checked = true }
        message = "Testing virtual network interface…"; detail = ""
        do { try await probe() }
        catch { ready = false; message = "Enable or repair the virtual network helper"; detail = error.localizedDescription }
    }
    private func probe() async throws {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw AppFailure("Bundled helper is missing") }
        let (code, text) = try await run(helper, ["--probe"])
        guard code == 0, text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("OK utun") else {
            throw AppFailure(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Interface check failed (\(code))" : text)
        }
        ready = true; message = "Virtual network ready; interface check passed"; detail = ""
    }
    func repair() async {
        guard !busy else { return }
        busy = true; ready = false; detail = ""; defer { busy = false; checked = true }
        do {
            message = "Verifying helper files…"
            let (signature, diagnostic) = try await run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--strict", helper.path])
            guard signature == 0 else { throw AppFailure("Helper signature failed: \(diagnostic)") }
            let command = try TunHelperSetup.installScript(helper: helper, plist: plist,
                helperHash: FileStore.hash(FileStore.read(helper)), plistHash: FileStore.hash(FileStore.read(plist)))
            message = "Authorize in the macOS dialog; verification follows automatically"
            let (code, output) = try await run(URL(fileURLWithPath: "/usr/bin/osascript"), ["-e", TunHelperSetup.appleScript(command)])
            guard code == 0 else {
                if output.contains("-128") { message = "Authorization cancelled; retry when ready"; return }
                throw AppFailure(output.isEmpty ? "Installation failed (\(code))" : output)
            }
            // A successful root process is not sufficient: the signed-in user
            // must be able to connect and receive a usable utun descriptor too.
            message = "Verifying virtual network access…"
            try await probe()
        } catch {
            ready = false; message = "Virtual network setup failed; repair to retry"
            detail = String(error.localizedDescription.suffix(4000))
        }
    }
}
