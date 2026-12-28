#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import XCTest
import AppIntents
import FamilyControls
@testable import Flint
@testable import FlintCore

final class FlintShortcutsAndFocusAuditTests: XCTestCase {
    private func sampleSelection(_ tag: String) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken(tag)]
        return selection
    }

    func testSavedGroupReaderDistinguishesMissingGroupFromFallbackAndUnavailable() throws {
        let last = try sampleSelection("last")
        let work = FlintAppGroup(id: "g-work", name: "Work", selection: try sampleSelection("work"))

        // Explicit missing group MUST NOT fall back to last selection.
        let missing = FlintSavedGroupReader.resolveSelection(
            appGroupID: "g-deleted",
            loadGroups: { [work] },
            loadLastSelection: { last }
        )
        if case .missingExplicitGroup = missing {} else {
            XCTFail("Expected .missingExplicitGroup, got \(missing)")
        }

        // Corrupted/unreadable group store returns .unavailable, not empty/fallback.
        let unreadable = FlintSavedGroupReader.resolveSelection(
            appGroupID: "g-work",
            loadGroups: { nil },
            loadLastSelection: { last }
        )
        if case .unavailable = unreadable {} else {
            XCTFail("Expected .unavailable, got \(unreadable)")
        }

        // Valid explicit group returns its own selection.
        let found = FlintSavedGroupReader.resolveSelection(
            appGroupID: "g-work",
            loadGroups: { [work] },
            loadLastSelection: { last }
        )
        if case let .found(sel) = found {
            XCTAssertEqual(sel, work.selection)
        } else {
            XCTFail("Expected .found, got \(found)")
        }
    }

    func testSavedGroupReaderReturnsNilOnCorruptedUserDefaultsData() throws {
        let suite = "FlintSavedGroupReaderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))

        XCTAssertEqual(FlintSavedGroupReader.loadIfAvailable(store: store), [])

        defaults.set(Data("not-json".utf8), forKey: "flint.appGroups")
        XCTAssertNil(FlintSavedGroupReader.loadIfAvailable(store: store))
    }

    #if DEBUG
    private final class ConflictingIndexedSuite: UserDefaults, FlintRuleIndexFixture {
        let pairDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-group-index-\(UUID().uuidString)", isDirectory: true)
        func permits(_ step: FlintSleepPair.Step) -> Bool { true }
    }

    func testSavedGroupReaderPrefersRuleIndexOverConflictingLegacyDefaults() throws {
        let suite = "FlintSavedGroupReaderIndexTests.\(UUID().uuidString)"
        let indexed = try XCTUnwrap(ConflictingIndexedSuite(suiteName: suite))
        try FileManager.default.createDirectory(at: indexed.pairDirectory, withIntermediateDirectories: false)
        defer {
            try? FileManager.default.removeItem(at: indexed.pairDirectory)
            indexed.removePersistentDomain(forName: suite)
        }

        let legacyDeleted = FlintAppGroup(id: "g-legacy", name: "Legacy", selection: try sampleSelection("legacy"))
        let editedOld = FlintAppGroup(id: "g-edited", name: "Edited Old", selection: try sampleSelection("edited-old"))
        let legacyData = try JSONEncoder().encode([legacyDeleted, editedOld])
        indexed.set(legacyData, forKey: "flint.appGroups")

        let editedNew = FlintAppGroup(id: "g-edited", name: "Edited New", selection: try sampleSelection("edited-new"))
        let newlyCreated = FlintAppGroup(id: "g-new", name: "New Group", selection: try sampleSelection("new-app"))
        let store = FlintGroupStore(fixture: indexed)
        XCTAssertTrue(store.saveVerified([editedNew, newlyCreated]))

        // Legacy defaults remain stale while the rule index holds the live truth.
        XCTAssertEqual(indexed.data(forKey: "flint.appGroups"), legacyData)

        let loaded = FlintSavedGroupReader.loadIfAvailable(store: store)
        XCTAssertEqual(loaded, [editedNew, newlyCreated])

        // Deleted legacy group must not resolve from stale defaults.
        if case .missingExplicitGroup = FlintSavedGroupReader.resolveSelection(appGroupID: "g-legacy", store: store) {} else {
            XCTFail("Deleted legacy group must not resolve from stale defaults")
        }
        // Edited group must return the indexed selection, not old legacy tokens.
        if case let .found(selection) = FlintSavedGroupReader.resolveSelection(appGroupID: "g-edited", store: store) {
            XCTAssertEqual(selection, editedNew.selection)
        } else {
            XCTFail("Edited group must resolve from rule index")
        }
        // Newly created indexed group must be visible even when absent from legacy defaults.
        if case let .found(selection) = FlintSavedGroupReader.resolveSelection(appGroupID: "g-new", store: store) {
            XCTAssertEqual(selection, newlyCreated.selection)
        } else {
            XCTFail("New indexed group must resolve from rule index")
        }

        // Shortcuts BlockScope resolver using FlintSavedGroupReader sees the indexed groups too.
        let resolver = FlintBlockScopeResolver(
            schedules: { [] },
            groups: { FlintSavedGroupReader.loadIfAvailable(store: store) },
            fallback: { nil }
        )
        XCTAssertEqual(try resolver.resolve("group:g-new").selection, newlyCreated.selection)
        XCTAssertEqual(try resolver.resolve("group:g-edited").selection, editedNew.selection)
        XCTAssertThrowsError(try resolver.resolve("group:g-legacy"))

        // Corrupt index must fail closed rather than falling back to valid legacy defaults.
        XCTAssertTrue(indexed.commitRuleValues(["flint.appGroups": Data("corrupt".utf8)]))
        XCTAssertNil(FlintSavedGroupReader.loadIfAvailable(store: store))
        if case .unavailable = FlintSavedGroupReader.resolveSelection(appGroupID: "g-edited", store: store) {} else {
            XCTFail("Corrupt indexed app groups must return .unavailable")
        }
    }
    #endif

    func testFocusFilterReconcileHandlesNotFoundUnexpectedErrorAndFailedActivation() async throws {
        let req = FlintSessionRequest(appGroupID: nil, durationMinutes: 0, breakLevel: .easy, name: "Focus")

        // 1. Focus active + activation succeeds -> no deactivate, no error.
        var activated = 0
        var deactivated = 0
        try await FlintFocusFilter.reconcile(
            readCurrent: { FlintFocusFilter() },
            request: req,
            activate: { _ in activated += 1; return true },
            deactivate: { deactivated += 1 },
            lastRefusalReason: { nil },
            recordFailure: { _ in XCTFail("Unexpected failure") }
        )
        XCTAssertEqual(activated, 1)
        XCTAssertEqual(deactivated, 0)

        // 2. Focus active + activation fails -> throws activationFailed (never silently ignored).
        do {
            try await FlintFocusFilter.reconcile(
                readCurrent: { FlintFocusFilter() },
                request: req,
                activate: { _ in false },
                deactivate: { XCTFail("Must not deactivate on failed activation") },
                lastRefusalReason: { "The chosen app group is no longer available." },
                recordFailure: { _ in }
            )
            XCTFail("Expected activationFailed")
        } catch let error as FlintFocusFilterError {
            XCTAssertEqual(error, .activationFailed("The chosen app group is no longer available."))
        }

        // 3. SetFocusFilterIntentError.notFound -> deactivates cleanly.
        try await FlintFocusFilter.reconcile(
            readCurrent: { throw SetFocusFilterIntentError.notFound },
            request: req,
            activate: { _ in XCTFail("Must not activate when notFound"); return false },
            deactivate: { deactivated += 1 },
            lastRefusalReason: { nil },
            recordFailure: { _ in XCTFail("notFound is normal Focus off") }
        )
        XCTAssertEqual(deactivated, 1)

        // 4. Unexpected error from Self.current -> NEVER treats as Focus off / never deactivates.
        enum TransientError: Error { case daemonUnavailable }
        var recorded: String?
        do {
            try await FlintFocusFilter.reconcile(
                readCurrent: { throw TransientError.daemonUnavailable },
                request: req,
                activate: { _ in XCTFail("Must not activate"); return false },
                deactivate: { XCTFail("Must NOT deactivate on transient read error") },
                lastRefusalReason: { nil },
                recordFailure: { recorded = $0 }
            )
            XCTFail("Expected statusUnavailable")
        } catch let error as FlintFocusFilterError {
            XCTAssertEqual(error, .statusUnavailable)
            XCTAssertNotNil(recorded)
        }
    }

    func testFocusFilterSuggestionsHideEasyTimerAndNeverRetargetMissingGroup() throws {
        let work = FlintAppGroup(id: "g-work", name: "Work", selection: try sampleSelection("work"))

        // Easy config with leftover 60m duration must emit 0 minutes (follows Focus).
        let easyConfig = FlintFocusFilterConfig(appGroupID: "g-work", breakLevel: .easy, durationMinutes: 60)
        let easySuggestions = FlintFocusFilter.buildSuggestedFilters(config: easyConfig, loadGroups: { [work] })
        XCTAssertEqual(easySuggestions.count, 1)
        XCTAssertEqual(easySuggestions[0].minutes, 0)
        XCTAssertEqual(easySuggestions[0].preset?.id, "g-work")

        // Missing explicit group must NOT silently retarget to last selection (nil preset).
        let missingConfig = FlintFocusFilterConfig(appGroupID: "g-deleted", breakLevel: .harder, durationMinutes: 45)
        XCTAssertTrue(FlintFocusFilter.buildSuggestedFilters(config: missingConfig, loadGroups: { [work] }).isEmpty)

        // Unreadable groups with explicit group must also return empty.
        XCTAssertTrue(FlintFocusFilter.buildSuggestedFilters(config: easyConfig, loadGroups: { nil }).isEmpty)

        // Extreme durationMinutes in saved config never overflow or emit out-of-range values.
        let maxConfig = FlintFocusFilterConfig(appGroupID: nil, breakLevel: .hardcore, durationMinutes: Int.max)
        XCTAssertEqual(
            FlintFocusFilter.buildSuggestedFilters(config: maxConfig, loadGroups: { [work] }).first?.minutes,
            FlintShortcutsRunner.maxSessionMinutes
        )
        let minConfig = FlintFocusFilterConfig(appGroupID: nil, breakLevel: .harder, durationMinutes: Int.min)
        XCTAssertEqual(
            FlintFocusFilter.buildSuggestedFilters(config: minConfig, loadGroups: { [work] }).first?.minutes,
            15
        )
    }

    func testSessionShortcutValidationRejectsNegativeOverMaxAndNonEasyZeroBeforeTokenCreation() {
        XCTAssertNoThrow(try FlintShortcutsRunner.validateSessionRequest(.init(durationMinutes: 0, breakLevel: .easy)))
        XCTAssertNoThrow(try FlintShortcutsRunner.validateSessionRequest(.init(durationMinutes: 1, breakLevel: .easy)))
        XCTAssertNoThrow(try FlintShortcutsRunner.validateSessionRequest(.init(durationMinutes: 25, breakLevel: .hardcore)))
        XCTAssertNoThrow(try FlintShortcutsRunner.validateSessionRequest(
            .init(durationMinutes: FlintShortcutsRunner.maxSessionMinutes, breakLevel: .hardcore)
        ))

        for level in BreakLevel.allCases {
            for badMinutes in [-1, -5, Int.min, FlintShortcutsRunner.maxSessionMinutes + 1, Int.max] {
                XCTAssertThrowsError(try FlintShortcutsRunner.validateSessionRequest(
                    .init(durationMinutes: badMinutes, breakLevel: level)
                )) {
                    XCTAssertEqual($0 as? FlintShortcutsError, .invalidDuration(breakLevel: level))
                }
            }
        }
        for level in [BreakLevel.harder, .hardcore] {
            XCTAssertThrowsError(try FlintShortcutsRunner.validateSessionRequest(.init(durationMinutes: 0, breakLevel: level))) {
                XCTAssertEqual($0 as? FlintShortcutsError, .invalidDuration(breakLevel: level))
            }
        }

        // Pomodoro source never accepts 0 (even for Easy), negative, or over-max durations.
        for badMinutes in [Int.min, -1, 0, FlintShortcutsRunner.maxSessionMinutes + 1, Int.max] {
            XCTAssertThrowsError(try FlintShortcutsRunner.validateSessionRequest(
                .init(durationMinutes: badMinutes, breakLevel: .easy),
                source: .pomodoro
            )) {
                XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan)
            }
        }
    }

    func testPomodoroIntentValidationRejectsZeroNegativeExtremeAndUnpairedInputsBeforeArithmetic() throws {
        let saved = FlintPomodoroConfig(focusMinutes: 25, breakMinutes: 5, rounds: 4, longRestMinutes: 15, longRestEvery: 4)

        // Non-positive and Int.min/Int.max focus minutes rejected before single-round fallback or arithmetic.
        for badFocus in [Int.min, -15, -1, 0, FlintShortcutsRunner.maxSessionMinutes + 1, Int.max] {
            for testRounds in [nil as Int?, 1, 4] {
                XCTAssertThrowsError(try StartPomodoroIntent.validateInput(
                    focusMinutes: badFocus, restMinutes: nil, rounds: testRounds,
                    longRestMinutes: nil, longRestEvery: nil, saved: saved
                )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
            }
        }

        // Explicit 0, negative, > 8, and Int.min/Int.max rounds rejected before single-round fallback.
        for badRounds in [Int.min, -2, -1, 0, 9, Int.max] {
            XCTAssertThrowsError(try StartPomodoroIntent.validateInput(
                focusMinutes: 25, restMinutes: nil, rounds: badRounds,
                longRestMinutes: nil, longRestEvery: nil, saved: saved
            )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
        }

        // Explicit out-of-range restMinutes (including Int.min/Int.max) rejected even for single round.
        for badRest in [Int.min, -5, 0, 61, Int.max] {
            for testRounds in [nil as Int?, 1, 4] {
                XCTAssertThrowsError(try StartPomodoroIntent.validateInput(
                    focusMinutes: 25, restMinutes: badRest, rounds: testRounds,
                    longRestMinutes: nil, longRestEvery: nil, saved: saved
                )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
            }
        }

        // Unpaired and Int.min/Int.max long-rest inputs rejected cleanly.
        let invalidLongRestPairs: [(Int?, Int?)] = [
            (15, nil), (nil, 2), (Int.min, 2), (Int.max, 2), (15, Int.min), (15, Int.max), (Int.max, Int.max)
        ]
        for (longMin, longEvery) in invalidLongRestPairs {
            for testRounds in [nil as Int?, 1, 4] {
                XCTAssertThrowsError(try StartPomodoroIntent.validateInput(
                    focusMinutes: 25, restMinutes: 5, rounds: testRounds,
                    longRestMinutes: longMin, longRestEvery: longEvery, saved: saved
                )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
            }
        }

        // pomodoroRoundRequest never clamps focusMinutes <= 0 to 1.
        for rawFocus in [Int.min, -5, 0, Int.max] {
            let rawReq = FlintShortcutsRunner.pomodoroRoundRequest(
                FlintPomodoroConfig(focusMinutes: rawFocus, breakMinutes: 5, rounds: 1),
                appGroupID: nil, breakLevel: .easy
            )
            XCTAssertEqual(rawReq.durationMinutes, rawFocus)
            XCTAssertThrowsError(try FlintShortcutsRunner.validateSessionRequest(rawReq, source: .pomodoro)) {
                XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan)
            }
        }

        // Omitted rounds (nil) and explicit rounds == 1 succeed as single focus rounds without clamping.
        let omitted = try StartPomodoroIntent.validateInput(
            focusMinutes: 17, restMinutes: nil, rounds: nil, longRestMinutes: nil, longRestEvery: nil, saved: saved
        )
        if case let .singleRound(cfg) = omitted {
            XCTAssertEqual(cfg.focusMinutes, 17)
            XCTAssertEqual(cfg.rounds, 1)
        } else {
            XCTFail("Expected .singleRound for omitted rounds")
        }

        let explicitOne = try StartPomodoroIntent.validateInput(
            focusMinutes: 1, restMinutes: nil, rounds: 1, longRestMinutes: nil, longRestEvery: nil, saved: saved
        )
        if case let .singleRound(cfg) = explicitOne {
            XCTAssertEqual(cfg.focusMinutes, 1)
            XCTAssertEqual(cfg.rounds, 1)
        } else {
            XCTFail("Expected .singleRound for explicit rounds == 1")
        }

        let chain = try StartPomodoroIntent.validateInput(
            focusMinutes: 25, restMinutes: 5, rounds: 4, longRestMinutes: 15, longRestEvery: 2, saved: saved
        )
        if case let .chain(plan) = chain {
            XCTAssertEqual(plan.rounds, 4)
            XCTAssertEqual(plan.longRestMinutes, 15)
            XCTAssertEqual(plan.longRestEvery, 2)
        } else {
            XCTFail("Expected .chain")
        }
    }

    func testRejectedShortcutAndFocusFilterRequestsLeaveExistingActiveBlockUnchanged() throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("protected")
        let saved = FlintPomodoroConfig.standard

        // Start an existing active block (Hardcore 30 min) and capture exact baseline state.
        let existing = try harness.controller.startBlockNow(
            selection: selection, duration: 30 * 60, breakLevel: .hardcore,
            name: "Deep Work", source: .manual, origin: .appUI, confirmed: true
        )
        let baselineRevision = harness.controller.sessionRevision
        let baselineApplies = harness.shield.applyCount
        let baselineClears = harness.shield.clearCount
        let baselineStarted = harness.registrar.started.count
        let baselineStopped = harness.registrar.stopped.count

        func assertExistingUnchanged(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(harness.store.active, existing, "\(label): active session mutated", file: file, line: line)
            XCTAssertEqual(harness.controller.sessionRevision, baselineRevision, "\(label): ledger revision mutated", file: file, line: line)
            XCTAssertEqual(harness.shield.applyCount, baselineApplies, "\(label): shield reapplied", file: file, line: line)
            XCTAssertEqual(harness.shield.clearCount, baselineClears, "\(label): shield cleared", file: file, line: line)
            XCTAssertEqual(harness.registrar.started.count, baselineStarted, "\(label): monitor registered", file: file, line: line)
            XCTAssertEqual(harness.registrar.stopped.count, baselineStopped, "\(label): monitor stopped", file: file, line: line)
        }

        // 1. StartPomodoroIntent boundary rejections (explicit 0/negative rounds, Int.min/max, 0/negative focus).
        let badIntentInputs: [(Int, Int?, Int?, Int?, Int?)] = [
            (25, nil, 0, nil, nil),
            (25, nil, -1, nil, nil),
            (25, nil, Int.min, nil, nil),
            (25, nil, Int.max, nil, nil),
            (0, nil, nil, nil, nil),
            (-5, nil, nil, nil, nil),
            (Int.min, nil, nil, nil, nil),
            (Int.max, nil, nil, nil, nil),
            (25, Int.min, nil, nil, nil),
            (25, Int.max, 1, nil, nil),
            (25, 5, 4, Int.max, 2),
            (25, 5, 4, 15, Int.min),
        ]
        for (focus, rest, rounds, longMin, longEvery) in badIntentInputs {
            XCTAssertThrowsError(try StartPomodoroIntent.prepareValidated(
                focusMinutes: focus, restMinutes: rest, rounds: rounds,
                longRestMinutes: longMin, longRestEvery: longEvery,
                appGroupID: nil, requestID: nil, saved: saved,
                controller: harness.controller, selectionResolver: { _ in selection }
            )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
        }
        assertExistingUnchanged("StartPomodoroIntent rejections")

        // 2. FlintShortcutsRunner.startPomodoro(FlintPomodoroConfig) rejections.
        let badConfigs: [FlintPomodoroConfig] = [
            .init(focusMinutes: 25, breakMinutes: 5, rounds: 0),
            .init(focusMinutes: 25, breakMinutes: 5, rounds: -3),
            .init(focusMinutes: 25, breakMinutes: 5, rounds: Int.min),
            .init(focusMinutes: 25, breakMinutes: 5, rounds: Int.max),
            .init(focusMinutes: 0, breakMinutes: 5, rounds: 1),
            .init(focusMinutes: -10, breakMinutes: 5, rounds: 1),
            .init(focusMinutes: Int.min, breakMinutes: 5, rounds: 1),
            .init(focusMinutes: Int.max, breakMinutes: 5, rounds: 1),
            .init(focusMinutes: 25, breakMinutes: Int.min, rounds: 1),
            .init(focusMinutes: 25, breakMinutes: Int.max, rounds: 1),
            .init(focusMinutes: 25, breakMinutes: 5, rounds: 4, longRestMinutes: Int.max, longRestEvery: 2),
        ]
        for cfg in badConfigs {
            XCTAssertThrowsError(try FlintShortcutsRunner.startPomodoro(
                cfg, appGroupID: nil, breakLevel: .easy, confirmed: true,
                controller: harness.controller, selectionResolver: { _ in selection }
            )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
        }
        assertExistingUnchanged("FlintShortcutsRunner.startPomodoro rejections")

        // 3. StartSession / FlintShortcutsRunner.prepare & start rejections (negative, Int.min/max, non-Easy 0, Pomodoro 0).
        let badSessionRequests: [(FlintSessionRequest, FlintSessionSource, FlintShortcutsError)] = [
            (.init(durationMinutes: -1, breakLevel: .easy), .shortcut, .invalidDuration(breakLevel: .easy)),
            (.init(durationMinutes: Int.min, breakLevel: .easy), .shortcut, .invalidDuration(breakLevel: .easy)),
            (.init(durationMinutes: Int.max, breakLevel: .easy), .shortcut, .invalidDuration(breakLevel: .easy)),
            (.init(durationMinutes: 0, breakLevel: .harder), .shortcut, .invalidDuration(breakLevel: .harder)),
            (.init(durationMinutes: 0, breakLevel: .hardcore), .shortcut, .invalidDuration(breakLevel: .hardcore)),
            (.init(durationMinutes: Int.max, breakLevel: .hardcore), .shortcut, .invalidDuration(breakLevel: .hardcore)),
            (FlintShortcutsRunner.pomodoroRoundRequest(.init(focusMinutes: 0, breakMinutes: 5, rounds: 1), appGroupID: nil, breakLevel: .easy), .pomodoro, .invalidPomodoroPlan),
            (FlintShortcutsRunner.pomodoroRoundRequest(.init(focusMinutes: Int.min, breakMinutes: 5, rounds: 1), appGroupID: nil, breakLevel: .easy), .pomodoro, .invalidPomodoroPlan),
        ]
        for (req, source, expected) in badSessionRequests {
            XCTAssertThrowsError(try FlintShortcutsRunner.start(
                req, source: source, confirmed: true,
                controller: harness.controller, selectionResolver: { _ in selection }
            )) { XCTAssertEqual($0 as? FlintShortcutsError, expected) }
        }
        assertExistingUnchanged("FlintShortcutsRunner.start rejections")

        // 4. FocusFilterController rejections (bad duration, missing/empty/unavailable selection)
        // leave the existing active session AND real emergency pass recovery ledger untouched.
        let pass = harness.makeEmergencyPassController()
        harness.now.addTimeInterval(45)
        harness.monotonic += 45
        let ledgerBeforeFocus = try harness.ledgerBytes()
        let focusController = FocusFilterController(
            controller: harness.controller,
            selectionLookup: { id in
                switch id {
                case "missing": return .missingExplicitGroup
                case "empty": return .found(FamilyActivitySelection())
                case "unreadable": return .unavailable
                default: return .found(selection)
                }
            },
            selectionCount: { $0.applicationTokens.count + $0.categoryTokens.count + $0.webDomainTokens.count },
            prepareRecovery: { pass.prepareForNewSession(focusOwnerID: $0) },
            acknowledgeOff: { pass.acknowledgeFocusOff(ownerID: $0) }
        )
        for badReq in [
            FlintSessionRequest(durationMinutes: -1, breakLevel: .easy),
            FlintSessionRequest(durationMinutes: Int.min, breakLevel: .easy),
            FlintSessionRequest(durationMinutes: Int.max, breakLevel: .easy),
            FlintSessionRequest(durationMinutes: 0, breakLevel: .hardcore),
            FlintSessionRequest(appGroupID: "missing", durationMinutes: 15, breakLevel: .easy),
            FlintSessionRequest(appGroupID: "empty", durationMinutes: 15, breakLevel: .easy),
            FlintSessionRequest(appGroupID: "unreadable", durationMinutes: 15, breakLevel: .easy),
        ] {
            XCTAssertFalse(focusController.activate(badReq))
        }
        assertExistingUnchanged("FocusFilterController rejections")
        XCTAssertEqual(try harness.ledgerBytes(), ledgerBeforeFocus, "Rejected Focus activations must not checkpoint ledger")
        XCTAssertEqual(harness.passTerminateCalls, 0)
        XCTAssertEqual(harness.passReleaseCalls, 0)
        XCTAssertEqual(harness.passResumeCalls, 0)
    }

    func testFocusFilterValidatesSelectionBeforeRealRecoveryAndKeepsRecoveryBeforeIdempotentSuccess() throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("focus-owned")
        let pass = harness.makeEmergencyPassController()

        // Start a Focus-owned Easy block first.
        var lookupOverride: FlintSavedGroupReader.SelectionLookup = .found(selection)
        let focus = FocusFilterController(
            controller: harness.controller,
            selectionLookup: { _ in lookupOverride },
            selectionCount: { $0.applicationTokens.count + $0.categoryTokens.count + $0.webDomainTokens.count },
            prepareRecovery: { pass.prepareForNewSession(focusOwnerID: $0) },
            acknowledgeOff: { pass.acknowledgeFocusOff(ownerID: $0) }
        )
        let validReq = FlintSessionRequest(appGroupID: "g-focus", durationMinutes: 0, breakLevel: .easy, name: FocusFilterController.sessionName)
        XCTAssertTrue(focus.activate(validReq))
        let running = try XCTUnwrap(harness.store.active)

        // Commit an Emergency Pass whose post-commit drain is interrupted (afterCommit throws),
        // leaving releasePending=true, focus owner suppressed, and the Focus session still active.
        let preview = try pass.preview().get()
        harness.failPassAfterCommit = true
        XCTAssertThrowsError(try pass.use(previewRevision: preview.revision, operationID: "focus-pass").get())
        harness.failPassAfterCommit = false
        XCTAssertEqual(harness.store.active, running)
        XCTAssertEqual(harness.passTerminateCalls, 0)
        XCTAssertEqual(harness.passReleaseCalls, 0)
        let ledgerBeforeRejected = try harness.ledgerBytes()

        // Invalid/missing/empty/unavailable selection must reject BEFORE real recovery runs (no checkpoint or replay).
        for badLookup in [
            FlintSavedGroupReader.SelectionLookup.missingExplicitGroup,
            .found(FamilyActivitySelection()),
            .noSelection,
            .unavailable
        ] {
            lookupOverride = badLookup
            XCTAssertFalse(focus.activate(validReq))
        }
        XCTAssertEqual(try harness.ledgerBytes(), ledgerBeforeRejected, "Invalid selection must not checkpoint pass ledger")
        XCTAssertEqual(harness.passTerminateCalls, 0, "Invalid selection must not replay termination")
        XCTAssertEqual(harness.passReleaseCalls, 0, "Invalid selection must not replay release")
        XCTAssertEqual(harness.store.active, running)

        // Valid selection MUST still run real recovery BEFORE idempotent-owned-session success:
        // it drains the committed pass termination and refuses resurrection instead of returning true.
        lookupOverride = .found(selection)
        XCTAssertFalse(focus.activate(validReq))
        XCTAssertEqual(harness.passTerminateCalls, 1)
        XCTAssertEqual(harness.passReleaseCalls, 1)
        XCTAssertNil(harness.store.active, "Committed pass termination must end \(running.id) rather than idempotently succeeding")
    }

    func testIntentionalZeroEasyAndOmittedRoundsPomodoroStartNormally() throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("focus")

        // Intentional 0-minute Easy session starts open-ended (endsAt == nil).
        let openEnded = try FlintShortcutsRunner.start(
            FlintSessionRequest(durationMinutes: 0, breakLevel: .easy, name: "Focus"),
            confirmed: true,
            controller: harness.controller,
            selectionResolver: { _ in selection }
        )
        XCTAssertNil(openEnded.endsAt)
        XCTAssertEqual(openEnded.breakLevel, .easy)
        XCTAssertEqual(harness.store.active?.id, openEnded.id)

        try FlintShortcutsRunner.stopActiveSession(controller: harness.controller)
        XCTAssertNil(harness.store.active)

        // Omitted rounds (nil) in StartPomodoroIntent starts a 17-minute single focus round without clamping.
        let (validated, prepared) = try StartPomodoroIntent.prepareValidated(
            focusMinutes: 17, restMinutes: nil, rounds: nil,
            longRestMinutes: nil, longRestEvery: nil,
            appGroupID: nil, requestID: nil,
            saved: .standard,
            controller: harness.controller,
            selectionResolver: { _ in selection }
        )
        if case let .singleRound(cfg) = validated {
            XCTAssertEqual(cfg.focusMinutes, 17)
            XCTAssertEqual(cfg.rounds, 1)
        } else {
            XCTFail("Expected .singleRound")
        }
        let session = try FlintShortcutsRunner.start(prepared, confirmed: true, controller: harness.controller)
        XCTAssertEqual(session.plannedDuration, 17 * 60)
        XCTAssertNil(session.pomodoro)
    }

    func testRuleDeletionGuardPresentationCoversFiniteOpenEndedMixedUnavailableAndSleep() {
        let end = Date(timeIntervalSince1970: 1_800_003_600)
        let blocker = RuleDeletionBlockerItem(id: "sched-1", name: "Quiet hours ", phase: "Active schedule", endsAt: end, isOpenEnded: false)

        let allowed = RuleDeletionGuardPresentation(itemName: "Quiet hours ", itemType: "schedule", stableID: "sched-1", status: .allowed)
        XCTAssertEqual(allowed.actionLabel, "Delete Quiet hours")
        XCTAssertEqual(allowed.rowIdentifier, "delete.schedule.sched-1")

        let finite = RuleDeletionGuardPresentation(
            itemName: "Quiet hours ", itemType: "schedule", stableID: "sched-1",
            status: .blocked(blockers: [blocker], nextOpportunity: end, hasOpenEnded: false)
        )
        XCTAssertEqual(finite.actionLabel, "Why can’t I delete Quiet hours?")
        XCTAssertEqual(finite.heading, "Can’t delete Quiet hours")
        XCTAssertEqual(finite.reasonText, "Rules and groups can’t be deleted while protection is active.")
        XCTAssertEqual(finite.blockers.first?.displayLine, "Quiet hours · Active schedule")
        XCTAssertTrue(finite.nextOpportunityText?.contains("Nothing will be deleted automatically.") == true)

        let openEnded = RuleDeletionGuardPresentation(
            itemName: "Quiet hours", itemType: "schedule", stableID: "sched-1",
            status: .blocked(
                blockers: [.init(id: "sess", name: "Focus", phase: "Focus session", endsAt: nil, isOpenEnded: true)],
                nextOpportunity: nil, hasOpenEnded: true
            )
        )
        XCTAssertEqual(openEnded.nextOpportunityText, "Try again after the active focus session ends.")

        let mixed = RuleDeletionGuardPresentation(
            itemName: "Quiet hours", itemType: "schedule", stableID: "sched-1",
            status: .blocked(blockers: [blocker], nextOpportunity: end, hasOpenEnded: true)
        )
        XCTAssertTrue(mixed.nextOpportunityText?.hasPrefix("Try again once the focus session has ended and ") == true)
        XCTAssertTrue(mixed.nextOpportunityText?.hasSuffix(" has passed.") == true)

        let unknown = RuleDeletionGuardPresentation(
            itemName: "Quiet hours", itemType: "schedule", stableID: "sched-1", status: .unavailable
        )
        XCTAssertEqual(unknown.reasonText, "Flint can’t check protection right now. Nothing was deleted. Try again when protection is available.")
        XCTAssertNil(unknown.nextOpportunityText)

        let sleepOff = RuleDeletionGuardPresentation(
            itemName: "Morning Assist", itemType: "sleep", stableID: "morning",
            status: .blocked(blockers: [blocker], nextOpportunity: end, hasOpenEnded: false),
            customHeading: "Can’t turn off Morning Assist",
            customLead: "Turning this off would remove Morning Assist."
        )
        XCTAssertEqual(sleepOff.heading, "Can’t turn off Morning Assist")
        XCTAssertTrue(sleepOff.reasonText.hasPrefix("Turning this off would remove Morning Assist."))
    }

    func testStopSessionNoActiveCopyIsScopedToFocusSession() {
        XCTAssertEqual(FlintShortcutsError.noActiveSession.errorDescription, "No focus session is running right now.")
    }
}

// MARK: - Isolated Shortcut Boundary Harness

private final class ShortcutBoundaryHarness {
    let shield = ShortcutFakeShield()
    let web = ShortcutFakeWebRestrictions()
    let registrar = ShortcutFakeRegistrar()
    let store = ShortcutFakeStore()
    let suiteName: String
    let defaults: UserDefaults
    let ledgerDirectory: URL
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var monotonic: TimeInterval = 50_000
    var boot: String? = "boot-boundary"
    var ledgerMarker: Date?
    var passTerminateCalls = 0
    var passReleaseCalls = 0
    var passResumeCalls = 0
    var failPassAfterCommit = false

    init() throws {
        suiteName = "flint.tests.shortcutBoundary.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        ledgerDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-shortcut-boundary-\(UUID().uuidString)", isDirectory: true)
    }

    func ledger() -> FlintProtectionLedger {
        FlintProtectionLedger(directory: ledgerDirectory, clock: flintClock,
                              initializedMarker: { [unowned self] in self.ledgerMarker },
                              setInitializedMarker: { [unowned self] in self.ledgerMarker = $0 },
                              migrate: { state, now in state.importLegacyPass(.absent, at: now) })
    }

    func ledgerBytes() throws -> Data {
        try Data(contentsOf: ledgerDirectory.appendingPathComponent("ledger.json"))
    }

    func makeEmergencyPassController() -> FlintEmergencyPassController {
        enum PassInjectedError: Error { case failRelease }
        return FlintEmergencyPassController(environment: .init(
            ledger: { [unowned self] in self.ledger() },
            clock: flintClock,
            scope: { [unowned self] _, _ in
                let sessions = self.store.active.map { [$0] } ?? []
                return FlintPassScope(revision: "scope-\(sessions.map(\.id).joined())",
                                      sessions: sessions, rules: [], stores: sessions.isEmpty ? [] : ["flint"])
            },
            registerCarrier: { _, _, _ in },
            stopCarrier: { _ in },
            terminate: { [unowned self] sessions, acceptedAt in
                self.passTerminateCalls += 1
                for session in sessions {
                    guard self.controller.endCommittedEmergencyPass(session, at: acceptedAt) else {
                        throw FlintEmergencyPassError.applying
                    }
                }
            },
            release: { [unowned self] _ in
                self.passReleaseCalls += 1
            },
            resume: { [unowned self] _, _ in
                self.passResumeCalls += 1
            },
            emit: { _ in },
            afterCommit: { [unowned self] in
                if self.failPassAfterCommit { throw PassInjectedError.failRelease }
            }
        ))
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: ledgerDirectory)
        defaults.removePersistentDomain(forName: suiteName)
    }

    var flintClock: FlintClock {
        FlintClock(
            now: { [unowned self] in self.now },
            monotonic: { [unowned self] in self.monotonic },
            bootSessionID: { [unowned self] in self.boot },
            calendar: {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone(secondsFromGMT: 0)!
                return cal
            }
        )
    }

    var controller: FlintSessionController {
        let store = self.store
        let defaults = self.defaults
        let directory = self.ledgerDirectory
        let clock = self.flintClock
        return FlintSessionController(environment: FlintSessionEnvironment(
            store: { store },
            shield: shield,
            webRestrictions: web,
            registrar: registrar,
            isAuthorized: { true },
            clock: clock,
            healthDefaults: { defaults },
            ledger: { [unowned self] in self.ledger() },
            publishStatus: {},
            transitionLock: { FlintSessionTransitionLock(directory: directory, timeout: 0.2) },
            monitorLockTimeout: 1,
            wait: { _ in },
            reconcileEmergencyPass: { true },
            prepareNewSession: { _ in .success(()) },
            recoveryGate: { .enforcing },
            captureRemovalGuard: { false },
            reconcileRemovalGuard: {}
        ))
    }
}

