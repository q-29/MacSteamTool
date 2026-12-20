import Foundation

/// Read-only model of the disk space MacSteamTool keeps in caches, runtime versions,
/// backups and per-game prefixes. Cleanup is intentionally limited to disposable data.
public struct StorageReport: Sendable, Equatable {
    public enum CategoryID: String, Sendable, CaseIterable {
        case downloads, runtimes, backups, prefixes
    }

    public enum ItemKind: String, Sendable {
        case appCache, wineDownloadCache, valvePackageCache
        case activeRuntime, staleRuntime
        case wineToolBackups, kernelBackups, containerBackups, saveBackups, configurationBackups
        case prefix
    }

    public struct Item: Identifiable, Sendable, Equatable {
        public let id: String
        public let kind: ItemKind
        public let name: String
        public let detail: String
        public let path: URL
        public let bytes: Int64
        public let files: Int
        public let removable: Bool
        public let active: Bool
        public let backupCount: Int?

        public init(id: String, kind: ItemKind, name: String, detail: String, path: URL, bytes: Int64,
                    files: Int, removable: Bool, active: Bool = false, backupCount: Int? = nil) {
            self.id = id; self.kind = kind; self.name = name; self.detail = detail; self.path = path
            self.bytes = bytes; self.files = files; self.removable = removable; self.active = active
            self.backupCount = backupCount
        }
    }

    public struct Category: Identifiable, Sendable, Equatable {
        public let id: CategoryID
        public let items: [Item]

        public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
        public var removableBytes: Int64 { items.filter(\.removable).reduce(0) { $0 + $1.bytes } }
        public var removableItems: [Item] { items.filter(\.removable) }
    }

    public let categories: [Category]

    public var totalBytes: Int64 { categories.reduce(0) { $0 + $1.bytes } }
    public var removableBytes: Int64 { categories.reduce(0) { $0 + $1.removableBytes } }
    public func category(_ id: CategoryID) -> Category? { categories.first { $0.id == id } }

    /// Available capacity on the volume containing `url`, or its nearest existing ancestor.
    public static func availableBytes(at url: URL) -> Int64? {
        var target = url.standardizedFileURL
        while !FileStore.fm.fileExists(atPath: target.path), target.path != "/" {
            target.deleteLastPathComponent()
        }
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let values = try? target.resourceValues(forKeys: keys) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage { return important }
        return values.volumeAvailableCapacity.map { Int64($0) }
    }

    public static func scan(paths: AppPaths) -> StorageReport {
        StorageReport(categories: [
            downloads(paths),
            runtimes(paths),
            backups(paths),
            prefixes(paths),
        ])
    }

    private static func downloads(_ paths: AppPaths) -> Category {
        var items: [Item] = []
        let cache = paths.cache
        var appBytes: Int64 = 0, appFiles = 0
        for name in CacheMaintenance.disposable {
            let measured = StorageMeasure.measure(cache.appendingPathComponent(name))
            appBytes += measured.bytes; appFiles += measured.files
        }
        if appBytes > 0 || appFiles > 0 {
            items.append(Item(id: "downloads.app-cache", kind: .appCache, name: "App cache",
                              detail: "Metadata, covers, charts, keys and temporary patches",
                              path: cache, bytes: appBytes, files: appFiles, removable: true))
        }
        let wine = StorageMeasure.measure(cache.appendingPathComponent("FreeRuntime"))
        if wine.bytes > 0 || wine.files > 0 {
            items.append(Item(id: "downloads.wine", kind: .wineDownloadCache, name: "Wine download cache",
                              detail: "Runtime image, renderer archives and installer downloads",
                              path: cache.appendingPathComponent("FreeRuntime"), bytes: wine.bytes,
                              files: wine.files, removable: true))
        }
        let valve = StorageMeasure.measure(cache.appendingPathComponent("ValvePackages"))
        if valve.bytes > 0 || valve.files > 0 {
            items.append(Item(id: "downloads.valve", kind: .valvePackageCache, name: "Valve package cache",
                              detail: "Pinned Valve packages reused by runtime installers",
                              path: cache.appendingPathComponent("ValvePackages"), bytes: valve.bytes,
                              files: valve.files, removable: true))
        }
        return Category(id: .downloads, items: items)
    }

