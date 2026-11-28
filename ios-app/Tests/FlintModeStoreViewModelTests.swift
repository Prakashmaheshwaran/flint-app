import Combine
import FlintCore
import XCTest
@testable import Flint

@MainActor
final class FlintModeStoreViewModelTests: XCTestCase {

    private var tempRoots: [URL] = []

    override func tearDownWithError() throws {
        for root in tempRoots {
            try? FileManager.default.removeItem(at: root)
        }
        tempRoots.removeAll()
        try super.tearDownWithError()
    }

    private func makeTempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintModeStoreViewModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempRoots.append(root)
        return root
    }

    private func makeStore(fileName: String = "modes.v1.json") throws -> FlintModeStore {
        let root = try makeTempRoot()
        let url = root.appendingPathComponent(fileName, isDirectory: false)
        return FlintModeStore(fileURL: url)
    }

    private func sampleCustomMode(
        id: String = "mode.custom.00000000-0000-0000-0000-0000000000a1",
        name: String = "Custom",
        updatedAtMs: Int64 = 100
    ) -> FlintMode {
        FlintMode(
            id: id,
            name: name,
            durationMinutes: 30,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .custom,
            templateId: nil,
            createdAtMs: updatedAtMs,
            updatedAtMs: updatedAtMs,
            schemaVersion: FlintMode.schemaVersionCurrent
        )
    }

    private func waitForState(
        _ viewModel: FlintModeStoreViewModel,
        timeout: TimeInterval = 2.0,
        where predicate: @escaping (FlintModeStoreState) -> Bool
    ) async -> Bool {
        if predicate(viewModel.state) { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
            if predicate(viewModel.state) { return true }
        }
        return predicate(viewModel.state)
    }

    func testInitialLoadMissingState() async throws {
        let store = try makeStore()
        let vm = FlintModeStoreViewModel(store: store, autoStart: false)
        vm.start()

        let ok = await waitForState(vm) { $0 == .missing }
        XCTAssertTrue(ok, "expected missing, got \(vm.state)")
        vm.stop()
    }

    func testInitialLoadReadyState() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 10)

        let vm = FlintModeStoreViewModel(store: store, autoStart: false)
        vm.start()

        let ok = await waitForState(vm) {
            if case .ready(let modes) = $0 { return modes.count == FlintMode.builtInTemplates.count }
            return false
        }
        XCTAssertTrue(ok, "expected ready built-ins, got \(vm.state)")
        vm.stop()
    }

    func testInitialLoadCorruptAndUnavailableStates() async throws {
        let root = try makeTempRoot()
        let corruptURL = root.appendingPathComponent("corrupt.json")
        try Data("{not json".utf8).write(to: corruptURL)
        let corruptStore = FlintModeStore(fileURL: corruptURL)
        let corruptVM = FlintModeStoreViewModel(store: corruptStore, autoStart: false)
        corruptVM.start()
        let corruptOk = await waitForState(corruptVM) { $0 == .corrupt }
        XCTAssertTrue(corruptOk, "expected corrupt, got \(corruptVM.state)")
        corruptVM.stop()

        let unavailableStore = FlintModeStore(fileURL: nil)
        let unavailableVM = FlintModeStoreViewModel(store: unavailableStore, autoStart: false)
        unavailableVM.start()
        let unavailableOk = await waitForState(unavailableVM) { $0 == .unavailable }
        XCTAssertTrue(unavailableOk, "expected unavailable, got \(unavailableVM.state)")
        unavailableVM.stop()
    }

    func testObservesUpsertDeleteAndSeedChanges() async throws {
        let store = try makeStore()
        let vm = FlintModeStoreViewModel(store: store, autoStart: false)
        vm.start()
        let missingOk = await waitForState(vm) { $0 == .missing }
        XCTAssertTrue(missingOk, "expected missing, got \(vm.state)")

        _ = try store.seedMissingBuiltIns(nowMs: 10)
        let seededOk = await waitForState(vm) {
            if case .ready(let modes) = $0 { return modes.count == FlintMode.builtInTemplates.count }
            return false
        }
        XCTAssertTrue(seededOk, "expected seeded built-ins, got \(vm.state)")

        let custom = sampleCustomMode(updatedAtMs: 20)
        try store.upsert(custom)
        let upsertedOk = await waitForState(vm) {
            if case .ready(let modes) = $0 { return modes.contains(where: { $0.id == custom.id }) }
            return false
        }
        XCTAssertTrue(upsertedOk, "expected upserted custom mode, got \(vm.state)")

        try store.delete(id: custom.id, nowMs: 30)
        let deletedOk = await waitForState(vm) {
            if case .ready(let modes) = $0 { return !modes.contains(where: { $0.id == custom.id }) }
            return false
        }
        XCTAssertTrue(deletedOk, "expected deleted custom mode, got \(vm.state)")

        vm.stop()
    }

    func testStopCancelsObservation() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 10)
        let vm = FlintModeStoreViewModel(store: store, autoStart: false)
        vm.start()
        let readyOk = await waitForState(vm) {
            if case .ready(let modes) = $0 { return modes.count == FlintMode.builtInTemplates.count }
            return false
        }
        XCTAssertTrue(readyOk, "expected ready built-ins, got \(vm.state)")

        vm.stop()
        let custom = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000c1", updatedAtMs: 20)
        try store.upsert(custom)
        try? await Task.sleep(nanoseconds: 300_000_000)

        if case .ready(let modes) = vm.state {
            XCTAssertFalse(modes.contains(where: { $0.id == custom.id }), "stopped consumer must not apply new events")
        } else {
            XCTFail("expected ready state, got \(vm.state)")
        }
    }

    func testRestartLoadsCurrentStateAndResumesObservation() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 10)
        let vm = FlintModeStoreViewModel(store: store, autoStart: false)
        vm.start()
        let initialReadyOk = await waitForState(vm) {
            if case .ready = $0 { return true }
            return false
        }
        XCTAssertTrue(initialReadyOk, "expected ready, got \(vm.state)")

        vm.stop()
        let custom = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000d1", updatedAtMs: 20)
        try store.upsert(custom)
        try? await Task.sleep(nanoseconds: 200_000_000)

        vm.start()
        let restartedOk = await waitForState(vm) {
            if case .ready(let modes) = $0 { return modes.contains(where: { $0.id == custom.id }) }
            return false
        }
        XCTAssertTrue(restartedOk, "expected restarted ready with custom mode, got \(vm.state)")

        let custom2 = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000d2", updatedAtMs: 30)
        try store.upsert(custom2)
        let secondUpsertOk = await waitForState(vm) {
            if case .ready(let modes) = $0 { return modes.contains(where: { $0.id == custom2.id }) }
            return false
        }
        XCTAssertTrue(secondUpsertOk, "expected second custom mode, got \(vm.state)")
        vm.stop()
    }

    func testSnapshotSubscriptionRaceDoesNotMissCommittedMutation() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 10)

        final class Gate: @unchecked Sendable {
            let started = XCTestExpectation(description: "loadStateAndChanges started")
            let allow = DispatchSemaphore(value: 0)
        }
        let gate = Gate()

        let vm = FlintModeStoreViewModel(
            store: store,
            initialState: .loading,
            autoStart: false,
            loadStateAndChanges: {
                let snapshot = store.loadStateAndChanges()
                gate.started.fulfill()
                _ = gate.allow.wait(timeout: .now() + 2.0)
                return snapshot
            }
        )

        vm.start()
        await fulfillment(of: [gate.started], timeout: 2.0)

        // Mutation commits after atomic snapshot+subscription registration but before consumer applies snapshot.
        let custom = sampleCustomMode(id: "mode.custom.00000000-0000-0000-0000-0000000000e1", updatedAtMs: 20)
        try store.upsert(custom)
        try? await Task.sleep(nanoseconds: 200_000_000)

        gate.allow.signal()

        let ok = await waitForState(vm) {
            if case .ready(let modes) = $0 { return modes.contains(where: { $0.id == custom.id }) }
            return false
        }
        XCTAssertTrue(ok, "consumer missed committed mutation during snapshot/subscription race, got \(vm.state)")

        if case .ready(let modes) = vm.state {
            XCTAssertTrue(modes.contains(where: { $0.id == custom.id }))
        } else {
            XCTFail("expected ready, got \(vm.state)")
        }
        vm.stop()
    }

    func testMultipleMutationsConvergeToLatestState() async throws {
        let store = try makeStore()
        let vm = FlintModeStoreViewModel(store: store, autoStart: false)
        vm.start()
        let missingOk = await waitForState(vm) { $0 == .missing }
        XCTAssertTrue(missingOk, "expected missing, got \(vm.state)")

        _ = try store.seedMissingBuiltIns(nowMs: 10)
        for i in 0..<8 {
            let mode = sampleCustomMode(
                id: String(format: "mode.custom.00000000-0000-0000-0000-%012x", i),
                name: "Custom \(i)",
                updatedAtMs: Int64(20 + i)
            )
            try store.upsert(mode)
        }

        let ok = await waitForState(vm) {
            if case .ready(let modes) = $0 {
                let customCount = modes.filter { $0.id.hasPrefix("mode.custom.") }.count
                return customCount == 8 && modes.count == FlintMode.builtInTemplates.count + 8
            }
            return false
        }
        XCTAssertTrue(ok, "expected converged state, got \(vm.state)")
        vm.stop()
    }

    func testInitialLoadEmptyReadyState() async throws {
        let store = try makeStore()
        try store.writeDocument(FlintModeDocument(schemaVersion: FlintModeDocument.envelopeSchemaVersion, updatedAtMs: 1, modes: []))

        let vm = FlintModeStoreViewModel(store: store, autoStart: false)
        vm.start()

        let ok = await waitForState(vm) {
            if case .ready(let modes) = $0 { return modes.isEmpty }
            return false
        }
        XCTAssertTrue(ok, "expected empty ready, got \(vm.state)")
        vm.stop()
    }

    func testAutoStartLoadsInitialState() async throws {
        let store = try makeStore()
        _ = try store.seedMissingBuiltIns(nowMs: 10)

        let vm = FlintModeStoreViewModel(store: store)
        let ok = await waitForState(vm) {
            if case .ready(let modes) = $0 { return modes.count == FlintMode.builtInTemplates.count }
            return false
        }
        XCTAssertTrue(ok, "expected autoStart to load ready state, got \(vm.state)")
        vm.stop()
    }
}