private final class ShortcutFakeWebRestrictions: FlintSessionWebRestricting {
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}

private final class ShortcutFakeShield: FlintSessionShielding {
    var applyCount = 0
    var clearCount = 0

    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts {
        FlintSelectionCounts(
            applications: max(1, selection.applicationTokens.count),
            categories: selection.categoryTokens.count,
            webDomains: selection.webDomainTokens.count
        )
    }
    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets {
        FlintSessionTargets(applications: ["A"])
    }
    func fingerprint(of selection: FamilyActivitySelection) -> String { "A" }
    func applyBlockList(_ selection: FamilyActivitySelection) throws { applyCount += 1 }
    func clear() { clearCount += 1 }
    func retainsAppliedSettings() -> Bool { false }
}

private final class ShortcutFakeRegistrar: FlintSessionActivityRegistering {
    var started: [String] = []
    var stopped: [String] = []
    var registered: Set<String> = []

    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        started.append(name)
        registered.insert(name)
    }

    func stopMonitoring(_ names: [String]) {
        stopped += names
        registered.subtract(names)
    }

    func registeredActivityNames() -> Set<String> { registered }
}

private final class ShortcutFakeStore: FlintSessionStateStoring {
    var active: FlintActiveSession?
    var selection: FamilyActivitySelection?
    var sessionSelections: [String: FamilyActivitySelection] = [:]

    func loadActiveSession() -> FlintActiveSession? { active }
    func hasActiveSessionRecord() -> Bool { active != nil }
    func saveActiveSession(_ session: FlintActiveSession) { active = session }
    func clearActiveSession() { active = nil }
    func saveSelection(_ selection: FamilyActivitySelection) { self.selection = selection }
    func loadSelection() -> FamilyActivitySelection? { selection }
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {
        sessionSelections[sessionID] = selection
    }
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? { sessionSelections[sessionID] }
    func clearSessionSelection() { sessionSelections.removeAll() }
    func isProtectionStateReadable() -> Bool { true }
}
#endif