    private static func runtimes(_ paths: AppPaths) -> Category {
        let versions = FreeRuntime.root(paths).appendingPathComponent("versions")
        let protected = StorageMaintenance.protectedRuntimeVersions(paths)
        let activeValid = FreeRuntime.installedRoot(paths) != nil
        let folders = StorageMeasure.directChildDirectories(versions).sorted { $0.lastPathComponent < $1.lastPathComponent }
        let items = folders.map { folder -> Item in
            let measured = StorageMeasure.measure(folder)
            let active = protected.contains(StorageMeasure.resolvedKey(folder))
            return Item(id: "runtimes.\(folder.lastPathComponent)", kind: active ? .activeRuntime : .staleRuntime,
                        name: folder.lastPathComponent, detail: active ? "Active Wine runtime" : "Previous runtime version",
                        path: folder, bytes: measured.bytes, files: measured.files,
                        removable: !active && activeValid, active: active)
        }.sorted { lhs, rhs in
            if lhs.active != rhs.active { return lhs.active }
            return lhs.name < rhs.name
        }
        return Category(id: .runtimes, items: items)
    }

    private static func backups(_ paths: AppPaths) -> Category {
        var items: [Item] = []
        let wineBackups = FreeRuntime.root(paths).appendingPathComponent("backups")
        let wineSets = StorageMeasure.directChildDirectories(wineBackups).count
        let wine = StorageMeasure.measure(wineBackups)
        let runtimeValid = FreeRuntime.installedRoot(paths) != nil
        if wine.bytes > 0 || wine.files > 0 || wineSets > 0 {
            items.append(Item(id: "backups.wine", kind: .wineToolBackups, name: "Wine tool backups",
                              detail: "Previous Wine tool registrations", path: wineBackups, bytes: wine.bytes,
                              files: wine.files, removable: runtimeValid && wineSets > 0, backupCount: wineSets))
        }
        appendBackup(&items, id: "backups.kernel", kind: .kernelBackups, name: "Kernel installer backups",
                     detail: "Restore points for kernel updates",
                     folder: paths.data.appendingPathComponent("RuntimeBackups"))
        appendBackup(&items, id: "backups.container", kind: .containerBackups, name: "Container backups",
                     detail: "Restore points for game containers",
                     folder: paths.data.appendingPathComponent("ContainerBackups"))
        appendBackup(&items, id: "backups.save", kind: .saveBackups, name: "Save backups",
                     detail: "Snapshots made before removals and save recovery",
                     folder: paths.data.appendingPathComponent("SaveBackups"))
        appendBackup(&items, id: "backups.configuration", kind: .configurationBackups, name: "Configuration backups",
                     detail: "Automatic rollback records for configuration changes", folder: paths.backups)
        return Category(id: .backups, items: items)
    }

    private static func appendBackup(_ items: inout [Item], id: String, kind: ItemKind, name: String,
                                     detail: String, folder: URL) {
        let sets = StorageMeasure.directChildDirectories(folder).count
        let measured = StorageMeasure.measure(folder)
        guard measured.bytes > 0 || measured.files > 0 || sets > 0 else { return }
        items.append(Item(id: id, kind: kind, name: name, detail: detail, path: folder, bytes: measured.bytes,
                          files: measured.files, removable: false, backupCount: sets))
    }

    private static func prefixes(_ paths: AppPaths) -> Category {
        let installed = SteamLibrary.installed(paths)
        var libraryNames: [String: String] = [:], idNames: [Int: String] = [:]
        for game in installed {
            libraryNames["\(game.id)|\(game.library.standardizedFileURL.path)"] = game.name
            if idNames[game.id] == nil { idNames[game.id] = game.name }
        }
        let selected = Set(SteamLibrary.prefixes(paths).map { StorageMeasure.standardizedKey($0.url) })
        var seen = Set<String>()
        var items: [Item] = []
        for container in GameContainers.all(paths) {
            let key = StorageMeasure.standardizedKey(container.prefix)
            guard seen.insert(key).inserted else { continue }
            let measured = StorageMeasure.measure(container.prefix)
            let name = libraryNames["\(container.appID)|\(container.library.standardizedFileURL.path)"]
                ?? idNames[container.appID] ?? "App \(container.appID)"
            let runtime: String
            switch container.runtime {
            case .crossOver: runtime = "CrossOver"
            case .managedWine: runtime = "MacSteamTool Wine"
            case .localWine: runtime = "Local Wine"
            }
            items.append(Item(id: "prefix.\(key)", kind: .prefix, name: name,
                              detail: "AppID \(container.appID) · \(runtime)", path: container.prefix,
                              bytes: measured.bytes, files: measured.files, removable: false,
                              active: selected.contains(key)))
        }
        return Category(id: .prefixes, items: items.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.detail < $1.detail
        })
    }
}

