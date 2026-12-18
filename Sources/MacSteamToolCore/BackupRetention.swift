import Foundation
import CryptoKit

public struct BackupRetentionPolicy: Sendable, Equatable {
    /// Always at least one; the newest recovery point per group is never removed.
    public var keepNewest: Int
    /// When set, only backups older than this many days are eligible. Newer backups stay.
    public var olderThanDays: Int?

    public init(keepNewest: Int = 3, olderThanDays: Int? = 90) {
        self.keepNewest = min(max(keepNewest, 1), 50)
        self.olderThanDays = olderThanDays.map { max($0, 1) }
    }
}

public enum BackupRetentionCategory: String, CaseIterable, Sendable, Hashable {
    case configuration, containers, saves, runtime
}

public struct BackupRetentionPlan: Sendable, Equatable {
    public struct Item: Identifiable, Sendable, Equatable {
        public let id: String
        public let category: BackupRetentionCategory
        public let name: String
        public let path: URL
        public let date: Date
        public let bytes: Int64
        public let files: Int
        public let group: String
    }

    public let policy: BackupRetentionPolicy
    public let items: [Item]

    public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    public var files: Int { items.reduce(0) { $0 + $1.files } }
    public func items(for category: BackupRetentionCategory) -> [Item] {
        items.filter { $0.category == category }
    }
}

/// Prunes old backup sets only after the newest recovery point in each group is
/// verified. Corrupt, incomplete and interrupted backups are never deleted.
public enum BackupRetention {
    public static func plan(paths: AppPaths, policy: BackupRetentionPolicy,
                            now: Date = Date()) throws -> BackupRetentionPlan {
        let policy = BackupRetentionPolicy(keepNewest: policy.keepNewest, olderThanDays: policy.olderThanDays)
        var candidates: [Candidate] = []
        candidates += configurationCandidates(paths: paths)
        candidates += containerCandidates(paths: paths)
        candidates += try saveCandidates(paths: paths)
        candidates += runtimeCandidates(paths: paths)
        let selected = select(candidates, policy: policy, now: now)
        let items = selected.map { candidate -> BackupRetentionPlan.Item in
            let measured = StorageMeasure.measure(candidate.path)
            return BackupRetentionPlan.Item(
                id: "\(candidate.category.rawValue):\(candidate.path.standardizedFileURL.path)",
                category: candidate.category, name: candidate.name, path: candidate.path,
                date: candidate.date, bytes: measured.bytes, files: measured.files, group: candidate.group)
        }
        return BackupRetentionPlan(policy: policy, items: items)
    }

