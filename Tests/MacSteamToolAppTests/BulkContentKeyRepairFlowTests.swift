import Foundation
import Testing
@testable import MacSteamTool
@testable import MacSteamToolCore

@Suite @MainActor struct BulkContentKeyRepairFlowTests {
    func fixtureInfo(id: Int, depot: Int) -> AppInfo {
        AppInfo(id: id, dictionary: [
            "common": ["name": "Bulk Fixture", "oslist": "macos"],
            "depots": [
                String(depot): ["config": ["oslist": "macos"], "manifests": ["public": ["gid": "\(id)\(depot)"]]],
                "branches": ["public": ["buildid": "1"]]
            ],
            "extended": ["listofdlc": ""]
        ])
    }

    @Test func previewUsesCachedKeysAndAppliesWithBackup() async throws {
        let root = FileStore.fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("BulkContent-\(UUID().uuidString)")
        defer { try? FileStore.fm.removeItem(at: root) }
        try FileStore.mkdir(root)
        let model = AppModel(fixtureHome: root)
        let paths = model.paths
        let appKey = String(repeating: "ab", count: 32)
        let macKey = String(repeating: "ef", count: 32)
        let config = "HideWhatsNew: no\n\nApps:\n  - 9201  # Bulk Fixture\n\nDepotKeys:\n  9201:\n    9201: \(appKey)\n"
        try FileStore.write(Data(config.utf8), to: paths.config)
        let info = fixtureInfo(id: 9201, depot: 9202)
        model.libraryInfoFetch = { id in
            guard id == info.id else { throw AppFailure("Unexpected metadata request") }
            return info
        }
        var keyRefreshes: [Bool] = []
        model.libraryKeyFetch = { refresh in
            keyRefreshes.append(refresh)
            return [9202: macKey]
        }

        var progress: [String] = []
        let preview = try await model.previewLibraryContentRepair { message in progress.append(message) }
        #expect(keyRefreshes == [false])
        #expect(preview.ready.map(\.appID) == [9201])
        #expect(preview.ready.first?.missingDepotIDs == [9202])
        #expect(progress.contains { $0.contains("Bulk Fixture") })

        let result = try LibraryContentBulkRepair.apply(preview, paths: paths)
        #expect(result.repaired.map(\.appID) == [9201])
        #expect(result.backup != nil)
        let parsed = try MacSteamConfig.parse(FileStore.text(paths.config))
        #expect(parsed.keys[9201] == [9201: appKey, 9202: macKey])
    }

    @Test func previewSurvivesUnavailableKeyCache() async throws {
        let root = FileStore.fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("BulkContent-\(UUID().uuidString)")
        defer { try? FileStore.fm.removeItem(at: root) }
        try FileStore.mkdir(root)
        let model = AppModel(fixtureHome: root)
        let paths = model.paths
        let config = "HideWhatsNew: no\n\nApps:\n  - 9301  # Bulk Fixture\n\nDepotKeys:\n  9301:\n    9301: \(String(repeating: "ab", count: 32))\n"
        try FileStore.write(Data(config.utf8), to: paths.config)
        let info = fixtureInfo(id: 9301, depot: 9302)
        model.libraryInfoFetch = { _ in info }
        model.libraryKeyFetch = { _ in throw AppFailure("No key cache") }

        let preview = try await model.previewLibraryContentRepair()
        #expect(preview.ready.isEmpty)
        #expect(preview.skipped.map(\.appID) == [9301])
        #expect(preview.skipped.first?.reason.contains("unavailable") == true)
    }
}
