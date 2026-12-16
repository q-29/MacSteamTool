import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MacSteamToolCore

struct OfflineToolsPage: View {
    @EnvironmentObject var model: AppModel
    @ViewState<[String: PatchLoadCheck]> private var loadChecks = [:]
    @ViewState<Int> private var appID = 0
    @ViewState<URL?> private var customRoot = nil
    @ViewState<PatchPlan?> private var plan = nil
    @ViewState<[PatchReceipt]> private var receipts = []
    @ViewState<PatchReceipt?> private var restoring = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(
                title: model.tr("Offline tools & restore", "Offline tools & restore"),
                subtitle: model.tr(
                    "Offline launch is experimental. The developer hasn’t tested it with a game yet, so your game may still fail to launch offline after you apply the settings.",
                    "Offline launch is experimental. The developer hasn’t tested it with a game yet, so your game may still fail to launch offline after you apply the settings."
                )
            ) { EmptyView() }
            Panel { PatchTargetPanel(appID: $appID, customRoot: $customRoot) }
            OfflineToolsPanel(appID: $appID, gameRoot: gameRoot) { value in plan = value }
            Panel {
                Text(model.tr("Deployment history", "Deployment history")).font(.headline)
                if receipts.isEmpty { Text(model.tr("No patches deployed", "No patches deployed")).foregroundStyle(.secondary) }
                ForEach(receipts) { receipt in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading) { Text("App \(receipt.appID) · \(receipt.source)"); Text(receipt.gameRoot).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                            Spacer(); Text(receipt.date, style: .date).font(.caption)
                            Button(model.tr("Check DLL loading", "Check DLL loading")) { verifyLoading(receipt) }.disabled(receipt.restored || receipt.windowsTarget == nil || model.busy)
                            Button(receipt.restored ? model.tr("Restored", "Restored") : model.tr("Restore", "Restore")) { restoring = receipt }.disabled(receipt.restored || model.busy || model.steamRunning)
                        }
                        if receipt.windowsTarget == nil { Text(model.tr("No Windows runtime identity in this record; preview and redeploy to enable load checks.", "No Windows runtime identity in this record; preview and redeploy to enable load checks.")).font(.caption).foregroundStyle(.secondary) }
                        if let check = loadChecks[receipt.id] {
                            Text(loadTitle(check)).font(.caption.bold())
                            Text(check.detail).font(.caption).foregroundStyle(.secondary)
                            Text(model.tr("Last check (not live): ", "Last check (not live): ") + check.date.formatted(date: .numeric, time: .standard)).font(.caption)
                            if !check.loaded.isEmpty { Text(model.tr("Observed: ", "Observed: ") + check.loaded.joined(separator: ", ")).font(.caption).textSelection(.enabled) }
                            if !check.missing.isEmpty { Text(model.tr("Not observed: ", "Not observed: ") + check.missing.joined(separator: ", ")).font(.caption).textSelection(.enabled) }
                        } else if !receipt.restored && receipt.windowsTarget != nil { Text(model.tr("Deployed; loading not yet verified", "Deployed; loading not yet verified")).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .onAppear { receipts = GamePatches.receipts(paths: model.paths) }
        .sheet(item: $plan) { value in
            VStack(alignment: .leading, spacing: 14) {
                SheetHeader(onClose: { plan = nil }) {
                    Text(model.tr("Patch deployment preview", "Patch deployment preview")).font(.title2.bold())
                }
                Text(value.gameRoot.path).font(.caption).textSelection(.enabled)
                Text(model.tr("\(value.entries.count) files; \(value.entries.filter(\.replacing).count) will be replaced and backed up", "\(value.entries.count) files; \(value.entries.filter(\.replacing).count) will be replaced and backed up"))
                if let target = value.windowsTarget { Text("Windows \(target.architecture.rawValue) · \(target.kind.rawValue)\n" + target.executable + "\n" + target.prefix).font(.caption).textSelection(.enabled) }
                if let registry = value.registry { Text(model.tr("Also back up and update Wine registry: ", "Also back up and update Wine registry: ") + registry.url.path).font(.caption).foregroundStyle(.orange) }
                ScrollView { VStack(alignment: .leading) { ForEach(value.entries) { entry in HStack { Text(entry.replacing ? model.tr("Replace", "Replace") : model.tr("Add", "Add")).foregroundStyle(entry.replacing ? .orange : .green).frame(width: 65); Text(entry.relative).font(.system(size: 11, design: .monospaced)); Spacer(); Text(ByteCountFormatter.string(fromByteCount: Int64(entry.data.count), countStyle: .file)).font(.caption) } } } }.frame(height: 320)
                HStack { Spacer(); Button(model.tr("Cancel", "Cancel")) { plan = nil }; Button(model.tr("Back up & deploy", "Back up & deploy")) { install(value) }.buttonStyle(.borderedProminent).disabled(model.busy || model.steamRunning) }
                if model.steamRunning { Text(model.tr("Quit Steam first", "Quit Steam first")).foregroundStyle(.orange).font(.caption) }
            }.padding(25).frame(width: 760)
        }
        .confirmationDialog(model.tr("Restore all changes from this patch?", "Restore all changes from this patch?"), isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            Button(model.tr("Verify & restore", "Verify & restore")) { if let receipt = restoring { restore(receipt) }; restoring = nil }
        }
    }
    private var gameRoot: URL? { customRoot ?? model.games.first(where: { $0.id == appID })?.installed?.folder }
    private func verifyLoading(_ receipt: PatchReceipt) {
        loadChecks.removeValue(forKey: receipt.id)
        model.run(model.tr("Read Windows game modules", "Read Windows game modules")) {
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Helpers/PatchProbe/PatchProbe.exe")
            loadChecks[receipt.id] = try await PatchLoadVerification.check(receipt, paths: model.paths, helper: helper)
        }
    }
    private func loadTitle(_ check: PatchLoadCheck) -> String {
        switch check.state {
        case .loaded: model.tr("All patch DLLs observed; multiplayer unverified", "All patch DLLs observed; multiplayer unverified")
        case .partial: model.tr("Some patch DLLs observed", "Some patch DLLs observed")
        case .notLoaded: model.tr("Game running; patch DLLs not observed", "Game running; patch DLLs not observed")
        case .notRunning: model.tr("Selected game process not observed", "Selected game process not observed")
        case .inconclusive: model.tr("Cannot uniquely verify loading", "Cannot uniquely verify loading")
        }
    }
    private func checkStopped(_ root: String) async throws {
        guard !model.steamRunning else { throw AppFailure("Quit Steam first") }
        let (_, output) = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/ps"), ["-axo", "command="])
        let runners = model.paths.notProton.appendingPathComponent("runners").path + "/"
        guard !output.components(separatedBy: .newlines).contains(where: { $0.contains(runners) && $0.lowercased().contains("wine") }) else { throw AppFailure("NotProton Wine tools are still running; close them and retry") }
        guard !output.components(separatedBy: .newlines).contains(where: { $0.contains(root + "/") && $0.lowercased().contains(".exe") }) else { throw AppFailure("Game is still running; close it and retry") }
    }
    private func install(_ value: PatchPlan) {
        plan = nil
        model.run(model.tr("Back up and deploy patch", "Back up and deploy patch")) { try await checkStopped(value.gameRoot.path)
            if let target = value.windowsTarget { try await PatchLoadVerification.assertStopped(target: target, appID: value.appID, paths: model.paths) }
            let p = model.paths; _ = try await Task.detached { try GamePatches.install(value, paths: p) }.value; receipts = GamePatches.receipts(paths: p) }
    }
    private func restore(_ receipt: PatchReceipt) {
        model.run(model.tr("Verify and restore patch", "Verify and restore patch")) { try await checkStopped(receipt.gameRoot)
            if let target = receipt.windowsTarget { try await PatchLoadVerification.assertStopped(target: target, appID: receipt.appID, paths: model.paths) }
            let p = model.paths; try await Task.detached { try GamePatches.restore(receipt, paths: p) }.value; loadChecks.removeValue(forKey: receipt.id); receipts = GamePatches.receipts(paths: p) }
    }
}