    public static func apply(
        paths: AppPaths,
        policy: BackupRetentionPolicy,
        now: Date = Date(),
        trash: (URL) throws -> Void = { try FileStore.fm.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> StorageCleanupResult {
        let plan = try plan(paths: paths, policy: policy, now: now)
        guard !plan.items.isEmpty else { return .zero }
        var released: Int64 = 0, files = 0, count = 0

        for category in [BackupRetentionCategory.runtime, .containers, .saves, .configuration] {
            let items = plan.items(for: category).filter {
                let values = try? $0.path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values?.isDirectory == true && values?.isSymbolicLink != true
            }
            guard !items.isEmpty else { continue }
            if category == .saves {
                // Remove history registrations first. If this fails, no save
                // folders are moved; if a later Trash move fails the folder is
                // still on disk rather than leaving a dangling restore entry.
                try SaveManagerStore.removeBackups(directories: items.map(\.path.path), paths: paths)
            }
            for item in items {
                let measured = StorageMeasure.measure(item.path)
                try trash(item.path)
                released += measured.bytes
                files += measured.files
                count += 1
            }
        }
        return StorageCleanupResult(releasedBytes: released, files: files, items: count)
    }

    private struct Candidate {
        let category: BackupRetentionCategory
        let group: String
        let name: String
        let path: URL
        let date: Date
    }

    private static func select(_ candidates: [Candidate], policy: BackupRetentionPolicy, now: Date) -> [Candidate] {
        let cutoff = policy.olderThanDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
        var result: [Candidate] = []
        for (_, group) in Dictionary(grouping: candidates, by: \.group) {
            let sorted = group.sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.path.path < $1.path.path
            }
            for (index, candidate) in sorted.enumerated() {
                guard index >= policy.keepNewest else { continue }
                if let cutoff, candidate.date >= cutoff { continue }
                result.append(candidate)
            }
        }
        return result.sorted {
            if $0.category != $1.category {
                return BackupRetentionCategory.allCases.firstIndex(of: $0.category)! <
                    BackupRetentionCategory.allCases.firstIndex(of: $1.category)!
            }
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.path.path < $1.path.path
        }
    }

    // MARK: Configuration backups

    private struct ConfigurationEntry {
        let folder: URL
        let record: BackupRecord
    }

    private static func configurationCandidates(paths: AppPaths) -> [Candidate] {
        let root = paths.backups
        guard isRealDirectory(root), realChildDirectories(root) != nil else { return [] }
        var entries: [ConfigurationEntry] = []
        for folder in realChildDirectories(root) ?? [] {
            guard let record = try? FileStore.decode(BackupRecord.self, at: folder.appendingPathComponent("record.json")),
                  record.id == folder.lastPathComponent,
                  verifiedConfiguration(record, in: folder) else { continue }
            entries.append(ConfigurationEntry(folder: folder, record: record))
        }
        return entries.map {
            Candidate(category: .configuration, group: "configuration", name: $0.folder.lastPathComponent,
                      path: $0.folder, date: $0.record.date)
        }
    }

    private static func verifiedConfiguration(_ record: BackupRecord, in folder: URL) -> Bool {
        guard !record.id.isEmpty, !record.id.contains("/"), !record.id.contains("\\") else { return false }
        for file in record.files {
            guard !file.stored.isEmpty, !file.stored.contains("/"), !file.stored.contains("\\"),
                  file.original.hasPrefix("/"), !record.files.contains(where: { $0.stored == file.stored && $0.original != file.original }) else {
                return false
            }
            if file.existed {
                guard let data = try? FileStore.read(folder.appendingPathComponent(file.stored)),
                      FileStore.hash(data) == file.sha256 else { return false }
            } else if file.sha256 != FileStore.hash(Data()) {
                return false
            }
        }
        return true
    }

    // MARK: Container backups

    private static func containerCandidates(paths: AppPaths) -> [Candidate] {
        let root = paths.data.appendingPathComponent("ContainerBackups")
        guard isRealDirectory(root), realChildDirectories(root) != nil else { return [] }
        return (realChildDirectories(root) ?? []).compactMap { folder in
            let name = folder.lastPathComponent
            guard !name.hasPrefix("."),
                  let item = try? FileStore.decode(ContainerBackup.self, at: folder.appendingPathComponent("receipt.json")),
                  item.id == name, UUID(uuidString: item.id) != nil,
                  TextUtil.validID(String(item.appID)) != nil, item.library.hasPrefix("/"),
                  isRealDirectory(folder.appendingPathComponent("pfx")) else { return nil }
            let profile = item.profile?.id.uuidString ?? "none"
            let library = URL(fileURLWithPath: item.library).standardizedFileURL.path
            return Candidate(category: .containers,
                             group: "container:\(item.appID):\(item.runtime.rawValue):\(library):\(profile)",
                             name: name, path: folder, date: item.created)
        }
    }

    // MARK: Save backups

    private static func saveCandidates(paths: AppPaths) throws -> [Candidate] {
        let root = paths.data.appendingPathComponent("SaveBackups")
        guard isRealDirectory(root) else { return [] }
        let state = try SaveManagerStore.load(paths: paths)
        let rootPath = root.standardizedFileURL.path
        var seen = Set<String>()
        var result: [Candidate] = []
        for record in state.backups {
            let url = URL(fileURLWithPath: record.directory).standardizedFileURL
            guard url.path.hasPrefix(rootPath + "/"), url.path != rootPath,
                  seen.insert(url.path).inserted,
                  let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  (try? Saves.verifyBackup(url)) != nil else { continue }
            result.append(Candidate(category: .saves, group: "save:\(record.appID):\(record.source)",
                                    name: url.lastPathComponent, path: url, date: record.created))
        }
        return result
    }

    // MARK: Runtime backups

    private struct RuntimeSnapshot: Decodable {
        struct Item: Decodable {
            let original: String
            let stored: String
            let existed: Bool
            let sha256: String
        }
        let items: [Item]
    }

    private static func runtimeCandidates(paths: AppPaths) -> [Candidate] {
        let root = paths.data.appendingPathComponent("RuntimeBackups")
        guard isRealDirectory(root), realChildDirectories(root) != nil else { return [] }
        var candidates: [Candidate] = []
        var newestByGroup: [String: Candidate] = [:]
        for folder in realChildDirectories(root) ?? [] {
            let name = folder.lastPathComponent
            guard name.hasPrefix("Kernel-") || name.hasPrefix("NotProton-") else { continue }
            // A missing or unrecognized status can be an installation still
            // writing its snapshot. Keep every runtime restore point until the
            // installer finishes or recovery resolves it.
            guard let status = try? FileStore.text(folder.appendingPathComponent("status")) else { return [] }
            let value = status.trimmingCharacters(in: .whitespacesAndNewlines)
            if value == "restored" { continue }
            guard value == "complete" else { return [] }
            guard structurallyValidRuntime(folder) else { continue }
            let group = String(name.split(separator: "-").first ?? "runtime")
            let date = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let candidate = Candidate(category: .runtime, group: "runtime:\(group)", name: name,
                                      path: folder, date: date)
            candidates.append(candidate)
            if let current = newestByGroup[group] {
                if date > current.date || (date == current.date && folder.path < current.path.path) {
                    newestByGroup[group] = candidate
                }
            } else {
                newestByGroup[group] = candidate
            }
        }
        guard !newestByGroup.isEmpty else { return [] }
        for candidate in newestByGroup.values {
            guard fullyVerifiedRuntime(candidate.path) else { return [] }
        }
        return candidates
    }

    private static func structurallyValidRuntime(_ folder: URL) -> Bool {
        guard let snapshot = try? FileStore.decode(RuntimeSnapshot.self, at: folder.appendingPathComponent("snapshot.json")),
              !snapshot.items.isEmpty else { return false }
        var storedNames = Set<String>()
        for item in snapshot.items {
            guard item.original.hasPrefix("/"), !item.stored.isEmpty,
                  item.stored.allSatisfy(\.isNumber), storedNames.insert(item.stored).inserted else { return false }
            if item.existed {
                guard TextUtil.validKey(item.sha256),
                      FileStore.fm.fileExists(atPath: folder.appendingPathComponent(item.stored).path) else { return false }
            } else {
                guard item.sha256 == "missing" else { return false }
            }
        }
        guard let installed = try? FileStore.decode([String].self, at: folder.appendingPathComponent("installed.json")),
              installed.count == snapshot.items.count else { return false }
        return zip(installed, snapshot.items).allSatisfy { hash, item in
            item.existed ? TextUtil.validKey(hash) : hash == "missing"
        }
    }

    private static func fullyVerifiedRuntime(_ folder: URL) -> Bool {
        guard let snapshot = try? FileStore.decode(RuntimeSnapshot.self, at: folder.appendingPathComponent("snapshot.json")),
              let installed = try? FileStore.decode([String].self, at: folder.appendingPathComponent("installed.json")),
              installed.count == snapshot.items.count else { return false }
        for (item, expectedInstalled) in zip(snapshot.items, installed) {
            let stored = folder.appendingPathComponent(item.stored)
            guard let digest = try? runtimeDigest(stored),
                  digest == item.sha256 else { return false }
            if !item.existed, expectedInstalled != "missing" { return false }
            if item.existed, !TextUtil.validKey(expectedInstalled) { return false }
        }
        return true
    }

    /// Must match the installer snapshot digest (file content, names, types and link targets).
    private static func runtimeDigest(_ root: URL) throws -> String {
        let fm = FileStore.fm
        guard fm.fileExists(atPath: root.path) || (try? fm.destinationOfSymbolicLink(atPath: root.path)) != nil else {
            return "missing"
        }
        var hash = SHA256()
        func visit(_ url: URL, relative: String) throws {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            let type = attributes[.type] as? FileAttributeType
            hash.update(data: Data((relative + "\0" + (type?.rawValue ?? "") + "\0").utf8))
            if type == .typeSymbolicLink {
                hash.update(data: Data(try fm.destinationOfSymbolicLink(atPath: url.path).utf8))
            } else if type == .typeDirectory {
                for name in try fm.contentsOfDirectory(atPath: url.path).sorted() {
                    try visit(url.appendingPathComponent(name), relative: relative + "/" + name)
                }
            } else if type == .typeRegular {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
            } else {
                throw AppFailure("Unsupported runtime backup file: \(relative)")
            }
            hash.update(data: Data([0]))
        }
        try visit(root, relative: "")
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Paths

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return false }
        return url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL
    }

    private static func realChildDirectories(_ root: URL) -> [URL]? {
        guard isRealDirectory(root) else { return nil }
        guard let children = try? FileStore.fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) else { return nil }
        return children.filter { child in
            guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }
}