public struct StorageCleanupResult: Sendable, Equatable {
    public let releasedBytes: Int64
    public let files: Int
    public let items: Int

    public init(releasedBytes: Int64, files: Int, items: Int) {
        self.releasedBytes = releasedBytes; self.files = files; self.items = items
    }
    public static let zero = StorageCleanupResult(releasedBytes: 0, files: 0, items: 0)
}

/// Cleanup operations keep the active runtime, recovery backups and prefixes. Cache
/// removals are validated and quarantined; old runtime data moves to the Trash.
public enum StorageMaintenance {
    public static func clearAppCache(paths: AppPaths) throws -> StorageCleanupResult {
        let before = try CacheMaintenance.summary(paths: paths)
        guard before.entries > 0 else { return .zero }
        let cleared = try CacheMaintenance.clear(paths: paths)
        return StorageCleanupResult(releasedBytes: cleared.bytes, files: cleared.entries, items: 1)
    }

    public static func clearWineDownloads(paths: AppPaths) throws -> StorageCleanupResult {
        let cache = paths.cache.standardizedFileURL
        let fm = FileStore.fm
        guard cache.resolvingSymlinksInPath().standardizedFileURL == cache else {
            throw AppFailure("Cache directory cannot be a symbolic link")
        }
        let protected = protectedPaths(paths)
        var targets: [URL] = []
        for name in ["FreeRuntime", "ValvePackages"] {
            let target = cache.appendingPathComponent(name)
            let values = try? target.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true { throw AppFailure("Download cache cannot be a symbolic link") }
            if values == nil && !fm.fileExists(atPath: target.path) { continue }
            guard target.resolvingSymlinksInPath().standardizedFileURL == target.standardizedFileURL else {
                throw AppFailure("Download cache cannot be a symbolic link")
            }
            guard fm.fileExists(atPath: target.path) else { continue }
            guard !protected.contains(where: { url in
                let path = url.resolvingSymlinksInPath().standardizedFileURL.path
                return path == target.path || path.hasPrefix(target.path + "/") || target.path.hasPrefix(path + "/")
            }) else { throw AppFailure("Cache overlaps a game or configuration folder; nothing cleared") }
            targets.append(target)
        }
        guard !targets.isEmpty else { return .zero }
        var bytes: Int64 = 0, files = 0
        for target in targets {
            let measured = StorageMeasure.measure(target)
            bytes += measured.bytes; files += measured.files
        }
        let quarantine = cache.appendingPathComponent(".clear-\(UUID().uuidString)")
        try FileStore.mkdir(quarantine)
        var moved: [(URL, URL)] = []
        do {
            for target in targets {
                let destination = quarantine.appendingPathComponent(target.lastPathComponent)
                try fm.moveItem(at: target, to: destination)
                moved.append((target, destination))
            }
        } catch {
            for (target, destination) in moved.reversed() { try? fm.moveItem(at: destination, to: target) }
            try? fm.removeItem(at: quarantine)
            throw error
        }
        try fm.removeItem(at: quarantine)
        return StorageCleanupResult(releasedBytes: bytes, files: files, items: targets.count)
    }

