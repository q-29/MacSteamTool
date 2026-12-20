import SwiftUI
import MacSteamToolCore

struct BulkContentKeyRepairSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ViewState<LibraryContentBulkPreview?> private var preview: LibraryContentBulkPreview?
    @ViewState<LibraryContentBulkResult?> private var result: LibraryContentBulkResult?
    @ViewState<String> private var errorText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetHeader(canClose: !model.busy, onClose: { if !model.busy { dismiss() } }) {
                Image(systemName: "key.horizontal.fill").font(.title2).foregroundStyle(Palette.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.tr("Repair game content keys", "Repair game content keys")).font(.title2.bold())
                    Text(model.tr("Review all enabled games before anything is written", "Review all enabled games before anything is written"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let preview, result == nil {
                    Pill(text: "\(preview.ready.count) " + model.tr("repairable", "repairable"),
                         color: preview.ready.isEmpty ? Palette.green : Palette.accent)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !errorText.isEmpty { errorPanel }
                    if let result { resultContent(result) }
                    else if let preview { previewContent(preview) }
                    else {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text(model.tr("Checking enabled games against cached metadata and keys…", "Checking enabled games against cached metadata and keys…"))
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 90)
                    }
                }
            }
            Divider()
            footer
        }
        .padding(28)
        .frame(width: 780, height: 680)
        .onAppear {
            if preview == nil && result == nil && errorText.isEmpty { loadPreview() }
        }
    }

    private var errorPanel: some View {
        Panel(padding: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber)
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.tr("Could not repair content keys", "Could not repair content keys")).font(.subheadline.bold())
                    Text(errorText).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if preview == nil && !model.busy {
                        Button(model.tr("Retry preview", "Retry preview")) { loadPreview() }
                    }
                }
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func previewContent(_ preview: LibraryContentBulkPreview) -> some View {
        if preview.items.isEmpty {
            Panel {
                EmptyMessage(icon: "key.horizontal",
                             title: model.tr("No enabled managed games", "No enabled managed games"),
                             detail: model.tr("Enable at least one managed game in your library before scanning for missing content keys.", "Enable at least one managed game in your library before scanning for missing content keys."))
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    summaryCard(model.tr("Repairable", "Repairable"), count: preview.ready.count, icon: "key.horizontal", color: Palette.accent)
                    summaryCard(model.tr("Up to date", "Up to date"), count: preview.current.count, icon: "checkmark.circle", color: Palette.green)
                    summaryCard(model.tr("Skipped", "Skipped"), count: preview.skipped.count, icon: "exclamationmark.triangle", color: Palette.amber)
                }
                if preview.ready.isEmpty {
                    Label(model.tr("No safe repairs found. Review skipped games below; nothing will be written.", "No safe repairs found. Review skipped games below; nothing will be written."), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !preview.ready.isEmpty {
                    sectionTitle(model.tr("Ready to repair", "Ready to repair"), count: preview.ready.count)
                    ForEach(preview.ready) { item in itemRow(item) }
                }
                if !preview.current.isEmpty {
                    sectionTitle(model.tr("Already up to date", "Already up to date"), count: preview.current.count)
                    ForEach(preview.current) { item in itemRow(item) }
                }
                if !preview.skipped.isEmpty {
                    sectionTitle(model.tr("Skipped", "Skipped"), count: preview.skipped.count)
                    ForEach(preview.skipped) { item in itemRow(item) }
                }
            }
        }
    }

    private func resultContent(_ result: LibraryContentBulkResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Panel {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: result.backup == nil ? "checkmark.circle.fill" : "checkmark.seal.fill")
                        .font(.title3).foregroundStyle(Palette.green)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(resultTitle(result)).font(.headline)
                        if let backup = result.backup {
                            Text(model.tr("One backup was created for all changed files: ", "One backup was created for all changed files: ") + backup.id)
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            Text(model.tr("Exit games, restart Steam, then retry downloads. Skipped games were left unchanged.", "Exit games, restart Steam, then retry downloads. Skipped games were left unchanged."))
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text(model.tr("No safe repairs were needed. No library files were changed.", "No safe repairs were needed. No library files were changed."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
            }
            if !result.repaired.isEmpty {
                sectionTitle(model.tr("Repaired", "Repaired"), count: result.repaired.count)
                ForEach(result.repaired) { item in
                    Panel(padding: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.green).frame(width: 18)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(item.name).font(.system(size: 13, weight: .semibold))
                                    Text("AppID \(item.appID)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Text(model.tr("Added keys for depot ", "Added keys for depot ") + item.addedDepotIDs.map(String.init).joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
            }
            HStack(spacing: 14) {
                Label("\(result.currentCount) " + model.tr("already up to date", "already up to date"), systemImage: "checkmark.circle")
                Label("\(result.skipped.count) " + model.tr("skipped", "skipped"), systemImage: "exclamationmark.triangle")
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func resultTitle(_ result: LibraryContentBulkResult) -> String {
        guard result.backup != nil else { return model.tr("No changes needed", "No changes needed") }
        let count = result.repaired.count
        return count == 1 ? model.tr("Repaired 1 game", "Repaired 1 game") : model.tr("Repaired \(count) games", "Repaired \(count) games")
    }

    private var footer: some View {
        HStack {
            Button(model.tr("Close", "Close")) { dismiss() }
                .disabled(model.busy)
                .keyboardShortcut(.cancelAction)
            if preview != nil && result == nil {
                Button(model.tr("Check again", "Check again")) { loadPreview() }
                    .disabled(model.busy)
            }
            Spacer()
            if let preview, result == nil {
                Button(repairButtonTitle(preview)) { apply(preview) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || preview.ready.isEmpty || !errorText.isEmpty)
                    .keyboardShortcut(.defaultAction)
            } else if result != nil {
                Button(model.tr("Done", "Done")) { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func repairButtonTitle(_ preview: LibraryContentBulkPreview) -> String {
        let count = preview.ready.count
        return count == 1 ? model.tr("Repair 1 game", "Repair 1 game") : model.tr("Repair \(count) games", "Repair \(count) games")
    }

    private func summaryCard(_ title: String, count: Int, icon: String, color: Color) -> some View {
        Panel(padding: 14) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(count)").font(.system(size: 22, weight: .semibold, design: .rounded))
                    Text(title).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.headline)
            Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func itemRow(_ item: LibraryContentBulkItem) -> some View {
        let color: Color
        let icon: String
        let badge: String
        switch item.status {
        case .ready:
            color = Palette.accent
            icon = "key.horizontal"
            badge = model.tr("Repair", "Repair")
        case .current:
            color = Palette.green
            icon = "checkmark.circle"
            badge = model.tr("Up to date", "Up to date")
        case .skipped:
            color = Palette.amber
            icon = "exclamationmark.triangle"
            badge = model.tr("Skipped", "Skipped")
        }
        return Panel(padding: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon).foregroundStyle(color).frame(width: 18)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(item.name).font(.system(size: 13, weight: .semibold))
                        Text("AppID \(item.appID)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    if item.status == .ready {
                        Text(model.tr("Adds keys for depot ", "Adds keys for depot ") + item.missingDepotIDs.map(String.init).joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    } else if item.status == .current {
                        Text(model.tr("Required keys are already present", "Required keys are already present"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else if !item.reason.isEmpty {
                        Text(item.reason).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if !item.scope.isEmpty {
                        Text(item.scope).font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 8)
                Pill(text: badge, color: color)
            }
        }
    }

    private func loadPreview() {
        guard !model.busy else {
            errorText = model.tr("Another operation is in progress. Wait for it to finish, then retry.", "Another operation is in progress. Wait for it to finish, then retry.")
            return
        }
        errorText = ""
        result = nil
        preview = nil
        model.run(model.tr("Check game content keys", "Check game content keys"), logCompletion: false, onFailure: { error in
            errorText = error.localizedDescription
        }) {
            preview = try await model.previewLibraryContentRepair()
        }
    }

    private func apply(_ preview: LibraryContentBulkPreview) {
        guard !model.busy else { return }
        errorText = ""
        model.run(model.tr("Repair game content keys", "Repair game content keys"), onFailure: { error in
            errorText = error.localizedDescription
        }) {
            let applied = try LibraryContentBulkRepair.apply(preview, paths: model.paths)
            result = applied
            if applied.backup != nil { model.needsRestart = true }
            model.refresh()
        }
    }
}
