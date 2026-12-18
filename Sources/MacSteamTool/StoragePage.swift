import SwiftUI
import AppKit
import MacSteamToolCore

/// Disk usage by cached downloads, runtime versions, backups and per-game prefixes,
/// with cleanup limited to disposable data.
struct StoragePage: View {
    @EnvironmentObject var model: AppModel
    @ViewState<StorageReport?> private var report: StorageReport?
    @ViewState<Bool> private var measuring = false
    @ViewState<String> private var notice = ""
    @ViewState<CleanupAction?> private var pending: CleanupAction?

    private enum CleanupAction: String, Identifiable {
        case appCache, wineDownloads, staleVersions, toolBackups
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(title: model.tr("Storage", "Storage"),
                       subtitle: model.tr("See what MacSteamTool and your game prefixes keep on disk, and safely clear disposable data.",
                                          "See what MacSteamTool and your game prefixes keep on disk, and safely clear disposable data.")) {
                HStack {
                    if measuring { ProgressView().controlSize(.small) }
                    Button(model.tr("Open data folder", "Open data folder")) { model.openFolder(model.paths.data) }
                    Button(model.tr("Refresh", "Refresh")) { Task { await reload() } }.disabled(measuring || model.busy)
                }
            }
            if let report {
                summary(report)
                if !notice.isEmpty {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.green)
                        Text(notice).font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(report.categories) { category in
                    categoryPanel(category)
                }
                Text(model.tr("Cleanup removes only disposable caches, old runtime versions and obsolete Wine tool backups. Configuration, save, container and kernel backups and all game prefixes stay in place.",
                              "Cleanup removes only disposable caches, old runtime versions and obsolete Wine tool backups. Configuration, save, container and kernel backups and all game prefixes stay in place."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Panel {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(model.tr("Measuring disk usage…", "Measuring disk usage…")).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { Task { await reload() } }
        .onChange(of: model.busy) { wasBusy, busy in
            if wasBusy && !busy { Task { await reload() } }
        }
        .confirmationDialog(pending.map(dialogTitle) ?? model.tr("Confirm cleanup", "Confirm cleanup"),
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { action in
            Button(confirmTitle(action), role: .destructive) { start(action) }
            Button(model.tr("Cancel", "Cancel"), role: .cancel) { pending = nil }
        } message: { action in
            Text(dialogMessage(action))
        }
    }

    private func summary(_ report: StorageReport) -> some View {
        let files = report.categories.reduce(0) { $0 + $1.items.reduce(0) { $0 + $1.files } }
        return HStack(spacing: 15) {
            metric(model.tr("TRACKED STORAGE", "TRACKED STORAGE"), value: size(report.totalBytes),
                   detail: "\(files) " + model.tr("files", "files"), icon: "internaldrive", color: Palette.accent)
            metric(model.tr("SAFE TO RECLAIM", "SAFE TO RECLAIM"), value: size(report.removableBytes),
                   detail: model.tr("Caches, old versions and tool backups", "Caches, old versions and tool backups"),
                   icon: "trash", color: Palette.green)
        }
    }

    private func metric(_ title: String, value: String, detail: String, icon: String, color: Color) -> some View {
        Panel(padding: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 7) {
                    Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: icon).font(.system(size: 22, weight: .light)).foregroundStyle(color)
                    .padding(12).background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
            }
        }
    }

    private func categoryPanel(_ category: StorageReport.Category) -> some View {
        Panel {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: categoryIcon(category.id)).foregroundStyle(Palette.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(categoryTitle(category.id)).font(.headline)
                    Text(categorySubtitle(category.id)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(size(category.bytes)).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            if category.items.isEmpty {
                Text(emptyText(category.id)).font(.caption).foregroundStyle(.secondary).padding(.vertical, 2)
            } else {
                VStack(spacing: 0) {
                    ForEach(category.items) { item in
                        itemRow(item)
                        if item.id != category.items.last?.id { Divider().padding(.vertical, 3) }
                    }
                }
                Divider().padding(.vertical, 2)
                actions(category)
            }
        }
    }

    private func itemRow(_ item: StorageReport.Item) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: itemIcon(item.kind))
                .foregroundStyle(item.active ? Palette.green : .secondary)
                .frame(width: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).font(.system(size: 12, weight: .medium)).lineLimit(2)
                    if item.kind == .activeRuntime || item.kind == .staleRuntime {
                        Pill(text: item.active ? model.tr("Active", "Active") : model.tr("Old", "Old"),
                             color: item.active ? Palette.green : Palette.amber)
                    }
                    if item.kind == .prefix && item.active {
                        Pill(text: model.tr("Selected", "Selected"), color: Palette.green)
                    }
                }
                Text(itemDetail(item)).font(.caption).foregroundStyle(.secondary)
                Text(item.path.path).font(.system(size: 9, design: .monospaced)).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                Text(size(item.bytes)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                Text(countText(item)).font(.caption2).foregroundStyle(.secondary)
                Button { model.openFolder(item.path) } label: {
                    Label(model.tr("Show", "Show"), systemImage: "folder").labelStyle(.titleAndIcon).font(.caption2)
                }
                .buttonStyle(.borderless)
                .disabled(!FileStore.fm.fileExists(atPath: item.path.path))
                .help(model.tr("Show in Finder", "Show in Finder"))
            }
        }.padding(.vertical, 4)
    }

