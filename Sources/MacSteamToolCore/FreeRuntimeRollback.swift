import Foundation
import Darwin

/// A previously installed MacSteamTool Wine runtime and its saved Steam tool
/// registration. The current registration is kept as a new backup when switching.
public struct WineRuntimeRollback: Identifiable, Sendable, Equatable {
    public let id: String
    public let backup: URL
    public let runtime: URL
    public let release: String
    public let versionName: String
    public let date: Date?
    public let ready: Bool
    public let issues: [String]
}

extension FreeRuntime {
    private static let managedOwner = "fluent-free-v1"

    /// Lists saved Wine tool registrations that point to an existing runtime
    /// version. Entries are verified against the runtime files and registration
    /// checks, and duplicates for the same version collapse to the newest usable one.
    public static func rollbackCandidates(paths: AppPaths) -> [WineRuntimeRollback] {
        let support = root(paths)
        let versions = support.appendingPathComponent("versions")
        let backups = support.appendingPathComponent("backups")
        guard FreeRuntime.isRealDirectory(versions),
              FreeRuntime.isRealDirectory(backups) else { return [] }
        let active = rawLinkedVersion(tool: tool(paths), versions: versions)
        var candidates: [WineRuntimeRollback] = []
        for folder in realChildDirectories(backups) {
            guard FreeRuntime.nonEmptyRegularFile(folder.appendingPathComponent("fluent-owner")),
                  (try? FileStore.text(folder.appendingPathComponent("fluent-owner"))) == managedOwner,
                  let runtime = rawLinkedVersion(tool: folder, versions: versions) else { continue }
            if let active, samePath(active, runtime) { continue }
            let exists = FreeRuntime.isRealDirectory(runtime)
            var issues: [String] = []
            if !exists {
                issues.append("Runtime version folder is missing or invalid")
            } else {
                issues = FreeRuntime.runtimeItems(tool: folder, runtimeRoot: runtime, paths: paths,
                                                        checkDefaultsValue: false)
                    .filter { $0.status != .ok }
                    .map { "\($0.title): \($0.detail)" }
            }
            let versionName = runtime.lastPathComponent
            candidates.append(WineRuntimeRollback(
                id: folder.lastPathComponent, backup: folder, runtime: runtime,
                release: receiptRelease(runtime.appendingPathComponent("receipt.json")) ?? versionName,
                versionName: versionName, date: creationDate(folder) ?? creationDate(runtime),
                ready: issues.isEmpty, issues: issues))
        }
        candidates.sort { lhs, rhs in
            if lhs.ready != rhs.ready { return lhs.ready }
            let lhsDate = lhs.date ?? .distantPast, rhsDate = rhs.date ?? .distantPast
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return lhs.id > rhs.id
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert(samePathKey($0.runtime)).inserted }
    }