    public static func staleRuntimeVersions(paths: AppPaths) -> [URL] {
        let versions = FreeRuntime.root(paths).appendingPathComponent("versions")
        guard let values = try? versions.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true,
              versions.resolvingSymlinksInPath().standardizedFileURL == versions.standardizedFileURL else { return [] }
        let protected = protectedRuntimeVersions(paths)
        return StorageMeasure.directChildDirectories(versions).filter {
            !protected.contains(StorageMeasure.resolvedKey($0))
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public static func removeStaleRuntimeVersions(
        paths: AppPaths,
        trash: (URL) throws -> Void = { try FileStore.fm.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> StorageCleanupResult {
        let support = FreeRuntime.root(paths)
        let versions = support.appendingPathComponent("versions")
        if let values = try? versions.resourceValues(forKeys: [.isSymbolicLinkKey]) {
            guard values.isSymbolicLink != true,
                  versions.resolvingSymlinksInPath().standardizedFileURL == versions.standardizedFileURL else {
                throw AppFailure("Runtime versions folder cannot be a symbolic link")
            }
        }
        let candidates = staleRuntimeVersions(paths: paths)
        guard !candidates.isEmpty else { return .zero }
        guard FreeRuntime.installedRoot(paths) != nil else {
            throw AppFailure("The active Wine runtime could not be verified; old versions were kept")
        }
        var bytes: Int64 = 0, files = 0
        for candidate in candidates {
            let measured = StorageMeasure.measure(candidate)
            bytes += measured.bytes; files += measured.files
        }
        for candidate in candidates { try trash(candidate) }
        return StorageCleanupResult(releasedBytes: bytes, files: files, items: candidates.count)
    }

    public static func obsoleteToolBackups(paths: AppPaths) -> [URL] {
        let folder = FreeRuntime.root(paths).appendingPathComponent("backups")
        return StorageMeasure.directChildDirectories(folder).filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public static func removeObsoleteToolBackups(
        paths: AppPaths,
        trash: (URL) throws -> Void = { try FileStore.fm.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> StorageCleanupResult {
        let folder = FreeRuntime.root(paths).appendingPathComponent("backups")
        if let values = try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]) {
            guard values.isSymbolicLink != true,
                  folder.resolvingSymlinksInPath().standardizedFileURL == folder.standardizedFileURL else {
                throw AppFailure("Wine backups folder cannot be a symbolic link")
            }
        }
        let candidates = obsoleteToolBackups(paths: paths)
        guard !candidates.isEmpty else { return .zero }
        guard FreeRuntime.installedRoot(paths) != nil else {
            throw AppFailure("The installed Wine runtime could not be verified; backups were kept")
        }
        var bytes: Int64 = 0, files = 0
        for candidate in candidates {
            let measured = StorageMeasure.measure(candidate)
            bytes += measured.bytes; files += measured.files
        }
        for candidate in candidates { try trash(candidate) }
        return StorageCleanupResult(releasedBytes: bytes, files: files, items: candidates.count)
    }

    static func protectedRuntimeVersions(_ paths: AppPaths) -> Set<String> {
        let versions = FreeRuntime.root(paths).appendingPathComponent("versions")
        var result = Set<String>()
        if let installed = FreeRuntime.installedRoot(paths) {
            let key = StorageMeasure.resolvedKey(installed)
            if StorageMeasure.resolvedKey(installed.deletingLastPathComponent()) == StorageMeasure.resolvedKey(versions) {
                result.insert(key)
            }
        }
        let tool = FreeRuntime.tool(paths)
        if let value = try? FileStore.text(tool.appendingPathComponent("runtime-root")),
           value.hasPrefix("/"), !value.contains("\n") {
            let candidate = URL(fileURLWithPath: value).standardizedFileURL
            if candidate.deletingLastPathComponent().path == versions.standardizedFileURL.path {
                result.insert(StorageMeasure.resolvedKey(candidate))
            }
        }
        return result
    }

    private static func protectedPaths(_ paths: AppPaths) -> [URL] {
        let cloud = (try? StatisticsConfiguration.legacySaveFolder(paths: paths)) ?? ""
        return [paths.steam, paths.macSteam, paths.notProton, paths.lua, paths.backups]
            + (cloud.hasPrefix("/") ? [URL(fileURLWithPath: cloud)] : [])
    }
}

enum StorageMeasure {
    static func measure(_ root: URL) -> (bytes: Int64, files: Int) {
        let fm = FileStore.fm
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        guard let rootValues = try? root.resourceValues(forKeys: keys), rootValues.isSymbolicLink != true else {
            return (0, 0)
        }
        if rootValues.isRegularFile == true {
            return (Int64(rootValues.fileSize ?? 0), 1)
        }
        guard rootValues.isDirectory == true else { return (0, 0) }
        var bytes: Int64 = 0, files = 0
        var stack = [root]
        while let directory = stack.popLast() {
            guard let children = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: []) else { continue }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    stack.append(child)
                } else if values.isRegularFile == true {
                    bytes += Int64(values.fileSize ?? 0); files += 1
                }
            }
        }
        return (bytes, files)
    }

    static func directChildDirectories(_ directory: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let root = try? directory.resourceValues(forKeys: keys), root.isDirectory == true, root.isSymbolicLink != true else {
            return []
        }
        let children = (try? FileStore.fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [])) ?? []
        return children.filter { child in
            guard let values = try? child.resourceValues(forKeys: keys) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    static func standardizedKey(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    static func resolvedKey(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