    @ViewBuilder private func actions(_ category: StorageReport.Category) -> some View {
        switch category.id {
        case .downloads:
            let hasApp = category.items.contains { $0.kind == .appCache }
            let hasWine = category.items.contains { $0.kind == .wineDownloadCache || $0.kind == .valvePackageCache }
            HStack {
                if hasApp {
                    Button(model.tr("Clear app cache…", "Clear app cache…")) { pending = .appCache }.disabled(model.busy)
                }
                if hasWine {
                    Button(model.tr("Clear Wine downloads…", "Clear Wine downloads…")) { pending = .wineDownloads }.disabled(model.busy)
                }
                Spacer()
            }
        case .runtimes:
            let stale = category.items.filter { $0.kind == .staleRuntime }.count
            let removable = category.items.filter { $0.removable }.count
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Button(model.tr("Remove old versions…", "Remove old versions…")) { pending = .staleVersions }
                        .disabled(model.busy || model.steamRunning || removable == 0)
                    if stale > 0 {
                        Button(model.tr("Previous runtimes…", "Previous runtimes…")) { model.page = .runtime }
                            .disabled(model.busy)
                            .help(model.tr("Verify and roll back a previous Wine runtime in Runtime", "Verify and roll back a previous Wine runtime in Runtime"))
                    }
                    if stale > 0 && removable > 0 {
                        Text("\(removable) " + model.tr("old version(s) can be moved to Trash", "old version(s) can be moved to Trash"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if stale > removable {
                        Text(model.tr("Kept until a valid active runtime is installed.", "Kept until a valid active runtime is installed."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if model.steamRunning && removable > 0 {
                        Text(model.tr("Quit Steam first.", "Quit Steam first.")).font(.caption).foregroundStyle(Palette.amber)
                    }
                    Spacer()
                }
                Text(model.tr("The active registered version is always kept.", "The active registered version is always kept."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .backups:
            VStack(alignment: .leading, spacing: 6) {
                if let wine = category.items.first(where: { $0.kind == .wineToolBackups }), (wine.backupCount ?? 0) > 0 {
                    HStack {
                        Button(model.tr("Remove old Wine tool backups…", "Remove old Wine tool backups…")) { pending = .toolBackups }
                            .disabled(model.busy || !wine.removable)
                        if !wine.removable {
                            Text(model.tr("Kept until a valid Wine runtime is installed.", "Kept until a valid Wine runtime is installed."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                Text(model.tr("Configuration, save, container and kernel backups are kept for recovery.", "Configuration, save, container and kernel backups are kept for recovery."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .prefixes:
            HStack {
                Text(model.tr("Prefixes can contain in-game saves and settings. Remove containers from the Containers page.", "Prefixes can contain in-game saves and settings. Remove containers from the Containers page."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(model.tr("Manage containers", "Manage containers")) { model.page = .containers }
            }
        }
    }

    private func reload() async {
        guard !measuring else { return }
        measuring = true
        defer { measuring = false }
        let paths = model.paths
        let result = await Task.detached { StorageReport.scan(paths: paths) }.value
        report = result
    }

    private func start(_ action: CleanupAction) {
        pending = nil
        notice = ""
        let paths = model.paths
        let title: String
        switch action {
        case .appCache: title = model.tr("Clear app cache", "Clear app cache")
        case .wineDownloads: title = model.tr("Clear Wine downloads", "Clear Wine downloads")
        case .staleVersions: title = model.tr("Remove old runtime versions", "Remove old runtime versions")
        case .toolBackups: title = model.tr("Remove old Wine tool backups", "Remove old Wine tool backups")
        }
        model.run(title, cancellable: false) {
            if action == .appCache {
                model.stopManifestMonitor()
                model.metadataTask?.cancel(); model.metadataTask = nil
            }
            let result = try await Task.detached {
                switch action {
                case .appCache: return try StorageMaintenance.clearAppCache(paths: paths)
                case .wineDownloads: return try StorageMaintenance.clearWineDownloads(paths: paths)
                case .staleVersions: return try StorageMaintenance.removeStaleRuntimeVersions(paths: paths)
                case .toolBackups: return try StorageMaintenance.removeObsoleteToolBackups(paths: paths)
                }
            }.value
            if action == .appCache { model.metadata.removeAll() }
            let updated = await Task.detached { StorageReport.scan(paths: paths) }.value
            report = updated
            notice = completion(action, result)
            model.refresh()
        }
    }

    private func dialogTitle(_ action: CleanupAction) -> String {
        switch action {
        case .appCache: return model.tr("Clear app cache?", "Clear app cache?")
        case .wineDownloads: return model.tr("Clear Wine download caches?", "Clear Wine download caches?")
        case .staleVersions: return model.tr("Move old runtime versions to Trash?", "Move old runtime versions to Trash?")
        case .toolBackups: return model.tr("Move old Wine tool backups to Trash?", "Move old Wine tool backups to Trash?")
        }
    }

    private func dialogMessage(_ action: CleanupAction) -> String {
        switch action {
        case .appCache:
            return model.tr("Metadata, covers, charts, keys and temporary patches will be cleared. Game lists, saves, backups and the active runtime stay in place.",
                            "Metadata, covers, charts, keys and temporary patches will be cleared. Game lists, saves, backups and the active runtime stay in place.")
        case .wineDownloads:
            return model.tr("Cached Wine images, renderer archives and Valve packages will be removed. The installed runtime and your game data stay; future installs or repairs download them again.",
                            "Cached Wine images, renderer archives and Valve packages will be removed. The installed runtime and your game data stay; future installs or repairs download them again.")
        case .staleVersions:
            return model.tr("Unused Wine runtime versions are moved to Trash. The active registered version is kept, and future repairs do not need the old copies.",
                            "Unused Wine runtime versions are moved to Trash. The active registered version is kept, and future repairs do not need the old copies.")
        case .toolBackups:
            return model.tr("Previous Wine tool registrations are moved to Trash after the installed runtime is verified. If verification fails, nothing is removed.",
                            "Previous Wine tool registrations are moved to Trash after the installed runtime is verified. If verification fails, nothing is removed.")
        }
    }

    private func confirmTitle(_ action: CleanupAction) -> String {
        switch action {
        case .appCache: return model.tr("Clear app cache", "Clear app cache")
        case .wineDownloads: return model.tr("Clear Wine downloads", "Clear Wine downloads")
        case .staleVersions: return model.tr("Move to Trash", "Move to Trash")
        case .toolBackups: return model.tr("Move to Trash", "Move to Trash")
        }
    }

    private func completion(_ action: CleanupAction, _ result: StorageCleanupResult) -> String {
        let freed = size(result.releasedBytes)
        switch action {
        case .appCache:
            return model.tr("App cache cleared · \(freed) freed", "App cache cleared · \(freed) freed")
        case .wineDownloads:
            return model.tr("Wine download caches cleared · \(freed) freed", "Wine download caches cleared · \(freed) freed")
        case .staleVersions:
            return "\(result.items) " + model.tr("old runtime version(s) moved to Trash · \(freed) freed",
                                                  "old runtime version(s) moved to Trash · \(freed) freed")
        case .toolBackups:
            return "\(result.items) " + model.tr("old Wine tool backup(s) moved to Trash · \(freed) freed",
                                                  "old Wine tool backup(s) moved to Trash · \(freed) freed")
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func countText(_ item: StorageReport.Item) -> String {
        if let backups = item.backupCount, backups > 0 {
            return "\(backups) " + model.tr("backups", "backups")
        }
        return "\(item.files) " + model.tr("files", "files")
    }

    private func categoryTitle(_ id: StorageReport.CategoryID) -> String {
        switch id {
        case .downloads: return model.tr("Cached downloads", "Cached downloads")
        case .runtimes: return model.tr("Runtime versions", "Runtime versions")
        case .backups: return model.tr("Backups", "Backups")
        case .prefixes: return model.tr("Game prefixes", "Game prefixes")
        }
    }

    private func categorySubtitle(_ id: StorageReport.CategoryID) -> String {
        switch id {
        case .downloads: return model.tr("Downloads and app data that can be fetched again.", "Downloads and app data that can be fetched again.")
        case .runtimes: return model.tr("Installed Wine runtime versions. The active one is protected.", "Installed Wine runtime versions. The active one is protected.")
        case .backups: return model.tr("Recovery data created before changes.", "Recovery data created before changes.")
        case .prefixes: return model.tr("Per-game Windows environments, which may include saves and settings.", "Per-game Windows environments, which may include saves and settings.")
        }
    }

    private func emptyText(_ id: StorageReport.CategoryID) -> String {
        switch id {
        case .downloads: return model.tr("No cached downloads are using space.", "No cached downloads are using space.")
        case .runtimes: return model.tr("No Wine runtime versions are installed.", "No Wine runtime versions are installed.")
        case .backups: return model.tr("No backups are stored.", "No backups are stored.")
        case .prefixes: return model.tr("No game prefixes were found.", "No game prefixes were found.")
        }
    }

    private func categoryIcon(_ id: StorageReport.CategoryID) -> String {
        switch id {
        case .downloads: return "arrow.down.circle"
        case .runtimes: return "cpu"
        case .backups: return "clock.arrow.circlepath"
        case .prefixes: return "shippingbox"
        }
    }

    private func itemIcon(_ kind: StorageReport.ItemKind) -> String {
        switch kind {
        case .appCache, .wineDownloadCache, .valvePackageCache: return "arrow.down.circle"
        case .activeRuntime, .staleRuntime: return "cpu"
        case .wineToolBackups, .kernelBackups, .containerBackups, .saveBackups, .configurationBackups: return "clock.arrow.circlepath"
        case .prefix: return "shippingbox"
        }
    }

    private func itemDetail(_ item: StorageReport.Item) -> String {
        switch item.kind {
        case .appCache:
            return model.tr("Metadata, covers, charts, keys and temporary patches", "Metadata, covers, charts, keys and temporary patches")
        case .wineDownloadCache:
            return model.tr("Runtime image, renderer archives and installer downloads", "Runtime image, renderer archives and installer downloads")
        case .valvePackageCache:
            return model.tr("Pinned Valve packages reused by runtime installers", "Pinned Valve packages reused by runtime installers")
        case .activeRuntime:
            return model.tr("Registered and in use", "Registered and in use")
        case .staleRuntime:
            return model.tr("Not referenced by the active registration", "Not referenced by the active registration")
        case .wineToolBackups:
            return model.tr("Previous Wine tool registrations", "Previous Wine tool registrations")
        case .kernelBackups:
            return model.tr("Restore points for kernel updates", "Restore points for kernel updates")
        case .containerBackups:
            return model.tr("Restore points for game containers", "Restore points for game containers")
        case .saveBackups:
            return model.tr("Snapshots made before removals and save recovery", "Snapshots made before removals and save recovery")
        case .configurationBackups:
            return model.tr("Automatic rollback records for configuration changes", "Automatic rollback records for configuration changes")
        case .prefix:
            return item.detail
        }
    }
}