    /// Switches the active Steam compatibility tool to a saved healthy runtime.
    /// The saved files are staged and verified before the live registration moves.
    /// The replaced registration is retained in `FreeRuntime/backups` so it remains
    /// available for a later switch. No live file changes happen when verification fails.
    @discardableResult
    public static func rollback(
        paths: AppPaths,
        to candidate: WineRuntimeRollback,
        steamRunning: @escaping @Sendable () -> Bool = { SteamProcesses.isRunning }
    ) throws -> URL {
        guard !candidate.id.isEmpty, candidate.id != ".", candidate.id != "..",
              !candidate.id.hasPrefix("."), !candidate.id.contains("/") else {
            throw AppFailure("Invalid previous Wine runtime backup")
        }
        let fm = FileStore.fm, support = root(paths)
        try FileStore.mkdir(support)
        let fd = try acquireInstallationLock(support)
        defer { flock(fd, LOCK_UN); close(fd) }
        guard !steamRunning() else { throw AppFailure("Quit Steam before switching Wine runtimes") }

        let versions = support.appendingPathComponent("versions")
        let backups = support.appendingPathComponent("backups")
        guard FreeRuntime.isRealDirectory(versions),
              FreeRuntime.isRealDirectory(backups) else {
            throw AppFailure("Previous Wine runtime is unavailable")
        }
        let backup = backups.appendingPathComponent(candidate.id)
        guard FreeRuntime.isRealDirectory(backup),
              FreeRuntime.nonEmptyRegularFile(backup.appendingPathComponent("fluent-owner")),
              (try? FileStore.text(backup.appendingPathComponent("fluent-owner"))) == managedOwner else {
            throw AppFailure("Previous Wine tool backup is not managed by MacSteamTool")
        }
        guard let runtime = rawLinkedVersion(tool: backup, versions: versions),
              FreeRuntime.isRealDirectory(runtime) else {
            throw AppFailure("Previous Wine runtime version is missing or invalid")
        }
        guard samePath(runtime, candidate.runtime) else {
            throw AppFailure("Previous Wine runtime changed; refresh and retry")
        }
        if let active = rawLinkedVersion(tool: tool(paths), versions: versions), samePath(active, runtime) {
            throw AppFailure("That Wine runtime is already active")
        }

        let target = tool(paths)
        var targetExists = false
        if let attrs = try? fm.attributesOfItem(atPath: target.path) {
            guard (attrs[.type] as? FileAttributeType) == .typeDirectory,
                  FreeRuntime.isRealDirectory(target) else {
                throw AppFailure("The active Steam compatibility tool is not a managed folder")
            }
            guard (try? FileStore.text(target.appendingPathComponent("fluent-owner"))) == managedOwner else {
                throw AppFailure("The active Steam compatibility tool is not managed by MacSteamTool")
            }
            targetExists = true
        }

        let stage = support.appendingPathComponent(".rollback-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stage) }
        try FileStore.mkdir(stage)
        for name in ["prefix-support-ready", "compatibilitytool.vdf", "toolmanifest.vdf", "defaults-root"] {
            let data = try regularData(backup.appendingPathComponent(name), nonEmpty: name != "prefix-support-ready")
            if name != "defaults-root" { try FileStore.write(data, to: stage.appendingPathComponent(name)) }
        }
        try FileStore.write(try regularData(backup.appendingPathComponent("run"), executable: true),
                            to: stage.appendingPathComponent("run"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stage.appendingPathComponent("run").path)
        try FileStore.write(Data(managedOwner.utf8), to: stage.appendingPathComponent("fluent-owner"))
        try FileStore.write(Data(paths.notProton.path.utf8), to: stage.appendingPathComponent("defaults-root"))
        try FileStore.write(Data(runtime.path.utf8), to: stage.appendingPathComponent("runtime-root"))

        let problems = FreeRuntime.runtimeItems(tool: stage, runtimeRoot: runtime, paths: paths)
            .filter { $0.status != .ok }
        guard problems.isEmpty else {
            let detail = problems.map { "\($0.title): \($0.detail)" }.joined(separator: "; ")
            throw AppFailure("Previous Wine runtime failed health verification: \(detail)")
        }
        guard !steamRunning() else { throw AppFailure("Quit Steam before switching Wine runtimes") }

        var replaced: URL?
        if targetExists {
            let saved = backups.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: target, to: saved)
            replaced = saved
        }
        do {
            try FileStore.mkdir(target.deletingLastPathComponent())
            try fm.moveItem(at: stage, to: target)
        } catch {
            if let replaced { try? fm.moveItem(at: replaced, to: target) }
            throw error
        }
        guard let active = installedRoot(paths), samePath(active, runtime) else {
            let failed = support.appendingPathComponent(".rollback-failed-\(UUID().uuidString)")
            if (try? fm.moveItem(at: target, to: failed)) != nil {
                if let replaced { try? fm.moveItem(at: replaced, to: target) }
                try? fm.removeItem(at: failed)
            }
            throw AppFailure("Switching the Wine runtime failed verification; the previous tool was kept")
        }
        return runtime
    }

    private static func rawLinkedVersion(tool: URL, versions: URL) -> URL? {
        let file = tool.appendingPathComponent("runtime-root")
        guard FreeRuntime.nonEmptyRegularFile(file),
              let raw = try? FileStore.text(file) else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = versions.standardizedFileURL.path
        guard !text.contains("\n"), !text.contains("\r"), text.hasPrefix(base + "/") else { return nil }
        let name = String(text.dropFirst(base.count + 1))
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return nil }
        return versions.appendingPathComponent(name)
    }

    private static func realChildDirectories(_ folder: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let children = (try? FileStore.fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                              options: [.skipsHiddenFiles])) ?? []
        return children.filter { child in
            guard !child.lastPathComponent.hasPrefix("."),
                  let values = try? child.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink != true else { return false }
            return child.resolvingSymlinksInPath().standardizedFileURL == child.standardizedFileURL
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func regularData(_ url: URL, executable: Bool = false, nonEmpty: Bool = true) throws -> Data {
        guard let attrs = try? FileStore.fm.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? NSNumber, !nonEmpty || size.int64Value > 0 else {
            throw AppFailure("Previous Wine tool backup is missing or has an invalid \(url.lastPathComponent)")
        }
        if executable, !FileStore.fm.isExecutableFile(atPath: url.path) {
            throw AppFailure("Previous Wine tool backup run script is not executable")
        }
        return try FileStore.read(url)
    }

    private static func receiptRelease(_ url: URL) -> String? {
        guard let attrs = try? FileStore.fm.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? NSNumber, size.int64Value > 0, size.int64Value <= 1_048_576,
              let data = try? FileStore.read(url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let release = object["release"] as? String else { return nil }
        let value = release.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func creationDate(_ url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate
    }

    private static func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.path == rhs.standardizedFileURL.path
    }

    private static func samePathKey(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
