import SwiftUI
import AppKit
import MacSteamToolCore

struct FeedbackPanel: View {
    @EnvironmentObject var model: AppModel
    @ViewState<String> private var title = ""
    @ViewState<String> private var steps = ""
    @ViewState<String> private var expected = ""
    @ViewState<String> private var actual = ""
    @ViewState<String> private var preview = ""
    @ViewState<Bool> private var diagnostics = false
    @ViewState<Bool> private var expanded = false
    var body: some View {
        Panel {
            DisclosureGroup(model.tr("Feedback and diagnostics", "Feedback and diagnostics"), isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField(model.tr("Issue title", "Issue title"), text: $title).textFieldStyle(.roundedBorder)
                    TextField(model.tr("Steps to reproduce", "Steps to reproduce"), text: $steps, axis: .vertical).lineLimit(3...6).textFieldStyle(.roundedBorder)
                    TextField(model.tr("Expected result", "Expected result"), text: $expected, axis: .vertical).textFieldStyle(.roundedBorder)
                    TextField(model.tr("Actual result", "Actual result"), text: $actual, axis: .vertical).textFieldStyle(.roundedBorder)
                    Toggle(model.tr("Include environment and 20 recent application events", "Include environment and 20 recent application events"), isOn: $diagnostics)
                    Text(model.tr("Reports are generated locally with common credentials and SteamIDs redacted. Review before sharing. No feedback server is configured.", "Reports are generated locally with common credentials and SteamIDs redacted. Review before sharing. No feedback server is configured.")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(model.tr("Generate preview", "Generate preview")) { generate() }.disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button(model.tr("Export Markdown…", "Export Markdown…")) { export() }.disabled(preview.isEmpty)
                        Button(model.tr("Copy report", "Copy report")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(preview, forType: .string) }.disabled(preview.isEmpty)
                    }
                    if !preview.isEmpty { TextEditor(text: $preview).font(.system(.caption, design: .monospaced)).frame(height: 220) }
                }.padding(.top, 10)
            }
        }
    }
    private func generate() {
        preview = FeedbackReport.make(title: title, steps: steps, expected: expected, actual: actual, includeDiagnostics: diagnostics, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "", runtime: model.runtime, recentEvents: model.eventLog)
    }
    private func export() {
        let p = NSSavePanel(); p.nameFieldStringValue = "MacSteamTool-feedback.md"
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try FileStore.write(Data(preview.utf8), to: url) } catch { model.fail(error) }
    }
}
