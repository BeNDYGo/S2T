import Foundation
import XCTest
@testable import S2TCore

final class ModelUpdateTests: XCTestCase {
    @MainActor
    func testVersionReplacementAndRollback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ModelManager(modelsDirectory: root, logs: AppLogStore())
        let pack = try XCTUnwrap(ModelCatalog.pack(for: ModelCatalog.defaultModelID))
        let stage = root.appendingPathComponent("stage")
        for name in ["first", "second"] {
            try Data(name.utf8).write(to: stage)
            try ModelRelease(sha256: name, date: Date(), revision: "test", size: 42).mark(stage)
            try manager.installStaged(stage, pack: pack)
        }
        XCTAssertEqual(manager.installedModels.first?.release?.sha256, "second")
        XCTAssertTrue(manager.installedModels.first?.hasBackup == true)
        let reopened = ModelManager(modelsDirectory: root, logs: AppLogStore())
        XCTAssertTrue(reopened.rollback(pack.id))
        XCTAssertEqual(reopened.installedModels.first?.release?.sha256, "first")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(reopened.modelURL(for: pack.id))), Data("first".utf8))
        XCTAssertFalse(reopened.canRollback(pack.id))
    }

    func testWeeklyCheckAndArchiveIntegrity() throws {
        XCTAssertTrue(ModelIndex().due)
        XCTAssertFalse(ModelIndex(checked: Date()).due)
        XCTAssertTrue(ModelIndex(checked: Date(timeIntervalSinceNow: -8 * 86400)).due)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("test".utf8).write(to: root)
        let invalid = ModelRelease(sha256: "incorrect", date: Date(), revision: "test", size: 4)
        XCTAssertThrowsError(try invalid.unpack(root, to: root.appendingPathExtension("stage")))
    }

    @MainActor
    func testOfficialCatalogWhenRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["S2T_TEST_OFFICIAL_ARCHIVE"] else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ModelManager(modelsDirectory: root, logs: AppLogStore())
        let file = root.appendingPathComponent("en-ru-uk.tzf")
        let archive = URL(fileURLWithPath: path)
        try ModelManager.decompressGzip(from: archive, to: file)
        manager.refreshInstalledModels()
        await manager.checkUpdates()
        XCTAssertNil(manager.lastError)
        let release = try XCTUnwrap(manager.installedModels.first?.release)
        XCTAssertEqual(manager.index.releases.count, ModelCatalog.allPacks.count)
        XCTAssertEqual(manager.index.releases["en-ru-uk"]?.sha256, release.sha256)
        let stage = root.appendingPathComponent("stage")
        try release.unpack(archive, to: stage)
        XCTAssertEqual(ModelRelease.read(stage), release)
    }
}
