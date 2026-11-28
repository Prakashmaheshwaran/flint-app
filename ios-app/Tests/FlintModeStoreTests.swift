import Foundation
import XCTest
@testable import FlintCore

final class FlintModeStoreTests: XCTestCase {

    private var tempDirectories: [URL] = []

    override func tearDown() {
        for url in tempDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintModeStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    private final class LockedBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ newValue: T) { lock.lock(); value = newValue; lock.unlock() }
        func withValue<R>(_ body: (inout T) throws -> R) rethrows -> R {
            lock.lock(); defer { lock.unlock() }
            return try body(&value)
        }
    }

    private func makeStore(
        directory: URL? = nil,
        fileName: String = FlintModeStore.fileName,
        fileSystem: FlintModeStoreFileSystem? = nil
    ) throws -> FlintModeStore {
        let dir = try directory ?? makeTempDirectory()
        let fileURL = dir.appendingPathComponent(fileName, isDirectory: false)
        return FlintModeStore(fileURL: fileURL, fileSystem: fileSystem)
    }

    private func makeFileSystem(
        fileManager: FileManager = .default,
        writeData: (@Sendable (Data, URL) throws -> Void)? = nil,
        syncFile: (@Sendable (URL) throws -> Void)? = nil,
        replaceItem: (@Sendable (URL, URL) throws -> Void)? = nil,
        moveItem: (@Sendable (URL, URL) throws -> Void)? = nil,
        syncDirectory: (@Sendable (URL) throws -> Void)? = nil,
        removeItem: (@Sendable (URL) throws -> Void)? = nil
    ) -> FlintModeStoreFileSystem {
        let live = FlintModeStoreFileSystem.live(fileManager: fileManager)
        return FlintModeStoreFileSystem(
            writeData: writeData ?? live.writeData,
            syncFile: syncFile ?? live.syncFile,
            replaceItem: replaceItem ?? live.replaceItem,
            moveItem: moveItem ?? live.moveItem,
            syncDirectory: syncDirectory ?? live.syncDirectory,
            removeItem: removeItem ?? live.removeItem
        )
    }

    private func sampleCustomMode(
        id: String = "mode.custom.12345678-1234-1234-1234-1234567890ab",
        name: String = "Custom",
        durationMinutes: Int = 60,
        appGroupId: String? = "group-1",
        breakLevel: BreakLevel = .harder,
        templateId: String? = "study",
        createdAtMs: Int64 = 100,
        updatedAtMs: Int64 = 200,
        schemaVersion: Int = FlintMode.schemaVersionCurrent
    ) -> FlintMode {
        FlintMode(
            id: id,
            name: name,
            durationMinutes: durationMinutes,
            appGroupId: appGroupId,
            breakLevel: breakLevel,
            kind: .custom,
            templateId: templateId,
            createdAtMs: createdAtMs,
            updatedAtMs: updatedAtMs,
            schemaVersion: schemaVersion
        )
    }

    private func sampleBuiltInMode(appGroupId: String? = nil) -> FlintMode {
        var mode = FlintMode.makeBuiltIn(from: FlintMode.builtInTemplates[0], nowMs: 10)
        mode.appGroupId = appGroupId
        mode.updatedAtMs = 20
        return mode
    }

    func testValidEnvelopeRoundTripPreservesAllModeFields() throws {
        let store = try makeStore()
        let configured = sampleCustomMode()
        let unconfigured = sampleBuiltInMode(appGroupId: nil)
        let document = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1234, modes: [configured, unconfigured])

        try store.writeDocument(document)
        let loaded = try store.loadDocument()

        XCTAssertEqual(loaded, document)
        XCTAssertEqual(loaded?.modes.count, 2)
        XCTAssertEqual(loaded?.modes[0], configured)
        XCTAssertEqual(loaded?.modes[1], unconfigured)
        XCTAssertEqual(store.loadState(), .ready([configured, unconfigured]))
    }

    func testMissingFileIsDistinguishedFromValidEmptyDocument() throws {
        let dir = try makeTempDirectory()
        let store = try makeStore(directory: dir)

        XCTAssertEqual(store.loadState(), .missing)
        XCTAssertNil(try store.loadDocument())

        let empty = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [])
        try store.writeDocument(empty)

        XCTAssertEqual(store.loadState(), .ready([]))
        XCTAssertEqual(try store.loadDocument(), empty)
    }

    func testZeroByteFileIsCorrupt() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        try Data().write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)

        XCTAssertEqual(store.loadState(), .corrupt)
        XCTAssertThrowsError(try store.loadDocument()) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .corrupt)
        }
    }

    func testInvalidJSONIsCorrupt() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        try Data("{not json".utf8).write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)

        XCTAssertEqual(store.loadState(), .corrupt)
        XCTAssertThrowsError(try store.loadDocument()) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .corrupt)
        }
    }

    func testMissingRequiredFieldsAreCorrupt() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let missingModes = Data(#"{"schemaVersion":1,"updatedAtMs":1}"#.utf8)
        try missingModes.write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)

        XCTAssertEqual(store.loadState(), .corrupt)
        XCTAssertThrowsError(try store.loadDocument()) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .corrupt)
        }
    }

    func testUnknownEnvelopeSchemaVersionIsUnsupported() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let mode = sampleCustomMode()
        for version in [0, 2, -1] {
            let data = try JSONEncoder().encode(FlintModeDocument(schemaVersion: version, updatedAtMs: 1, modes: [mode]))
            try data.write(to: fileURL)
            let store = FlintModeStore(fileURL: fileURL)
            XCTAssertThrowsError(try store.decodeDocument(from: data)) { error in
                XCTAssertEqual(error as? FlintModeStoreError, .unsupportedSchema)
            }
            XCTAssertEqual(store.loadState(), .unsupportedSchema)
        }
    }

    func testUnsupportedRecordSchemaVersionIsUnsupported() throws {
        let store = try makeStore()
        let badMode = sampleCustomMode(schemaVersion: 2)
        let document = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [badMode])

        XCTAssertThrowsError(try store.encodeDocument(document)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .unsupportedSchema)
        }

        let raw: [String: Any] = [
            "schemaVersion": 1,
            "updatedAtMs": 1,
            "modes": [[
                "id": badMode.id,
                "name": badMode.name,
                "durationMinutes": badMode.durationMinutes,
                "appGroupId": badMode.appGroupId as Any,
                "breakLevel": badMode.breakLevel.rawValue,
                "kind": badMode.kind.rawValue,
                "templateId": badMode.templateId as Any,
                "createdAtMs": badMode.createdAtMs,
                "updatedAtMs": badMode.updatedAtMs,
                "schemaVersion": 2,
            ]],
        ]
        let data = try JSONSerialization.data(withJSONObject: raw)
        XCTAssertThrowsError(try store.decodeDocument(from: data)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .unsupportedSchema)
        }

        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        try data.write(to: fileURL)
        XCTAssertEqual(FlintModeStore(fileURL: fileURL).loadState(), .unsupportedSchema)
    }

    func testDuplicateModeIdsFailEntireDocument() throws {
        let store = try makeStore()
        let mode = sampleCustomMode()
        let document = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [mode, mode])

        XCTAssertThrowsError(try store.encodeDocument(document)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .corrupt)
        }
    }

    func testMalformedModeRecordsFailEntireDocument() throws {
        let store = try makeStore()
        let bad = sampleCustomMode(name: "", appGroupId: "   ")

        XCTAssertThrowsError(try store.validateDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [bad]))) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .validationFailed)
        }

        let raw: [String: Any] = [
            "schemaVersion": 1,
            "updatedAtMs": 1,
            "modes": [[
                "id": bad.id,
                "name": "",
                "durationMinutes": bad.durationMinutes,
                "appGroupId": "   ",
                "breakLevel": bad.breakLevel.rawValue,
                "kind": bad.kind.rawValue,
                "templateId": bad.templateId as Any,
                "createdAtMs": bad.createdAtMs,
                "updatedAtMs": bad.updatedAtMs,
                "schemaVersion": bad.schemaVersion,
            ]],
        ]
        let data = try JSONSerialization.data(withJSONObject: raw)
        XCTAssertThrowsError(try store.decodeDocument(from: data)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .validationFailed)
        }
    }

    func testAppGroupContainerUnavailable() throws {
        let store = FlintModeStore(fileURL: nil)
        XCTAssertEqual(store.loadState(), .unavailable)
        XCTAssertThrowsError(try store.loadDocument()) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .unavailable)
        }
        XCTAssertThrowsError(try store.writeDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: []))) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .unavailable)
        }
    }

    func testDecodingFailureDoesNotOverwriteOrRepairCorruptFile() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let corruptBytes = Data("not-json".utf8)
        try corruptBytes.write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)

        XCTAssertEqual(store.loadState(), .corrupt)
        XCTAssertThrowsError(try store.loadDocument())
        XCTAssertEqual(try Data(contentsOf: fileURL), corruptBytes)
    }

    func testValidationOrEncodingFailureBeforeMutationDoesNotCreateOrChangeFile() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let store = FlintModeStore(fileURL: fileURL)
        let invalid = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [sampleCustomMode(name: "")])

        XCTAssertThrowsError(try store.writeDocument(invalid)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .validationFailed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        let valid = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [sampleCustomMode()])
        try store.writeDocument(valid)
        let original = try Data(contentsOf: fileURL)
        XCTAssertThrowsError(try store.writeDocument(invalid))
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
    }

    func testLoadStateMapsValidationFailedToCorrupt() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let raw: [String: Any] = [
            "schemaVersion": 1,
            "updatedAtMs": 1,
            "modes": [[
                "id": "mode.custom.12345678-1234-1234-1234-1234567890ab",
                "name": "",
                "durationMinutes": 60,
                "appGroupId": "group-1",
                "breakLevel": "easy",
                "kind": "custom",
                "templateId": NSNull(),
                "createdAtMs": 1,
                "updatedAtMs": 1,
                "schemaVersion": 1,
            ]],
        ]
        try JSONSerialization.data(withJSONObject: raw).write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)
        XCTAssertEqual(store.loadState(), .corrupt)
        XCTAssertThrowsError(try store.loadDocument()) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .validationFailed)
        }
    }

    func testMissingFileReadRaceMapsToMissing() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent("missing.json")
        let store = FlintModeStore(fileURL: fileURL)
        XCTAssertEqual(store.loadState(), .missing)
        XCTAssertNil(try store.loadDocument())
    }

    func testStaleTempFilesAreCleanedDuringWrite() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let stale = dir.appendingPathComponent(".tmp-stale.json")
        try Data("stale".utf8).write(to: stale)
        let store = FlintModeStore(fileURL: fileURL)
        try store.writeDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testTwoIndependentStoresSameFileShareSerializationBoundary() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let storeA = FlintModeStore(fileURL: fileURL)
        let storeB = FlintModeStore(fileURL: fileURL)
        XCTAssertTrue(FlintModeStore.sharedLock(for: fileURL) === FlintModeStore.sharedLock(for: fileURL))
        XCTAssertTrue(storeA !== storeB)
    }

    func testConcurrentReadModifyWriteAcrossTwoStoresHasNoLostUpdates() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let initial = FlintModeDocument(schemaVersion: 1, updatedAtMs: 0, modes: [])
        try FlintModeStore(fileURL: fileURL).writeDocument(initial)

        let iterations = 20
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "flint.mode-store.concurrent", attributes: .concurrent)
        let errors = LockedBox<[Error]>([])

        for i in 0..<iterations {
            group.enter()
            queue.async {
                do {
                    let store = FlintModeStore(fileURL: fileURL)
                    let id = String(format: "mode.custom.00000000-0000-0000-0000-%012d", i)
                    let mode = FlintMode(
                        id: id, name: "M\(i)", durationMinutes: 60, appGroupId: "group-\(i)",
                        breakLevel: .easy, kind: .custom, templateId: nil,
                        createdAtMs: Int64(i), updatedAtMs: Int64(i), schemaVersion: 1
                    )
                    // Test-only RMW through the same shared lock boundary as E.1B.3 will use.
                    try store.withSerializedFileOperation {
                        let existing = try store.loadDocumentLocked()?.modes ?? []
                        var next = existing
                        next.append(mode)
                        try store.writeDocumentLocked(FlintModeDocument(schemaVersion: 1, updatedAtMs: Int64(i + 1), modes: next))
                    }
                } catch {
                    errors.withValue { $0.append(error) }
                }
                group.leave()
            }
        }
        group.wait()

        let collectedErrors = errors.get()
        XCTAssertTrue(collectedErrors.isEmpty, "errors: \(collectedErrors)")
        let final = try FlintModeStore(fileURL: fileURL).loadDocument()
        XCTAssertEqual(final?.modes.count, iterations)
    }

    func testInjectedWriteOperationFailureSimulatedPreservesOriginalAndCleansTemp() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let initial = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [sampleCustomMode()])
        try FlintModeStore(fileURL: fileURL).writeDocument(initial)
        let original = try Data(contentsOf: fileURL)

        enum Injected: Error { case writeFailed }
        let fs = makeFileSystem(writeData: { _, _ in throw Injected.writeFailed })
        let store = FlintModeStore(fileURL: fileURL, fileSystem: fs)
        XCTAssertThrowsError(try store.writeDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 2, modes: []))) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
        let leftovers = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertTrue(leftovers.filter { $0.lastPathComponent.hasPrefix(".tmp-") }.isEmpty)
    }

    func testInjectedSyncFileOperationFailureSimulatedPreservesOriginalAndCleansTemp() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let initial = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [sampleCustomMode()])
        try FlintModeStore(fileURL: fileURL).writeDocument(initial)
        let original = try Data(contentsOf: fileURL)

        enum Injected: Error { case syncFailed }
        let fs = makeFileSystem(syncFile: { _ in throw Injected.syncFailed })
        let store = FlintModeStore(fileURL: fileURL, fileSystem: fs)
        XCTAssertThrowsError(try store.writeDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 2, modes: []))) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
        let leftovers = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertTrue(leftovers.filter { $0.lastPathComponent.hasPrefix(".tmp-") }.isEmpty)
    }

    func testInjectedReplaceOperationFailureSimulatedPreservesExistingTargetBytes() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let initial = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [sampleCustomMode()])
        try FlintModeStore(fileURL: fileURL).writeDocument(initial)
        let original = try Data(contentsOf: fileURL)

        enum Injected: Error { case replaceFailed }
        let fs = makeFileSystem(replaceItem: { _, _ in throw Injected.replaceFailed })
        let store = FlintModeStore(fileURL: fileURL, fileSystem: fs)
        XCTAssertThrowsError(try store.writeDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 2, modes: [sampleCustomMode(name: "Updated")])) ) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
        let leftovers = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertTrue(leftovers.filter { $0.lastPathComponent.hasPrefix(".tmp-") }.isEmpty)
    }

    func testInjectedFirstMoveOperationFailureSimulatedLeavesNoTargetAndCleansTemp() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        enum Injected: Error { case moveFailed }
        let fs = makeFileSystem(moveItem: { _, _ in throw Injected.moveFailed })
        let store = FlintModeStore(fileURL: fileURL, fileSystem: fs)
        XCTAssertThrowsError(try store.writeDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: []))) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        let leftovers = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertTrue(leftovers.filter { $0.lastPathComponent.hasPrefix(".tmp-") }.isEmpty)
    }

    func testInjectedDirectorySyncFailureAfterReplacementReportsDurabilityFailure() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let initial = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [sampleCustomMode()])
        try FlintModeStore(fileURL: fileURL).writeDocument(initial)

        enum Injected: Error { case dirSyncFailed }
        let live = FlintModeStoreFileSystem.live()
        let replaced = LockedBox(false)
        let fs = makeFileSystem(
            replaceItem: { destination, temp in
                try live.replaceItem(destination, temp)
                replaced.set(true)
            },
            syncDirectory: { _ in throw Injected.dirSyncFailed }
        )
        let store = FlintModeStore(fileURL: fileURL, fileSystem: fs)
        let updated = FlintModeDocument(schemaVersion: 1, updatedAtMs: 2, modes: [sampleCustomMode(name: "Updated")])
        XCTAssertThrowsError(try store.writeDocument(updated)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertTrue(replaced.get())
        // Post-commit durability failure: replacement succeeded, directory fsync failed. New document may be visible; rollback is not promised.
        XCTAssertEqual(try FlintModeStore(fileURL: fileURL).loadDocument(), updated)
    }

    func testInjectedTempRemovalFailureDoesNotMaskPrimaryWriteFailure() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        enum Injected: Error { case writeFailed, removeFailed }
        let fs = makeFileSystem(
            writeData: { _, _ in throw Injected.writeFailed },
            removeItem: { _ in throw Injected.removeFailed }
        )
        let store = FlintModeStore(fileURL: fileURL, fileSystem: fs)
        XCTAssertThrowsError(try store.writeDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: []))) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        // Primary write failure is reported; temp-removal failure is best-effort and must not mask it.
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        // Injected writeData threw before creating a temp file, so no temp leftovers are expected.
        let leftovers = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertTrue(leftovers.filter { $0.lastPathComponent.hasPrefix(".tmp-") }.isEmpty)
    }

    // MARK: - CRUD

    func testUpsertOnMissingStorageThrowsMissingAndLeavesFileAbsent() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let store = FlintModeStore(fileURL: fileURL)
        XCTAssertThrowsError(try store.upsert(sampleCustomMode())) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .missing)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(store.loadState(), .missing)
    }

    func testCreateAndReadCustomModeAfterSeeding() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let mode = sampleCustomMode()
        try store.upsert(mode)
        XCTAssertEqual(try store.get(id: mode.id), mode)
        XCTAssertTrue(try store.load().contains(mode))
        XCTAssertEqual(try store.load().count, 7)
    }

    func testUpdateCustomMode() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let mode = sampleCustomMode()
        try store.upsert(mode)
        var updated = mode
        updated.name = "Updated"
        updated.durationMinutes = 90
        updated.updatedAtMs = 300
        try store.upsert(updated)
        XCTAssertEqual(try store.get(id: mode.id), updated)
        XCTAssertEqual(try store.load().filter { $0.kind == .custom }.count, 1)
    }

    func testDeleteCustomMode() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let mode = sampleCustomMode()
        try store.upsert(mode)
        let before = try XCTUnwrap(store.loadDocument()).updatedAtMs
        try store.delete(id: mode.id, nowMs: 500)
        XCTAssertNil(try store.get(id: mode.id))
        XCTAssertEqual(try store.load().count, 6)
        let after = try XCTUnwrap(store.loadDocument()).updatedAtMs
        XCTAssertGreaterThanOrEqual(after, max(before, 500))
    }

    func testRejectBuiltInDeletion() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        XCTAssertThrowsError(try store.delete(id: FlintMode.BuiltInID.study)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .deleteNotAllowed)
        }
        XCTAssertNotNil(try store.get(id: FlintMode.BuiltInID.study))
    }

    func testRejectMissingIdDeletion() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        XCTAssertThrowsError(try store.delete(id: "mode.custom.00000000-0000-0000-0000-000000000001")) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .notFound)
        }
    }

    func testDeleteOnMissingStorageThrowsMissing() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let store = FlintModeStore(fileURL: fileURL)
        XCTAssertThrowsError(try store.delete(id: "mode.custom.00000000-0000-0000-0000-000000000001")) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .missing)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(store.loadState(), .missing)
    }

    func testRejectInvalidModeUpsert() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let invalid = sampleCustomMode(name: "")
        XCTAssertThrowsError(try store.upsert(invalid)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .validationFailed)
        }
        XCTAssertEqual(try store.load().count, 6)
    }

    func testSaveValidSetupRequiredMode() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let mode = sampleCustomMode(appGroupId: nil)
        try store.upsert(mode)
        let loaded = try store.get(id: mode.id)
        XCTAssertEqual(loaded?.appGroupId, nil)
        XCTAssertEqual(loaded?.readiness(), .setupRequired)
    }

    func testPreserveBuiltInIdentityConstraintsOnUpsert() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        var builtIn = try XCTUnwrap(store.get(id: FlintMode.BuiltInID.study))
        builtIn.name = "My Study"
        builtIn.durationMinutes = 150
        builtIn.updatedAtMs = 2
        try store.upsert(builtIn)
        let loaded = try XCTUnwrap(store.get(id: FlintMode.BuiltInID.study))
        XCTAssertEqual(loaded.name, "My Study")
        XCTAssertEqual(loaded.durationMinutes, 150)
        XCTAssertEqual(loaded.kind, .builtIn)
        XCTAssertEqual(loaded.templateId, "study")

        let wrongTemplate = FlintMode(
            id: builtIn.id,
            name: builtIn.name,
            durationMinutes: builtIn.durationMinutes,
            appGroupId: builtIn.appGroupId,
            breakLevel: builtIn.breakLevel,
            kind: builtIn.kind,
            templateId: "work",
            createdAtMs: builtIn.createdAtMs,
            updatedAtMs: builtIn.updatedAtMs,
            schemaVersion: builtIn.schemaVersion
        )
        XCTAssertThrowsError(try store.upsert(wrongTemplate)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .validationFailed)
        }
    }

    func testLoadAndGetPreserveMissingDistinction() throws {
        let store = try makeStore()
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .missing)
        }
        XCTAssertThrowsError(try store.get(id: "mode.custom.12345678-1234-1234-1234-1234567890ab")) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .missing)
        }
    }

    func testCorruptOrUnavailableStorageFailsClosedForCrud() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        try Data("not-json".utf8).write(to: fileURL)
        let corruptStore = FlintModeStore(fileURL: fileURL)
        XCTAssertThrowsError(try corruptStore.load())
        XCTAssertThrowsError(try corruptStore.get(id: "x"))
        XCTAssertThrowsError(try corruptStore.upsert(sampleCustomMode()))
        XCTAssertThrowsError(try corruptStore.delete(id: "x"))
        XCTAssertThrowsError(try corruptStore.seedMissingBuiltIns())

        let unavailable = FlintModeStore(fileURL: nil)
        XCTAssertThrowsError(try unavailable.load()) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .unavailable)
        }
        XCTAssertThrowsError(try unavailable.upsert(sampleCustomMode())) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .unavailable)
        }
    }

    // MARK: - Seeding

    func testSeedMissingStorageInitializesSixBuiltIns() throws {
        let store = try makeStore()
        let modes = try store.seedMissingBuiltIns(nowMs: 10)
        XCTAssertEqual(modes.count, 6)
        XCTAssertEqual(Set(modes.map(\.id)), Set(FlintMode.BuiltInID.all))
    }

    func testSeededBuiltInsHaveCorrectCanonicalFields() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 10)
        let expected: [(id: String, templateId: String, name: String, duration: Int)] = [
            ("mode_study", "study", "Study", 120),
            ("mode_work", "work", "Work", 90),
            ("mode_gym", "gym", "Gym", 60),
            ("mode_sleep", "sleep", "Sleep", 480),
            ("mode_reading", "reading", "Reading", 45),
            ("mode_detox", "detox", "Digital Detox", 120),
        ]
        for item in expected {
            let mode = try XCTUnwrap(store.get(id: item.id))
            XCTAssertEqual(mode.templateId, item.templateId)
            XCTAssertEqual(mode.name, item.name)
            XCTAssertEqual(mode.durationMinutes, item.duration)
            XCTAssertEqual(mode.kind, .builtIn)
            XCTAssertEqual(mode.breakLevel, .easy)
            XCTAssertNil(mode.appGroupId)
            XCTAssertEqual(mode.schemaVersion, FlintMode.schemaVersionCurrent)
            XCTAssertEqual(mode.createdAtMs, 10)
            XCTAssertEqual(mode.updatedAtMs, 10)
        }
    }

    func testRepeatedSeedingIsIdempotentAndNoUnnecessaryChanges() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let store = FlintModeStore(fileURL: fileURL)
        _ = try store.seedMissingBuiltIns(nowMs: 10)
        let bytesAfterFirst = try Data(contentsOf: fileURL)
        let modesAfterFirst = try store.load()
        _ = try store.seedMissingBuiltIns(nowMs: 999)
        let bytesAfterSecond = try Data(contentsOf: fileURL)
        let modesAfterSecond = try store.load()
        XCTAssertEqual(bytesAfterFirst, bytesAfterSecond)
        XCTAssertEqual(modesAfterFirst, modesAfterSecond)
    }

    func testExistingCustomizedBuiltInsRemainUnchangedOnSeed() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 10)
        var study = try XCTUnwrap(store.get(id: FlintMode.BuiltInID.study))
        study.name = "Deep Study"
        study.durationMinutes = 180
        study.appGroupId = "group-custom"
        study.breakLevel = .harder
        study.updatedAtMs = 20
        try store.upsert(study)
        _ = try store.seedMissingBuiltIns(nowMs: 999)
        XCTAssertEqual(try store.get(id: FlintMode.BuiltInID.study), study)
    }

    func testCustomModesSurviveSeeding() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 0)
        let custom = sampleCustomMode()
        try store.upsert(custom)
        _ = try store.seedMissingBuiltIns(nowMs: 10)
        XCTAssertEqual(try store.get(id: custom.id), custom)
        XCTAssertEqual(try store.load().count, 7)
    }

    func testValidEmptyDocumentReceivesMissingBuiltIns() throws {
        let store = try makeStore()
        try store.writeDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: []))
        let modes = try store.seedMissingBuiltIns(nowMs: 10)
        XCTAssertEqual(modes.count, 6)
        XCTAssertEqual(store.loadState(), .ready(modes))
    }

    func testSeedReservedIdConflictFailsSafely() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let conflicting = FlintMode(
            id: FlintMode.BuiltInID.study,
            name: "Fake",
            durationMinutes: 60,
            appGroupId: nil,
            breakLevel: .easy,
            kind: .custom,
            templateId: nil,
            createdAtMs: 1,
            updatedAtMs: 1,
            schemaVersion: 1
        )
        let raw: [String: Any] = [
            "schemaVersion": 1,
            "updatedAtMs": 1,
            "modes": [[
                "id": conflicting.id,
                "name": conflicting.name,
                "durationMinutes": conflicting.durationMinutes,
                "appGroupId": NSNull(),
                "breakLevel": "easy",
                "kind": "custom",
                "templateId": NSNull(),
                "createdAtMs": 1,
                "updatedAtMs": 1,
                "schemaVersion": 1,
            ]],
        ]
        try JSONSerialization.data(withJSONObject: raw).write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)
        // Document is structurally invalid for reserved id; load should fail closed.
        XCTAssertThrowsError(try store.seedMissingBuiltIns(nowMs: 10))
        let bytes = try Data(contentsOf: fileURL)
        XCTAssertEqual(bytes, try JSONSerialization.data(withJSONObject: raw))
    }

    func testSeedDoesNotOverwriteCorruptDocument() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let corrupt = Data("not-json".utf8)
        try corrupt.write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)
        XCTAssertThrowsError(try store.seedMissingBuiltIns(nowMs: 10)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .corrupt)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), corrupt)
    }

    func testSeedDoesNotOverwriteUnsupportedSchema() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let raw: [String: Any] = ["schemaVersion": 99, "updatedAtMs": 1, "modes": []]
        let data = try JSONSerialization.data(withJSONObject: raw)
        try data.write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)
        XCTAssertThrowsError(try store.seedMissingBuiltIns(nowMs: 10)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .unsupportedSchema)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), data)
    }

    // MARK: - Concurrency

    func testConcurrentUpsertsFromIndependentStoresNoLostUpdates() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        try FlintModeStore(fileURL: fileURL).writeDocument(FlintModeDocument(schemaVersion: 1, updatedAtMs: 0, modes: []))

        let iterations = 20
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "flint.mode-store.upserts", attributes: .concurrent)
        let errors = LockedBox<[Error]>([])

        for i in 0..<iterations {
            group.enter()
            queue.async {
                do {
                    let store = FlintModeStore(fileURL: fileURL)
                    let id = String(format: "mode.custom.00000000-0000-0000-0000-%012d", i)
                    try store.upsert(FlintMode(
                        id: id, name: "M\(i)", durationMinutes: 60, appGroupId: nil,
                        breakLevel: .easy, kind: .custom, templateId: nil,
                        createdAtMs: Int64(i), updatedAtMs: Int64(i), schemaVersion: 1
                    ))
                } catch {
                    errors.withValue { $0.append(error) }
                }
                group.leave()
            }
        }
        group.wait()

        XCTAssertTrue(errors.get().isEmpty, "errors: \(errors.get())")
        let loaded = try FlintModeStore(fileURL: fileURL).load()
        XCTAssertEqual(loaded.count, iterations)
    }

    func testConcurrentSeedingIsIdempotentAndSafe() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "flint.mode-store.seed", attributes: .concurrent)
        let errors = LockedBox<[Error]>([])

        for i in 0..<10 {
            group.enter()
            queue.async {
                do {
                    let store = FlintModeStore(fileURL: fileURL)
                    _ = try store.seedMissingBuiltIns(nowMs: Int64(i))
                } catch {
                    errors.withValue { $0.append(error) }
                }
                group.leave()
            }
        }
        group.wait()

        XCTAssertTrue(errors.get().isEmpty, "errors: \(errors.get())")
        let loaded = try FlintModeStore(fileURL: fileURL).load()
        XCTAssertEqual(loaded.count, 6)
        XCTAssertEqual(Set(loaded.map(\.id)), Set(FlintMode.BuiltInID.all))
    }

    func testConcurrentUpsertAndSeedingNoLostUpdates() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "flint.mode-store.mixed", attributes: .concurrent)
        let errors = LockedBox<[Error]>([])

        for i in 0..<10 {
            group.enter()
            queue.async {
                do {
                    let store = FlintModeStore(fileURL: fileURL)
                    if i % 2 == 0 {
                        _ = try store.seedMissingBuiltIns(nowMs: Int64(i))
                    } else {
                        let id = String(format: "mode.custom.10000000-0000-0000-0000-%012d", i)
                        let mode = FlintMode(
                            id: id, name: "Custom \(i)", durationMinutes: 60, appGroupId: nil,
                            breakLevel: .easy, kind: .custom, templateId: nil,
                            createdAtMs: Int64(i), updatedAtMs: Int64(i), schemaVersion: 1
                        )
                        do {
                            try store.upsert(mode)
                        } catch FlintModeStoreError.missing {
                            _ = try store.seedMissingBuiltIns(nowMs: Int64(i))
                            try store.upsert(mode)
                        }
                    }
                } catch {
                    errors.withValue { $0.append(error) }
                }
                group.leave()
            }
        }
        group.wait()

        XCTAssertTrue(errors.get().isEmpty, "errors: \(errors.get())")
        let loaded = try FlintModeStore(fileURL: fileURL).load()
        XCTAssertEqual(Set(FlintMode.BuiltInID.all).isSubset(of: Set(loaded.map(\.id))), true)
        let customCount = loaded.filter { $0.kind == .custom }.count
        XCTAssertEqual(customCount, 5)
        XCTAssertEqual(loaded.count, 11)
    }

    // MARK: - Failure handling

    func testFailedAtomicWritePreservesExistingContentOnUpsert() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let initial = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [sampleCustomMode()])
        try FlintModeStore(fileURL: fileURL).writeDocument(initial)
        let original = try Data(contentsOf: fileURL)

        enum Injected: Error { case replaceFailed }
        let fs = makeFileSystem(replaceItem: { _, _ in throw Injected.replaceFailed })
        let store = FlintModeStore(fileURL: fileURL, fileSystem: fs)
        XCTAssertThrowsError(try store.upsert(sampleCustomMode(name: "Updated", updatedAtMs: 2))) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
    }

    func testFailedEncodingOrValidationDoesNotChangeExistingBytes() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let initial = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [sampleCustomMode()])
        try FlintModeStore(fileURL: fileURL).writeDocument(initial)
        let original = try Data(contentsOf: fileURL)

        let store = FlintModeStore(fileURL: fileURL)
        XCTAssertThrowsError(try store.upsert(sampleCustomMode(name: "")))
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
    }

    func testCorruptUnavailableStorageNoAutomaticRecovery() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let corrupt = Data("not-json".utf8)
        try corrupt.write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.upsert(sampleCustomMode()))
        XCTAssertThrowsError(try store.seedMissingBuiltIns())
        XCTAssertEqual(try Data(contentsOf: fileURL), corrupt)
    }

    // MARK: - E.1B.3R Remediation

    func testUpsertSucceedsAfterSeeding() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 10)
        let custom = sampleCustomMode(id: "mode.custom.aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", name: "After Seed", updatedAtMs: 20)
        try store.upsert(custom)
        XCTAssertEqual(try store.get(id: custom.id), custom)
        XCTAssertEqual(try store.load().count, 7)
    }

    func testCustomModeCannotImpersonateBuiltInId() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let store = FlintModeStore(fileURL: fileURL)
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let original = try Data(contentsOf: fileURL)

        let impersonating = FlintMode(
            id: FlintMode.BuiltInID.study,
            name: "Fake Study",
            durationMinutes: 60,
            appGroupId: nil,
            breakLevel: .easy,
            kind: .custom,
            templateId: nil,
            createdAtMs: 2,
            updatedAtMs: 2,
            schemaVersion: 1
        )
        XCTAssertThrowsError(try store.upsert(impersonating)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .reservedIdConflict)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
        let study = try XCTUnwrap(store.get(id: FlintMode.BuiltInID.study))
        XCTAssertEqual(study.kind, .builtIn)
        XCTAssertEqual(study.name, "Study")
    }

    func testSeedReservedIdConflictPathIsValidationFirstForMalformedRecord() throws {
        // Malformed conflicting records (e.g. custom kind with reserved built-in ID) are rejected by
        // strict document validation during loadDocumentLocked() before seeding's explicit conflict check.
        // This test asserts that precise validation-first behavior.
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let raw: [String: Any] = [
            "schemaVersion": 1,
            "updatedAtMs": 1,
            "modes": [[
                "id": "mode_study",
                "name": "Fake",
                "durationMinutes": 60,
                "appGroupId": NSNull(),
                "breakLevel": "easy",
                "kind": "custom",
                "templateId": NSNull(),
                "createdAtMs": 1,
                "updatedAtMs": 1,
                "schemaVersion": 1,
            ]],
        ]
        let bytes = try JSONSerialization.data(withJSONObject: raw)
        try bytes.write(to: fileURL)
        let store = FlintModeStore(fileURL: fileURL)
        XCTAssertThrowsError(try store.seedMissingBuiltIns(nowMs: 10)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .validationFailed)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), bytes)
    }

    func testSeedMissingStorageWriteFailureThenRetrySucceeds() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        enum Injected: Error { case writeFailed }
        let failing = makeFileSystem(writeData: { _, _ in throw Injected.writeFailed })
        let failingStore = FlintModeStore(fileURL: fileURL, fileSystem: failing)
        XCTAssertThrowsError(try failingStore.seedMissingBuiltIns(nowMs: 10)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        let retryStore = FlintModeStore(fileURL: fileURL)
        let modes = try retryStore.seedMissingBuiltIns(nowMs: 11)
        XCTAssertEqual(modes.count, 6)
        XCTAssertEqual(Set(modes.map(\.id)), Set(FlintMode.BuiltInID.all))
    }

    func testSeedMissingStorageSyncFailureThenRetrySucceeds() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        enum Injected: Error { case syncFailed }
        let failing = makeFileSystem(syncFile: { _ in throw Injected.syncFailed })
        let failingStore = FlintModeStore(fileURL: fileURL, fileSystem: failing)
        XCTAssertThrowsError(try failingStore.seedMissingBuiltIns(nowMs: 10)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        let modes = try FlintModeStore(fileURL: fileURL).seedMissingBuiltIns(nowMs: 11)
        XCTAssertEqual(modes.count, 6)
    }

    func testSeedMissingStorageMoveFailureThenRetrySucceeds() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        enum Injected: Error { case moveFailed }
        let failing = makeFileSystem(moveItem: { _, _ in throw Injected.moveFailed })
        let failingStore = FlintModeStore(fileURL: fileURL, fileSystem: failing)
        XCTAssertThrowsError(try failingStore.seedMissingBuiltIns(nowMs: 10)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        let modes = try FlintModeStore(fileURL: fileURL).seedMissingBuiltIns(nowMs: 11)
        XCTAssertEqual(modes.count, 6)
    }

    func testSeedMissingStorageDirectorySyncFailurePostCommitIsConsistent() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        enum Injected: Error { case dirSyncFailed }
        let live = FlintModeStoreFileSystem.live()
        let moved = LockedBox(false)
        let failing = makeFileSystem(
            moveItem: { temp, destination in
                try live.moveItem(temp, destination)
                moved.set(true)
            },
            syncDirectory: { _ in throw Injected.dirSyncFailed }
        )
        let failingStore = FlintModeStore(fileURL: fileURL, fileSystem: failing)
        XCTAssertThrowsError(try failingStore.seedMissingBuiltIns(nowMs: 10)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertTrue(moved.get())
        // Post-commit durability failure: file may already be visible; no rollback promised.
        let loaded = try FlintModeStore(fileURL: fileURL).load()
        XCTAssertEqual(loaded.count, 6)
        XCTAssertEqual(Set(loaded.map(\.id)), Set(FlintMode.BuiltInID.all))
    }

    func testSeedValidEmptyDocumentWriteFailurePreservesOriginalBytesAndRetrySucceeds() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let empty = FlintModeDocument(schemaVersion: 1, updatedAtMs: 1, modes: [])
        try FlintModeStore(fileURL: fileURL).writeDocument(empty)
        let original = try Data(contentsOf: fileURL)

        enum Injected: Error { case replaceFailed }
        let failing = makeFileSystem(replaceItem: { _, _ in throw Injected.replaceFailed })
        let failingStore = FlintModeStore(fileURL: fileURL, fileSystem: failing)
        XCTAssertThrowsError(try failingStore.seedMissingBuiltIns(nowMs: 10)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), original)

        let modes = try FlintModeStore(fileURL: fileURL).seedMissingBuiltIns(nowMs: 11)
        XCTAssertEqual(modes.count, 6)
    }

    func testConcurrentUpsertUpdateVersusDeleteSameCustomIdLeavesValidDocument() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let store = FlintModeStore(fileURL: fileURL)
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let id = "mode.custom.22222222-2222-2222-2222-222222222222"
        try store.upsert(FlintMode(
            id: id, name: "Initial", durationMinutes: 60, appGroupId: nil,
            breakLevel: .easy, kind: .custom, templateId: nil,
            createdAtMs: 1, updatedAtMs: 1, schemaVersion: 1
        ))

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "flint.mode-store.upsert-delete", attributes: .concurrent)
        let errors = LockedBox<[Error]>([])

        for i in 0..<20 {
            group.enter()
            queue.async {
                do {
                    let s = FlintModeStore(fileURL: fileURL)
                    if i % 2 == 0 {
                        try s.upsert(FlintMode(
                            id: id, name: "Updated \(i)", durationMinutes: 60, appGroupId: nil,
                            breakLevel: .easy, kind: .custom, templateId: nil,
                            createdAtMs: 1, updatedAtMs: Int64(10 + i), schemaVersion: 1
                        ))
                    } else {
                        do {
                            try s.delete(id: id, nowMs: Int64(10 + i))
                        } catch FlintModeStoreError.notFound {
                            // Acceptable race outcome: delete observed a state where upsert had not recreated it yet,
                            // or another delete already removed it.
                        }
                    }
                } catch {
                    errors.withValue { $0.append(error) }
                }
                group.leave()
            }
        }
        group.wait()

        XCTAssertTrue(errors.get().isEmpty, "errors: \(errors.get())")
        let loaded = try FlintModeStore(fileURL: fileURL).load()
        XCTAssertEqual(Set(FlintMode.BuiltInID.all).isSubset(of: Set(loaded.map(\.id))), true)
        let matches = loaded.filter { $0.id == id }
        XCTAssertLessThanOrEqual(matches.count, 1)
        if let mode = matches.first {
            XCTAssertEqual(mode.kind, .custom)
        }
        _ = try FlintModeStore(fileURL: fileURL).loadDocument() // valid/decodable
    }

    func testConcurrentOperationsOnDifferentIdsDoNotLoseUnrelatedRecords() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let store = FlintModeStore(fileURL: fileURL)
        _ = try store.seedMissingBuiltIns(nowMs: 1)

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "flint.mode-store.different-ids", attributes: .concurrent)
        let errors = LockedBox<[Error]>([])
        let customIds = (0..<10).map { String(format: "mode.custom.33333333-3333-3333-3333-%012d", $0) }

        for (i, id) in customIds.enumerated() {
            group.enter()
            queue.async {
                do {
                    let s = FlintModeStore(fileURL: fileURL)
                    try s.upsert(FlintMode(
                        id: id, name: "C\(i)", durationMinutes: 60, appGroupId: nil,
                        breakLevel: .easy, kind: .custom, templateId: nil,
                        createdAtMs: Int64(i), updatedAtMs: Int64(i), schemaVersion: 1
                    ))
                    if i % 3 == 0 {
                        var updated = try XCTUnwrap(s.get(id: id))
                        updated.name = "C\(i)-u"
                        updated.updatedAtMs = Int64(100 + i)
                        try s.upsert(updated)
                    }
                } catch {
                    errors.withValue { $0.append(error) }
                }
                group.leave()
            }
        }
        group.wait()

        XCTAssertTrue(errors.get().isEmpty, "errors: \(errors.get())")
        let loaded = try FlintModeStore(fileURL: fileURL).load()
        XCTAssertEqual(Set(loaded.map(\.id)).isSuperset(of: Set(customIds)), true)
        XCTAssertEqual(Set(FlintMode.BuiltInID.all).isSubset(of: Set(loaded.map(\.id))), true)
        _ = try FlintModeStore(fileURL: fileURL).loadDocument() // valid/decodable
    }

    // MARK: - E.1B.3R.2 Remediation

    func testDeleteDefaultTimestampBumpsMonotonically() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let mode = sampleCustomMode(updatedAtMs: 200)
        try store.upsert(mode)
        let before = try XCTUnwrap(store.loadDocument()).updatedAtMs
        try store.delete(id: mode.id) // omitted nowMs => deterministic +1 bump
        let after = try XCTUnwrap(store.loadDocument()).updatedAtMs
        XCTAssertEqual(after, before + 1)
    }

    func testDeleteExplicitNewerTimestampUsesMax() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let mode = sampleCustomMode(updatedAtMs: 200)
        try store.upsert(mode)
        _ = try XCTUnwrap(store.loadDocument())
        try store.delete(id: mode.id, nowMs: 500)
        let after = try XCTUnwrap(store.loadDocument()).updatedAtMs
        XCTAssertEqual(after, 500)
    }

    func testDeleteExplicitOlderTimestampDoesNotReduceUpdatedAtMs() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let mode = sampleCustomMode(updatedAtMs: 200)
        try store.upsert(mode)
        let before = try XCTUnwrap(store.loadDocument()).updatedAtMs
        try store.delete(id: mode.id, nowMs: 10)
        let after = try XCTUnwrap(store.loadDocument()).updatedAtMs
        XCTAssertEqual(after, before)
        XCTAssertGreaterThanOrEqual(after, 10)
    }

    func testDeleteAtInt64MaxUpdatedAtMsDoesNotCrash() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let custom = sampleCustomMode(updatedAtMs: 1)
        let doc = FlintModeDocument(schemaVersion: 1, updatedAtMs: Int64.max, modes: [custom])
        try FlintModeStore(fileURL: fileURL).writeDocument(doc)
        let store = FlintModeStore(fileURL: fileURL)
        try store.delete(id: custom.id) // default bump on max boundary
        let after = try XCTUnwrap(store.loadDocument())
        XCTAssertEqual(after.updatedAtMs, Int64.max)
        XCTAssertTrue(after.modes.isEmpty)
    }

    func testDeleteAtInt64MaxMinusOneBumpsToInt64Max() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let custom = sampleCustomMode(updatedAtMs: 1)
        let boundary = Int64.max - 1
        let doc = FlintModeDocument(schemaVersion: 1, updatedAtMs: boundary, modes: [custom])
        try FlintModeStore(fileURL: fileURL).writeDocument(doc)
        let store = FlintModeStore(fileURL: fileURL)
        try store.delete(id: custom.id) // default bump
        let after = try XCTUnwrap(store.loadDocument())
        XCTAssertEqual(after.updatedAtMs, Int64.max)
    }

    func testConcurrentUpsertAndDeleteDifferentCustomIdsNoLostUpdates() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let store = FlintModeStore(fileURL: fileURL)
        _ = try store.seedMissingBuiltIns(nowMs: 1)

        var customs: [FlintMode] = []
        for i in 0..<8 {
            let mode = FlintMode(
                id: String(format: "mode.custom.44444444-4444-4444-4444-%012d", i),
                name: "C\(i)", durationMinutes: 60, appGroupId: nil,
                breakLevel: .easy, kind: .custom, templateId: nil,
                createdAtMs: Int64(10 + i), updatedAtMs: Int64(10 + i), schemaVersion: 1
            )
            customs.append(mode)
            try store.upsert(mode)
        }

        let toUpdate = Array(customs[0..<4])
        let toDelete = Array(customs[4..<8])
        let expectedUpdated: [FlintMode] = toUpdate.map {
            var m = $0
            m.name = $0.name + "-u"
            m.updatedAtMs = 500
            return m
        }

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "flint.mode-store.diff-ids-upsert-delete", attributes: .concurrent)
        let errors = LockedBox<[Error]>([])

        for mode in expectedUpdated {
            group.enter()
            queue.async {
                do {
                    try FlintModeStore(fileURL: fileURL).upsert(mode)
                } catch {
                    errors.withValue { $0.append(error) }
                }
                group.leave()
            }
        }
        for mode in toDelete {
            group.enter()
            queue.async {
                do {
                    try FlintModeStore(fileURL: fileURL).delete(id: mode.id, nowMs: 600)
                } catch {
                    errors.withValue { $0.append(error) }
                }
                group.leave()
            }
        }
        group.wait()

        XCTAssertTrue(errors.get().isEmpty, "errors: \(errors.get())")
        let loaded = try FlintModeStore(fileURL: fileURL).load()
        let loadedDoc = try XCTUnwrap(FlintModeStore(fileURL: fileURL).loadDocument()) // decodable/valid
        XCTAssertEqual(loadedDoc.schemaVersion, FlintModeDocument.envelopeSchemaVersion)

        XCTAssertEqual(Set(FlintMode.BuiltInID.all).isSubset(of: Set(loaded.map(\.id))), true)
        for mode in expectedUpdated {
            XCTAssertEqual(loaded.first(where: { $0.id == mode.id }), mode)
        }
        for mode in toDelete {
            XCTAssertNil(loaded.first(where: { $0.id == mode.id }))
        }
        XCTAssertEqual(loaded.count, 6 + expectedUpdated.count)
    }

    // MARK: - E.1B.4.1 Observation

    private func observeChanges(fileKey: String, handler: @escaping (FlintModeStoreChange) -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: .flintModeStoreDidChange, object: nil, queue: nil) { note in
            guard let change = note.userInfo?[FlintModeStoreObservationUserInfoKey.change] as? FlintModeStoreChange,
                  change.fileKey == fileKey else { return }
            handler(change)
        }
    }

    private func drainObservationQueue(for fileURL: URL?) {
        let key = FlintModeStore.fileKey(for: fileURL)
        let queue = FlintModeStoreObservationCoordinator.emissionQueue(forFileKey: key)
        queue.sync {}
    }

    func testObservationSuccessfulUpsertPostsReadyChange() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)
        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let mode = sampleCustomMode(updatedAtMs: 100)
        let exp = expectation(description: "upsert notification")
        let changes = LockedBox<[FlintModeStoreChange]>([])
        let token = observeChanges(fileKey: fileKey) { change in
            changes.withValue { $0.append(change) }
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        try store.upsert(mode)
        wait(for: [exp], timeout: 1.0)
        drainObservationQueue(for: store.fileURL)

        let received = changes.get()
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].fileKey, fileKey)
        XCTAssertEqual(received[0].reason, .upsert)
        guard case .ready(let modes) = received[0].state else {
            return XCTFail("expected ready state")
        }
        XCTAssertEqual(modes.first(where: { $0.id == mode.id }), mode)
    }

    func testObservationSuccessfulDeletePostsReadyChange() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let mode = sampleCustomMode(updatedAtMs: 100)
        try store.upsert(mode)
        drainObservationQueue(for: store.fileURL)

        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let exp = expectation(description: "delete notification")
        let changes = LockedBox<[FlintModeStoreChange]>([])
        let token = observeChanges(fileKey: fileKey) { change in
            changes.withValue { $0.append(change) }
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        try store.delete(id: mode.id, nowMs: 500)
        wait(for: [exp], timeout: 1.0)
        drainObservationQueue(for: store.fileURL)

        let received = changes.get()
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].reason, .delete)
        guard case .ready(let modes) = received[0].state else {
            return XCTFail("expected ready state")
        }
        XCTAssertNil(modes.first(where: { $0.id == mode.id }))
        XCTAssertEqual(Set(FlintMode.BuiltInID.all).isSubset(of: Set(modes.map(\.id))), true)
    }

    func testObservationSuccessfulInitialSeedPostsSeedChange() throws {
        let store = try makeStore()
        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let exp = expectation(description: "seed notification")
        let changes = LockedBox<[FlintModeStoreChange]>([])
        let token = observeChanges(fileKey: fileKey) { change in
            changes.withValue { $0.append(change) }
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        _ = try store.seedMissingBuiltIns(nowMs: 123)
        wait(for: [exp], timeout: 1.0)
        drainObservationQueue(for: store.fileURL)

        let received = changes.get()
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].fileKey, fileKey)
        XCTAssertEqual(received[0].reason, .seed)
        guard case .ready(let modes) = received[0].state else {
            return XCTFail("expected ready state")
        }
        XCTAssertEqual(modes.count, 6)
        XCTAssertEqual(Set(modes.map(\.id)), Set(FlintMode.BuiltInID.all))
    }

    func testObservationNoOpSeedProducesNoNotification() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)

        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let exp = expectation(description: "no-op seed no notification")
        exp.isInverted = true
        let token = observeChanges(fileKey: fileKey) { _ in exp.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        _ = try store.seedMissingBuiltIns(nowMs: 2)
        wait(for: [exp], timeout: 0.5)
    }

    func testObservationFailedUpsertOnMissingStorageProducesNoNotification() throws {
        let store = try makeStore()
        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let exp = expectation(description: "missing upsert no notification")
        exp.isInverted = true
        let token = observeChanges(fileKey: fileKey) { _ in exp.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertThrowsError(try store.upsert(sampleCustomMode())) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .missing)
        }
        wait(for: [exp], timeout: 0.5)
    }

    func testObservationValidationFailureProducesNoNotification() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)

        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let exp = expectation(description: "validation failure no notification")
        exp.isInverted = true
        let token = observeChanges(fileKey: fileKey) { _ in exp.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        let invalid = FlintMode(
            id: "mode.custom.00000000-0000-0000-0000-000000000099",
            name: " ", durationMinutes: 60, appGroupId: nil,
            breakLevel: .easy, kind: .custom, templateId: nil,
            createdAtMs: 1, updatedAtMs: 1, schemaVersion: 1
        )
        XCTAssertThrowsError(try store.upsert(invalid)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .validationFailed)
        }
        wait(for: [exp], timeout: 0.5)
    }

    func testObservationDeleteOnMissingStorageProducesNoNotification() throws {
        let store = try makeStore()
        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let exp = expectation(description: "delete missing storage no notification")
        exp.isInverted = true
        let token = observeChanges(fileKey: fileKey) { _ in exp.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertThrowsError(try store.delete(id: "mode.custom.00000000-0000-0000-0000-000000000001")) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .missing)
        }
        wait(for: [exp], timeout: 0.5)
    }

    func testObservationDeleteNonexistentIdProducesNoNotification() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)

        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let exp = expectation(description: "delete nonexistent no notification")
        exp.isInverted = true
        let token = observeChanges(fileKey: fileKey) { _ in exp.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertThrowsError(try store.delete(id: "mode.custom.00000000-0000-0000-0000-0000000000aa")) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .notFound)
        }
        wait(for: [exp], timeout: 0.5)
    }

    func testObservationDeleteBuiltInProducesNoNotification() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)

        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let exp = expectation(description: "delete built-in no notification")
        exp.isInverted = true
        let token = observeChanges(fileKey: fileKey) { _ in exp.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertThrowsError(try store.delete(id: FlintMode.BuiltInID.study)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .deleteNotAllowed)
        }
        wait(for: [exp], timeout: 0.5)
    }

    func testObservationDeleteWriteFailureProducesNoNotification() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let liveStore = FlintModeStore(fileURL: fileURL)
        _ = try liveStore.seedMissingBuiltIns(nowMs: 1)
        let custom = sampleCustomMode(updatedAtMs: 10)
        try liveStore.upsert(custom)
        drainObservationQueue(for: fileURL)

        let fileKey = FlintModeStore.fileKey(for: fileURL)
        let exp = expectation(description: "delete write failure no notification")
        exp.isInverted = true
        let token = observeChanges(fileKey: fileKey) { _ in exp.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        let failing = FlintModeStoreFileSystem(
            writeData: { _, _ in throw CocoaError(.fileWriteNoPermission) },
            syncFile: { _ in },
            replaceItem: { _, _ in },
            moveItem: { _, _ in },
            syncDirectory: { _ in },
            removeItem: { url in try? FileManager.default.removeItem(at: url) }
        )
        let store = FlintModeStore(fileURL: fileURL, fileSystem: failing)
        XCTAssertThrowsError(try store.delete(id: custom.id, nowMs: 20)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        wait(for: [exp], timeout: 0.5)
        let stillThere = try XCTUnwrap(FlintModeStore(fileURL: fileURL).get(id: custom.id))
        XCTAssertEqual(stillThere.id, custom.id)
    }

    func testObservationPreCommitWriteFailureProducesNoNotification() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let fileKey = FlintModeStore.fileKey(for: fileURL)
        let exp = expectation(description: "pre-commit write failure no notification")
        exp.isInverted = true
        let token = observeChanges(fileKey: fileKey) { _ in exp.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        let failing = FlintModeStoreFileSystem(
            writeData: { _, _ in throw CocoaError(.fileWriteNoPermission) },
            syncFile: { _ in },
            replaceItem: { _, _ in },
            moveItem: { _, _ in },
            syncDirectory: { _ in },
            removeItem: { url in try? FileManager.default.removeItem(at: url) }
        )
        let store = FlintModeStore(fileURL: fileURL, fileSystem: failing)
        XCTAssertThrowsError(try store.seedMissingBuiltIns(nowMs: 1)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        wait(for: [exp], timeout: 0.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testObservationPostCommitDirectorySyncFailureProducesNoSuccessNotification() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let fileKey = FlintModeStore.fileKey(for: fileURL)
        let exp = expectation(description: "dir sync failure no success notification")
        exp.isInverted = true
        let token = observeChanges(fileKey: fileKey) { _ in exp.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        let failing = FlintModeStoreFileSystem(
            writeData: { data, url in try data.write(to: url) },
            syncFile: { _ in },
            replaceItem: { dest, temp in _ = try FileManager.default.replaceItemAt(dest, withItemAt: temp) },
            moveItem: { temp, dest in try FileManager.default.moveItem(at: temp, to: dest) },
            syncDirectory: { _ in throw CocoaError(.fileWriteNoPermission) },
            removeItem: { url in try? FileManager.default.removeItem(at: url) }
        )
        let store = FlintModeStore(fileURL: fileURL, fileSystem: failing)
        XCTAssertThrowsError(try store.seedMissingBuiltIns(nowMs: 1)) { error in
            XCTAssertEqual(error as? FlintModeStoreError, .writeFailed)
        }
        wait(for: [exp], timeout: 0.5)
        // Post-commit boundary: doc may already be visible, but no success notification was emitted.
        let loaded = try XCTUnwrap(FlintModeStore(fileURL: fileURL).loadDocument())
        XCTAssertEqual(loaded.modes.count, 6)
    }

    func testObservationDifferentFileKeysAreIsolated() throws {
        let dirA = try makeTempDirectory()
        let dirB = try makeTempDirectory()
        let urlA = dirA.appendingPathComponent(FlintModeStore.fileName)
        let urlB = dirB.appendingPathComponent(FlintModeStore.fileName)
        let storeA = FlintModeStore(fileURL: urlA)
        let storeB = FlintModeStore(fileURL: urlB)

        let keyA = FlintModeStore.fileKey(for: urlA)
        let keyB = FlintModeStore.fileKey(for: urlB)
        let expA = expectation(description: "A notified")
        let expB = expectation(description: "B not notified")
        expB.isInverted = true
        let tokenA = observeChanges(fileKey: keyA) { _ in expA.fulfill() }
        let tokenB = observeChanges(fileKey: keyB) { _ in expB.fulfill() }
        defer {
            NotificationCenter.default.removeObserver(tokenA)
            NotificationCenter.default.removeObserver(tokenB)
        }

        _ = try storeA.seedMissingBuiltIns(nowMs: 1)
        wait(for: [expA, expB], timeout: 0.5)
        XCTAssertEqual(storeB.loadState(), .missing)
    }

    func testObservationMutationThroughStoreAObservedByStoreBFileKey() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let storeA = FlintModeStore(fileURL: fileURL)
        let storeB = FlintModeStore(fileURL: fileURL)
        _ = try storeB.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: fileURL)

        let fileKey = FlintModeStore.fileKey(for: storeB.fileURL)
        let exp = expectation(description: "B observes A mutation")
        let changes = LockedBox<[FlintModeStoreChange]>([])
        let token = observeChanges(fileKey: fileKey) { change in
            changes.withValue { $0.append(change) }
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let mode = sampleCustomMode(updatedAtMs: 200)
        try storeA.upsert(mode)
        wait(for: [exp], timeout: 1.0)
        drainObservationQueue(for: fileURL)

        let received = changes.get()
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].reason, .upsert)
        guard case .ready(let modes) = received[0].state else {
            return XCTFail("expected ready state")
        }
        XCTAssertEqual(modes.first(where: { $0.id == mode.id }), mode)
    }

    func testObservationMultipleObserversReceiveSameEvent() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)

        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let exp1 = expectation(description: "observer 1")
        let exp2 = expectation(description: "observer 2")
        let c1 = LockedBox<[FlintModeStoreChange]>([])
        let c2 = LockedBox<[FlintModeStoreChange]>([])
        let t1 = observeChanges(fileKey: fileKey) { c in c1.withValue { $0.append(c) }; exp1.fulfill() }
        let t2 = observeChanges(fileKey: fileKey) { c in c2.withValue { $0.append(c) }; exp2.fulfill() }
        defer {
            NotificationCenter.default.removeObserver(t1)
            NotificationCenter.default.removeObserver(t2)
        }

        let mode = sampleCustomMode(updatedAtMs: 100)
        try store.upsert(mode)
        wait(for: [exp1, exp2], timeout: 1.0)
        drainObservationQueue(for: store.fileURL)

        XCTAssertEqual(c1.get(), c2.get())
        XCTAssertEqual(c1.get().count, 1)
        XCTAssertEqual(c1.get().first?.reason, .upsert)
    }

    func testObservationRapidSequentialMutationsPreserveCommitOrder() throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)

        let fileKey = FlintModeStore.fileKey(for: store.fileURL)
        let expectedCount = 4
        let exp = expectation(description: "ordered events")
        exp.expectedFulfillmentCount = expectedCount
        let changes = LockedBox<[FlintModeStoreChange]>([])
        let token = observeChanges(fileKey: fileKey) { change in
            changes.withValue { $0.append(change) }
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let m1 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-000000000011", updatedAtMs: 10)
        var m1u = m1; m1u.name = "M1 Updated"; m1u.updatedAtMs = 20
        let m2 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-000000000012", updatedAtMs: 30)

        try store.upsert(m1)    // upsert 1
        try store.upsert(m1u)   // upsert 2
        try store.upsert(m2)    // upsert 3
        try store.delete(id: m2.id, nowMs: 40) // delete 4

        wait(for: [exp], timeout: 2.0)
        drainObservationQueue(for: store.fileURL)

        let received = changes.get()
        XCTAssertEqual(received.count, expectedCount)
        XCTAssertEqual(received.map(\.reason), [.upsert, .upsert, .upsert, .delete])
        guard case .ready(let s1) = received[0].state,
              case .ready(let s2) = received[1].state,
              case .ready(let s3) = received[2].state,
              case .ready(let s4) = received[3].state else {
            return XCTFail("expected ready states")
        }
        XCTAssertEqual(s1.first(where: { $0.id == m1.id })?.name, "Custom")
        XCTAssertEqual(s2.first(where: { $0.id == m1.id })?.name, "M1 Updated")
        XCTAssertNotNil(s3.first(where: { $0.id == m2.id }))
        XCTAssertNil(s4.first(where: { $0.id == m2.id }))
        XCTAssertNotNil(s4.first(where: { $0.id == m1.id }))
    }

    // MARK: - E.1B.4.2 AsyncStream Observation

    private func collectChanges(
        from stream: AsyncStream<FlintModeStoreChange>,
        count: Int,
        timeoutNs: UInt64 = 2_000_000_000
    ) async -> [FlintModeStoreChange] {
        let collector = Task<[FlintModeStoreChange], Never> {
            var received: [FlintModeStoreChange] = []
            for await change in stream {
                received.append(change)
                if received.count >= count { break }
            }
            return received
        }
        let timeoutTask = Task<Void, Never> {
            try? await Task.sleep(nanoseconds: timeoutNs)
            collector.cancel()
        }
        let result = await collector.value
        timeoutTask.cancel()
        return result
    }

    func testAsyncStreamReceivesUpsertEvent() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)
        let stream = store.changes()
        let collectTask = Task { await self.collectChanges(from: stream, count: 1) }

        let mode = sampleCustomMode(updatedAtMs: 100)
        try store.upsert(mode)
        let received = await collectTask.value

        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].reason, .upsert)
        XCTAssertEqual(received[0].fileKey, FlintModeStore.fileKey(for: store.fileURL))
        guard case .ready(let modes) = received[0].state else { return XCTFail("expected ready") }
        XCTAssertEqual(modes.first(where: { $0.id == mode.id }), mode)
    }

    func testAsyncStreamReceivesDeleteEvent() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let mode = sampleCustomMode(updatedAtMs: 100)
        try store.upsert(mode)
        drainObservationQueue(for: store.fileURL)
        let stream = store.changes()
        let collectTask = Task { await self.collectChanges(from: stream, count: 1) }

        try store.delete(id: mode.id, nowMs: 200)
        let received = await collectTask.value

        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].reason, .delete)
        guard case .ready(let modes) = received[0].state else { return XCTFail("expected ready") }
        XCTAssertNil(modes.first(where: { $0.id == mode.id }))
    }

    func testAsyncStreamReceivesSeedEvent() async throws {
        let store = try makeStore()
        let stream = store.changes()
        let collectTask = Task { await self.collectChanges(from: stream, count: 1) }

        _ = try store.seedMissingBuiltIns(nowMs: 1)
        let received = await collectTask.value

        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].reason, .seed)
        guard case .ready(let modes) = received[0].state else { return XCTFail("expected ready") }
        XCTAssertEqual(Set(modes.map(\.id)), Set(FlintMode.BuiltInID.all))
    }

    func testAsyncStreamDifferentFileKeysDoNotCrossDeliver() async throws {
        let dirA = try makeTempDirectory()
        let dirB = try makeTempDirectory()
        let storeA = FlintModeStore(fileURL: dirA.appendingPathComponent(FlintModeStore.fileName))
        let storeB = FlintModeStore(fileURL: dirB.appendingPathComponent(FlintModeStore.fileName))
        let streamA = storeA.changes()
        let streamB = storeB.changes()
        let collectA = Task { await self.collectChanges(from: streamA, count: 1) }
        let collectB = Task { await self.collectChanges(from: streamB, count: 1, timeoutNs: 500_000_000) }

        _ = try storeA.seedMissingBuiltIns(nowMs: 1)
        let receivedA = await collectA.value
        let receivedB = await collectB.value

        XCTAssertEqual(receivedA.count, 1)
        XCTAssertEqual(receivedA[0].fileKey, FlintModeStore.fileKey(for: storeA.fileURL))
        XCTAssertTrue(receivedB.isEmpty)
    }

    func testAsyncStreamTwoSubscribersReceiveSameEvent() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)
        let stream1 = store.changes()
        let stream2 = store.changes()
        let c1 = Task { await self.collectChanges(from: stream1, count: 1) }
        let c2 = Task { await self.collectChanges(from: stream2, count: 1) }

        let mode = sampleCustomMode(updatedAtMs: 10)
        try store.upsert(mode)
        let r1 = await c1.value
        let r2 = await c2.value

        XCTAssertEqual(r1, r2)
        XCTAssertEqual(r1.count, 1)
        XCTAssertEqual(r1[0].reason, .upsert)
    }

    func testAsyncStreamCancellationStopsSubsequentDelivery() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)

        let stream = store.changes()
        let seen = LockedBox<[FlintModeStoreChange]>([])
        let firstSeen = expectation(description: "cancelled stream sees first event")
        let collector = Task<[FlintModeStoreChange], Never> {
            var received: [FlintModeStoreChange] = []
            for await change in stream {
                received.append(change)
                seen.withValue { values in
                    values.append(change)
                    if values.count == 1 { firstSeen.fulfill() }
                }
            }
            return received
        }

        let mode1 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000b1", updatedAtMs: 10)
        try store.upsert(mode1)
        await fulfillment(of: [firstSeen], timeout: 2.0)
        collector.cancel()
        let cancelledReceived = await collector.value

        XCTAssertEqual(cancelledReceived.count, 1)
        XCTAssertEqual(cancelledReceived[0].reason, .upsert)
        XCTAssertEqual(cancelledReceived[0].state, seen.get()[0].state)

        // Subsequent mutations occur after cancellation; original collector must not receive them.
        let mode2 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000b2", updatedAtMs: 20)
        let mode3 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000b3", updatedAtMs: 30)
        let fresh = Task { await self.collectChanges(from: store.changes(), count: 2) }
        try store.upsert(mode2)
        try store.upsert(mode3)
        let freshReceived = await fresh.value
        drainObservationQueue(for: store.fileURL)

        XCTAssertEqual(freshReceived.count, 2)
        XCTAssertEqual(freshReceived.map(\.reason), [.upsert, .upsert])
        XCTAssertEqual(cancelledReceived.count, 1, "cancelled stream must not receive post-cancellation events")
        XCTAssertEqual(seen.get().count, 1, "cancelled stream must not record post-cancellation events")
    }

    func testAsyncStreamTerminationStopsDeliveryAfterConsumerFinishes() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)

        let stream = store.changes()
        let collector = Task<[FlintModeStoreChange], Never> {
            var received: [FlintModeStoreChange] = []
            for await change in stream {
                received.append(change)
                if received.count == 1 { break } // consumer finishes; stream terminates
            }
            return received
        }

        let mode1 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000c1", updatedAtMs: 10)
        try store.upsert(mode1)
        let received = await collector.value
        XCTAssertEqual(received.count, 1)
        drainObservationQueue(for: store.fileURL)

        // Observable behavior: terminated stream does not crash or affect subsequent mutations,
        // and a fresh stream observes only post-termination events.
        let mode2 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000c2", updatedAtMs: 20)
        let probe = Task { await self.collectChanges(from: store.changes(), count: 1) }
        try store.upsert(mode2)
        let probeReceived = await probe.value
        XCTAssertEqual(probeReceived.count, 1)
        guard case .ready(let modes) = probeReceived[0].state else { return XCTFail("expected ready") }
        XCTAssertEqual(modes.first(where: { $0.id == mode2.id })?.id, mode2.id)
    }

    func testAsyncStreamMultipleStreamsCreatedAndCancelledIndependently() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)

        let s1 = store.changes()
        let s2 = store.changes()
        let s3 = store.changes()
        let c1 = Task { await self.collectChanges(from: s1, count: 1) }
        let c2 = Task<[FlintModeStoreChange], Never> {
            var out: [FlintModeStoreChange] = []
            for await change in s2 { out.append(change) } // will be cancelled
            return out
        }
        let c3 = Task { await self.collectChanges(from: s3, count: 2) }

        let m1 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000d1", updatedAtMs: 10)
        try store.upsert(m1)
        _ = await c1.value
        c2.cancel()
        _ = await c2.value

        let m2 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000d2", updatedAtMs: 20)
        try store.upsert(m2)

        let r3 = await c3.value
        XCTAssertEqual(r3.count, 2)
        XCTAssertEqual(r3.map(\.reason), [.upsert, .upsert])
    }

    func testAsyncStreamRapidSequentialMutationsPreserveEventOrder() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: store.fileURL)
        let stream = store.changes()
        let collectTask = Task { await self.collectChanges(from: stream, count: 4) }

        let m1 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000e1", updatedAtMs: 10)
        var m1u = m1; m1u.name = "Updated"; m1u.updatedAtMs = 20
        let m2 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000e2", updatedAtMs: 30)
        try store.upsert(m1)
        try store.upsert(m1u)
        try store.upsert(m2)
        try store.delete(id: m2.id, nowMs: 40)

        let received = await collectTask.value
        XCTAssertEqual(received.map(\.reason), [.upsert, .upsert, .upsert, .delete])
        guard case .ready(let s4) = received[3].state else { return XCTFail("expected ready") }
        XCTAssertNil(s4.first(where: { $0.id == m2.id }))
        XCTAssertEqual(s4.first(where: { $0.id == m1.id })?.name, "Updated")
    }

    func testAsyncStreamConcurrentMultiInstanceMutationsPreserveCompleteness() async throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let seedStore = FlintModeStore(fileURL: fileURL)
        _ = try seedStore.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: fileURL)

        let observerStore = FlintModeStore(fileURL: fileURL)
        let stream = observerStore.changes()
        let expectedCount = 8
        let collectTask = Task { await self.collectChanges(from: stream, count: expectedCount, timeoutNs: 5_000_000_000) }

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "flint.mode-store.async-multi-instance", attributes: .concurrent)
        let errors = LockedBox<[Error]>([])
        for i in 0..<expectedCount {
            group.enter()
            queue.async {
                do {
                    let s = FlintModeStore(fileURL: fileURL)
                    let id = String(format: "mode.custom.55555555-5555-5555-5555-%012d", i)
                    try s.upsert(FlintMode(
                        id: id, name: "M\(i)", durationMinutes: 60, appGroupId: nil,
                        breakLevel: .easy, kind: .custom, templateId: nil,
                        createdAtMs: Int64(10 + i), updatedAtMs: Int64(10 + i), schemaVersion: 1
                    ))
                } catch {
                    errors.withValue { $0.append(error) }
                }
                group.leave()
            }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global()) { cont.resume() }
        }
        XCTAssertTrue(errors.get().isEmpty, "errors: \(errors.get())")

        let received = await collectTask.value
        XCTAssertEqual(received.count, expectedCount)
        XCTAssertTrue(received.allSatisfy { $0.reason == .upsert })
        XCTAssertTrue(received.allSatisfy { $0.fileKey == FlintModeStore.fileKey(for: fileURL) })

        let finalModes = try FlintModeStore(fileURL: fileURL).load()
        for i in 0..<expectedCount {
            let id = String(format: "mode.custom.55555555-5555-5555-5555-%012d", i)
            XCTAssertNotNil(finalModes.first(where: { $0.id == id }))
        }
        guard case .ready(let lastModes) = received.last?.state else { return XCTFail("expected ready") }
        for i in 0..<expectedCount {
            let id = String(format: "mode.custom.55555555-5555-5555-5555-%012d", i)
            XCTAssertNotNil(lastModes.first(where: { $0.id == id }))
        }
    }

    func testAsyncStreamDeterministicCrossInstanceOrder() async throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(FlintModeStore.fileName)
        let storeA = FlintModeStore(fileURL: fileURL)
        let storeB = FlintModeStore(fileURL: fileURL)
        _ = try storeA.seedMissingBuiltIns(nowMs: 1)
        drainObservationQueue(for: fileURL)

        let stream = storeA.changes()
        let collectTask = Task { await self.collectChanges(from: stream, count: 3) }

        let m1 = sampleCustomMode(id: "mode.custom.66666666-6666-6666-6666-000000000001", updatedAtMs: 10)
        var m1u = m1; m1u.name = "U"; m1u.updatedAtMs = 20
        let m2 = sampleCustomMode(id: "mode.custom.66666666-6666-6666-6666-000000000002", updatedAtMs: 30)
        try storeA.upsert(m1)
        try storeB.upsert(m1u)
        try storeA.upsert(m2)

        let received = await collectTask.value
        XCTAssertEqual(received.map(\.reason), [.upsert, .upsert, .upsert])
        guard case .ready(let s1) = received[0].state,
              case .ready(let s2) = received[1].state,
              case .ready(let s3) = received[2].state else { return XCTFail("expected ready states") }
        XCTAssertEqual(s1.first(where: { $0.id == m1.id })?.name, "Custom")
        XCTAssertEqual(s2.first(where: { $0.id == m1.id })?.name, "U")
        XCTAssertNotNil(s3.first(where: { $0.id == m2.id }))
    }
}
