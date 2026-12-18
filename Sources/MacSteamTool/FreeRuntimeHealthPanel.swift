import SwiftUI
import AppKit
import MacSteamToolCore

/// Verifies the free Wine runtime component by component and repairs it from verified downloads.
struct FreeRuntimeHealthPanel: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var flow: RuntimePreparationController
    @ViewState<FreeRuntimeHealth?> private var health: FreeRuntimeHealth?
    @ViewState<Bool> private var verifying = false
    @ViewState<Bool> private var showCache = false
    @ViewState<Bool> private var recheck = false
    @ViewState<String> private var copied = ""
    @ViewState<[WineRuntimeRollback]> private var previous: [WineRuntimeRollback] = []
    @ViewState<WineRuntimeRollback?> private var pendingRollback: WineRuntimeRollback?

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    Image(systemName: icon(overallStatus)).foregroundStyle(color(overallStatus))
                    Text(model.tr("Wine runtime health", "Wine runtime health")).font(.headline)
                    Spacer()
                    if verifying { ProgressView().controlSize(.small) }
                    Button(model.tr("Verify", "Verify")) { Task { await verify() } }.disabled(verifying || model.busy)
                }
                if let health {
                    Text(summary(health)).font(.callout).foregroundStyle(.secondary)
                    ForEach(health.runtime) { item in row(item) }
                    if !health.cache.isEmpty {
                        DisclosureGroup(model.tr("Cached downloads", "Cached downloads"), isExpanded: $showCache) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(health.cache) { item in row(item) }
                            }.padding(.top, 4)
                        }.font(.subheadline)
                    }
                    if health.needsRepair {
                        if model.steamRunning {
                            Text(model.tr("Quit Steam before repairing the Wine runtime.", "Quit Steam before repairing the Wine runtime."))
                                .font(.caption).foregroundStyle(Palette.amber)
                        }
                        Button(model.tr("Repair Wine runtime", "Repair Wine runtime")) { repair() }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.busy || model.steamRunning)
                    }
                    if !previous.isEmpty {
                        Divider()
                        previousRuntimes
                    }
                } else {
                    Text(model.tr("Checking runtime files and cached downloads…", "Checking runtime files and cached downloads…"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                installerLog
            }
        }
        .task { await verify() }
        .onChange(of: flow.state) { _, state in
            if state == .ready { Task { await verify() } }
        }
        .onChange(of: model.busy) { wasBusy, busy in
            if wasBusy && !busy && recheck {
                recheck = false
                Task { await verify() }
            }
        }
        .confirmationDialog(model.tr("Roll back Wine runtime?", "Roll back Wine runtime?"),
                            isPresented: Binding(get: { pendingRollback != nil }, set: { if !$0 { pendingRollback = nil } }),
                            titleVisibility: .visible, presenting: pendingRollback) { item in
            Button(model.tr("Roll back to Wine \(item.release)", "Roll back to Wine \(item.release)")) { rollback(item) }
            Button(model.tr("Cancel", "Cancel"), role: .cancel) { pendingRollback = nil }
        } message: { _ in
            Text(model.tr("Steam must be closed. MacSteamTool verifies the saved runtime before switching and keeps the current runtime as a backup.",
                          "Steam must be closed. MacSteamTool verifies the saved runtime before switching and keeps the current runtime as a backup."))
        }
    }

    private var previousRuntimes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.tr("Previous Wine runtimes", "Previous Wine runtimes")).font(.subheadline.bold())
            Text(model.tr("Switch back if an update causes problems. The current runtime and tool registration are kept as a new backup.",
                          "Switch back if an update causes problems. The current runtime and tool registration are kept as a new backup."))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(previous) { item in rollbackRow(item) }
            if model.steamRunning && previous.contains(where: { $0.ready }) {
                Text(model.tr("Quit Steam before switching Wine runtimes.", "Quit Steam before switching Wine runtimes."))
                    .font(.caption).foregroundStyle(Palette.amber)
            }
        }
    }

    private func rollbackRow(_ item: WineRuntimeRollback) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.ready ? "clock.arrow.circlepath" : "exclamationmark.triangle.fill")
                .foregroundStyle(item.ready ? Palette.green : Palette.amber)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Wine \(item.release)").font(.subheadline)
                    Pill(text: item.ready ? model.tr("Verified", "Verified") : model.tr("Damaged", "Damaged"),
                         color: item.ready ? Palette.green : Palette.amber)
                }
                Text(rollbackDetail(item)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Button(model.tr("Roll back", "Roll back")) { pendingRollback = item }
                .disabled(!item.ready || model.busy || model.steamRunning)
        }
    }

    private func rollbackDetail(_ item: WineRuntimeRollback) -> String {
        guard item.ready else {
            return model.tr("Not available", "Not available") + ": " + item.issues.joined(separator: " · ")
        }
        let saved = item.date?.formatted(date: .abbreviated, time: .shortened) ?? model.tr("Saved copy", "Saved copy")
        return "\(saved) · \(item.versionName) · " +
            model.tr("Health verified. The current runtime is kept as a backup.",
                     "Health verified. The current runtime is kept as a backup.")
    }

    private var overallStatus: FreeRuntimeHealth.Status {
        guard let health else { return .missing }
        if verifying && !health.installed { return .missing }
        if !health.installed { return .notInstalled }
        return health.healthy ? .ok : .damaged
    }

    private func summary(_ health: FreeRuntimeHealth) -> String {
        if !health.installed {
            return model.tr("MacSteamTool Wine is not installed. Choose “Use Wine” above to install it.",
                            "MacSteamTool Wine is not installed. Choose “Use Wine” above to install it.")
        }
        if health.healthy {
            if health.missingCache.isEmpty {
                return model.tr("All runtime files and cached downloads are verified.", "All runtime files and cached downloads are verified.")
            }
            return model.tr("Runtime files are healthy. Missing cached downloads are fetched only when needed.",
                            "Runtime files are healthy. Missing cached downloads are fetched only when needed.")
        }
        let issues = health.runtimeProblems.count + health.damagedCache.count
        let suffix = model.tr("problem(s) found. Repair reinstalls the runtime from verified cached downloads.",
                              "problem(s) found. Repair reinstalls the runtime from verified cached downloads.")
        return "\(issues) " + suffix
    }

    private func row(_ item: FreeRuntimeHealth.Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon(item.status)).foregroundStyle(color(item.status))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.subheadline)
                Text(item.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private func icon(_ status: FreeRuntimeHealth.Status) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .damaged: return "exclamationmark.triangle.fill"
        case .missing: return "circle.dashed"
        case .notInstalled: return "minus.circle"
        }
    }

    private func color(_ status: FreeRuntimeHealth.Status) -> Color {
        switch status {
        case .ok: return Palette.green
        case .damaged: return Palette.amber
        case .missing, .notInstalled: return .secondary
        }
    }

    private var installerLog: some View {
        let log = FreeRuntime.installerLogURL(model.paths)
        let exists = FileStore.fm.fileExists(atPath: log.path)
        return VStack(alignment: .leading, spacing: 6) {
            Text(model.tr("Installer log", "Installer log")).font(.subheadline.bold())
            if exists {
                Text(log.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button(model.tr("Copy installer log", "Copy installer log")) { copyLog(log) }
                    Button(model.tr("Show in Finder", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([log]) }
                    if !copied.isEmpty { Text(copied).font(.caption).foregroundStyle(.secondary) }
                }
            } else {
                Text(model.tr("No installer log yet. It is written whenever the Wine runtime is installed or repaired.",
                              "No installer log yet. It is written whenever the Wine runtime is installed or repaired."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func copyLog(_ url: URL) {
        guard let text = try? FileStore.text(url) else {
            copied = model.tr("Could not read the installer log.", "Could not read the installer log.")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = model.tr("Copied to clipboard", "Copied to clipboard")
    }

    private func verify() async {
        guard !verifying else { return }
        verifying = true
        defer { verifying = false }
        let paths = model.paths
        let resources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/FreeRuntime")
        let result = await Task.detached {
            (FreeRuntime.health(paths: paths, resources: resources), FreeRuntime.rollbackCandidates(paths: paths))
        }.value
        health = result.0
        previous = result.1
        if !result.0.damagedCache.isEmpty { showCache = true }
        copied = ""
    }

    private func rollback(_ item: WineRuntimeRollback) {
        let paths = model.paths
        pendingRollback = nil
        recheck = true
        model.run(model.tr("Roll back Wine runtime", "Roll back Wine runtime"), cancellable: false) {
            let runtime = try await Task.detached { try FreeRuntime.rollback(paths: paths, to: item) }.value
            model.log(model.tr("Switched to previous Wine runtime: ", "Switched to previous Wine runtime: ") + runtime.lastPathComponent)
            model.refresh()
        }
    }

    private func repair() {
        let paths = model.paths
        let application = Bundle.main.bundleURL
        let resources = application.appendingPathComponent("Contents/Resources/FreeRuntime")
        let cloudHelper = application.appendingPathComponent("Contents/Helpers/Cloud/cloud_redirect.dylib")
        recheck = true
        model.run(model.tr("Repair MacSteamTool Wine", "Repair MacSteamTool Wine"), cancellable: false) {
            let removed = await Task.detached { FreeRuntime.clearDamagedCache(paths: paths, resources: resources) }.value
            if !removed.isEmpty {
                model.log(model.tr("Removed damaged cached downloads: ", "Removed damaged cached downloads: ") + removed.joined(separator: ", "))
            }
            try await FreeRuntime.install(paths: paths, resources: resources, cloudHelper: cloudHelper, progress: { message in
                await MainActor.run { model.progress = message }
            })
            model.log(model.tr("MacSteamTool Wine repaired", "MacSteamTool Wine repaired"))
            model.refresh()
        }
    }
}
