import Foundation
import AppKit

/// Launches the downloaded Steam client directly instead of going through the
/// `/Applications/Steam.app` bootstrapper. Launch Services injects the bundle's
/// LSEnvironment into the bootstrapper, which can make it exit during handoff
/// before sign-in finishes. Spawning the AppBundle executable with the same
/// environment keeps the injected client alive.
public enum SteamClientLauncher {
    public static let clientRelativePath = "Steam.AppBundle/Steam/Contents/MacOS/steam_osx"

    public struct Configuration: Sendable, Equatable {
        public var executable: URL
        public var environment: [String: String]
        public init(executable: URL, environment: [String: String]) {
            self.executable = executable
            self.environment = environment
        }
    }

    public static func isClientExecutable(_ path: String) -> Bool {
        path.hasSuffix("/" + clientRelativePath)
    }

    public static func configuration(application: URL, paths: AppPaths,
                                     baseEnvironment: [String: String] = ProcessInfo.processInfo.environment) -> Configuration? {
        let executable = paths.steam.appendingPathComponent(clientRelativePath)
        guard FileStore.fm.isExecutableFile(atPath: executable.path) else { return nil }
        let plist = try? FileStore.read(application.appendingPathComponent("Contents/Info.plist"))
        let info = plist.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let bundleEnvironment = info?["LSEnvironment"] as? [String: String] ?? [:]
        var environment = baseEnvironment
        for (key, value) in bundleEnvironment { environment[key] = value }
        return Configuration(executable: executable, environment: environment)
    }

    public static func run(_ configuration: Configuration) throws {
        guard !SteamProcesses.isRunning else { return }
        let process = Process()
        process.executableURL = configuration.executable
        process.environment = configuration.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let pid = process.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
        }
    }
}
