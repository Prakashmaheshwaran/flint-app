import SwiftUI
import UIKit
import XCTest
@testable import Flint
@testable import FlintCore

/// Unit, sanitization, storage fail-closed, ShieldCopy budget, Open-credit isolation,
/// privacy boundary, and 375pt AX5 SwiftUI layout tests for Wave 5 #1 (`SHN-U01..SHN-U08`).
final class FlintShieldReminderNoteTests: XCTestCase {
    private typealias Builder = FlintProtectionStatusBuilder
    private let now = Date(timeIntervalSince1970: 1_793_185_200) // 2026-10-28 11:00 UTC
    private let english = Locale(identifier: "en_GB")
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func makeIsolatedDefaults() throws -> (suite: String, defaults: UserDefaults) {
        let suite = "flint.tests.shieldReminderNote.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return (suite, defaults)
    }

    private func rule(_ id: String, name: String, tier: BreakLevel = .easy,
                      end: TimeInterval = 3600, enforcing: Bool = true) -> Builder.RuleInput {
        .init(id: id, kind: .recurringSchedule, displayName: name, tier: tier,
              armed: true, observed: true,
              currentWindow: DateInterval(start: now.addingTimeInterval(-60),
                                          end: now.addingTimeInterval(end)),
              enforcing: enforcing)
    }

    private func contributors(_ rules: [Builder.RuleInput] = [],
                              ongoingTier: BreakLevel? = nil,
                              uncertain: Bool = false,
                              available: Bool = true) -> FlintProtectionStatus.Contributors {
        let session = ongoingTier.map {
            Builder.SessionInput(.init(id: "ongoing", name: "Quiet time",
                startedAt: now.addingTimeInterval(-60), endsAt: nil, breakLevel: $0,
                monitorName: "fixture-monitor"), armed: true)
        }
        let inputs = Builder.Inputs(now: now, activeSession: session, rules: rules,
            authorized: true, pass: .init(eligibility: .available),
            timeIntegrity: .consistent, available: available)
        var coverage = Dictionary(uniqueKeysWithValues: rules.map {
            ($0.id, FlintProtectionStatus.TargetScope.only(["fixture-target"]))
        })
        if session != nil { coverage["ongoing"] = .only(["fixture-target"]) }
        if uncertain, let last = rules.last { coverage[last.id] = .unknown }
        return FlintProtectionStatus.contributors(for: "fixture-target", inputs: inputs,
                                                  coverageByCauseID: coverage)
    }

    private var midnight: Date { now.addingTimeInterval(13 * 3600) }

    private func preview(remaining: Int? = 3, cap: Int? = 3, blockedBy: FlintOpenCreditBlock? = nil,
                         grant: FlintOpenCreditGrant? = nil,
                         contributors: [FlintOpenCreditContributorKind] = [],
                         duration: TimeInterval? = 300) -> FlintOpenCreditPreview {
        .init(remaining: remaining, cap: cap, blockedBy: blockedBy, grant: grant,
              blockingContributors: contributors, duration: duration, resetAtEstimate: midnight,
              quotaZone: "UTC", timeUncertain: false)
    }

    private var liveGrant: FlintOpenCreditGrant {
        let restoration = FlintOpenCreditRestoration(kind: .application, encodedToken: Data(#"["app"]"#.utf8),
                                                     storeNames: ["flintO.open-a"])
        return FlintOpenCreditGrant(targetKey: restoration.targetKey, operationID: "op-shn",
            grantedAt: .init(wall: now, monotonic: 100, bootID: "boot"), deadline: now.addingTimeInterval(300),
            duration: 300, coveredCauses: ["open-a"], coveredFingerprints: ["open-a": "f"],
            coveredScopes: ["open-a": "s"], coveredCaps: ["open-a": 3],
            coveredActivities: ["open-a": "flint.openLimit.open-a"], restoration: restoration)
    }

    // MARK: - SHN-U01: Absent key defaults cleanly

    func testSHNU01_AbsentKeyReturnsDefaultNoteAndDefaultShieldCopy() throws {
        let (suite, defaults) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = FlintShieldReminderNoteStore(defaults: { defaults })
        XCTAssertNil(store.loadNote())
        XCTAssertEqual(store.readState(), .defaultNote)

        let shield = ShieldCopy(
            name: "Instagram",
            unit: .app,
            contributors: nil,
            now: now,
            reminderNote: store.loadNote(),
            locale: english,
            timeZone: utc
        )
        XCTAssertEqual(shield.subtitle, "Notice the reach, then let it pass.")
    }

    // MARK: - SHN-U02: Line breaks, tabs, control chars, bidi overrides, whitespace-only

    func testSHNU02_SanitizerNormalizesWhitespaceAndStripsControlAndBidiCharacters() {
        let dirty = "  \t Finish\r\nchapter\u{0007} 4\u{202E}   first.\u{2066}\u{200F}\n\u{2028}  "
        XCTAssertEqual(FlintShieldReminderNote.sanitize(dirty), "Finish chapter 4 first.")

        // All Unicode bidi overrides/isolates/marks stripped.
        let bidiOnly = "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{200E}\u{200F}\u{061C}"
        XCTAssertNil(FlintShieldReminderNote.sanitize(bidiOnly))

        // Whitespace and control-only inputs sanitize to nil.
        XCTAssertNil(FlintShieldReminderNote.sanitize("   \r\n\t\u{000B}\u{000C}\u{0085}\u{2029}  "))
        XCTAssertNil(FlintShieldReminderNote.sanitize("\u{0000}\u{0007}\u{001F}\u{007F}"))
        XCTAssertNil(FlintShieldReminderNote.sanitize(""))
    }

    // MARK: - SHN-U03: 70-grapheme boundary (with multi-scalar emoji) & 512-byte UTF-8 ceiling

    func testSHNU03_Enforces70GraphemeBoundaryAnd512ByteUTF8Ceiling() throws {
        let (suite, defaults) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FlintShieldReminderNoteStore(defaults: { defaults })

        // Exactly 70 graphemes including a multi-scalar ZWJ emoji ("👩‍💻").
        let exact70 = String(repeating: "a", count: 69) + "👩‍💻"
        XCTAssertEqual(exact70.count, 70)
        XCTAssertLessThanOrEqual(exact70.utf8.count, FlintShieldReminderNote.maxUTF8Bytes)
        let exactMeta = FlintShieldReminderNote.sanitizeWithMetadata(exact70)
        XCTAssertEqual(exactMeta.text, exact70)
        XCTAssertFalse(exactMeta.wasClipped)
        XCTAssertEqual(store.save(exact70), .saved(exact70))
        XCTAssertEqual(store.loadNote(), exact70)
        XCTAssertEqual(store.readState(), .custom(exact70))

        // 71 graphemes with ZWJ emoji at position 70 -> truncates cleanly at 70 without splitting emoji.
        let over71 = exact70 + "!"
        XCTAssertEqual(over71.count, 71)
        let clippedMeta = FlintShieldReminderNote.sanitizeWithMetadata(over71)
        XCTAssertEqual(clippedMeta.text, exact70)
        XCTAssertTrue(clippedMeta.wasClipped)
        XCTAssertEqual(clippedMeta.text?.count, 70)

        // Pathological combining-mark string (> 512 UTF-8 bytes despite 1 grapheme) fails closed to nil.
        let combiningBomb = "a" + String(repeating: "\u{0301}", count: 300)
        XCTAssertEqual(combiningBomb.count, 1)
        XCTAssertGreaterThan(combiningBomb.utf8.count, FlintShieldReminderNote.maxUTF8Bytes)
        XCTAssertNil(FlintShieldReminderNote.sanitize(combiningBomb))

        // Raw oversized payload stored directly in UserDefaults fails closed on loadNote() & readState().
        defaults.set(combiningBomb, forKey: FlintShieldReminderNoteStore.storageKey)
        XCTAssertNil(store.loadNote())
        XCTAssertEqual(store.readState(), .unavailable)
    }

    // MARK: - SHN-U04: Active cause + custom note within 90-char budget

    func testSHNU04_ActiveCauseAndDeadlineAppearFirstWithCustomNoteWithin90Chars() throws {
        let (suite, defaults) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FlintShieldReminderNoteStore(defaults: { defaults })
        XCTAssertEqual(store.save("Finish chapter 4 first."), .saved("Finish chapter 4 first."))

        let shield = ShieldCopy(
            name: "Instagram",
            unit: .app,
            contributors: contributors([rule("focus", name: "Focus", tier: .hardcore)]),
            now: now,
            reminderNote: store.loadNote(),
            locale: english,
            timeZone: utc
        )
        XCTAssertEqual(shield.subtitle, "Focus, until 12:00. Finish chapter 4 first.")
        XCTAssertLessThanOrEqual(shield.subtitle.count, 90)

        // Neutral shield uses the sanitized custom note directly.
        let neutralShield = ShieldCopy(
            name: "Instagram",
            unit: .app,
            contributors: nil,
            now: now,
            reminderNote: store.loadNote(),
            locale: english,
            timeZone: utc
        )
        XCTAssertEqual(neutralShield.subtitle, "Finish chapter 4 first.")
    }

    // MARK: - SHN-U05: Combined > 90 chars omits custom note and preserves complete cause + deadline

    func testSHNU05_Over90CharCombinedSubtitleOmitsNoteAndKeepsCompleteCauseAndDeadline() {
        let note65 = String(repeating: "x", count: 65)
        XCTAssertEqual(note65.count, 65)

        // Timed cause ("Morning Deep Work, until 12:00." = 31 chars; 31 + 1 + 65 = 97 > 90).
        let timed = ShieldCopy(
            name: "Instagram",
            unit: .app,
            contributors: contributors([rule("work", name: "Morning Deep Work", tier: .hardcore)]),
            now: now,
            reminderNote: note65,
            locale: english,
            timeZone: utc
        )
        XCTAssertEqual(timed.subtitle, "Morning Deep Work, until 12:00.")

        // Ongoing Easy ("Quiet time, until you stop." = 27 chars; 27 + 1 + 65 = 93 > 90).
        let ongoingEasy = ShieldCopy(
            name: "Instagram",
            unit: .app,
            contributors: contributors(ongoingTier: .easy),
            now: now,
            reminderNote: note65,
            locale: english,
            timeZone: utc
        )
        XCTAssertEqual(ongoingEasy.subtitle, "Quiet time, until you stop.")

        // Ongoing mixed ("Laser Focus and another rule are active." = 40 chars; 40 + 1 + 65 = 106 > 90).
        let ongoingMixed = ShieldCopy(
            name: "Instagram",
            unit: .app,
            contributors: contributors([rule("strict", name: "Laser Focus", tier: .hardcore)], ongoingTier: .easy),
            now: now,
            reminderNote: note65,
            locale: english,
            timeZone: utc
        )
        XCTAssertEqual(ongoingMixed.subtitle, "Laser Focus and another rule are active.")
    }

    // MARK: - SHN-U06: Open-credit shields ignore custom note; .notOpenLimited falls through

    func testSHNU06_OpenCreditStatesIgnoreCustomNoteWhileNotOpenLimitedFallsThrough() {
        let customNote = "Stay off feeds."
        let activeCause = contributors([rule("focus", name: "Focus", tier: .harder)])

        let nonFallthroughCases: [(ShieldCopy.OpenCredit, String)] = [
            (.target(preview(remaining: 2, cap: 3), passOnly: false), "2 of 3 credits left today"),
            (.target(preview(remaining: 1, cap: 3), passOnly: false), "Last credit today"),
            (.target(preview(remaining: 2, grant: liveGrant, duration: 250), passOnly: false),
             "Credit active for 4 more min · no extra credit used"),
            (.target(preview(remaining: 0, blockedBy: .exhausted), passOnly: false),
             "No credits left today · resets about 00:00"),
            (.target(preview(blockedBy: .otherContributor, contributors: [.session]), passOnly: false),
             "A focus session still blocks this app · no credit used"),
            (.categoryTarget, "Open credits work for individual apps — pick apps in Flint"),
            (.acceptanceDisabled, "Open credits aren't available yet"),
            (.target(preview(remaining: nil, blockedBy: .unavailable), passOnly: false),
             "Flint can't confirm your credits right now"),
        ]

        for (credit, expectedAppSubtitle) in nonFallthroughCases {
            for unit in [ShieldCopy.Unit.app, .site] {
                let copy = ShieldCopy(
                    name: unit == .app ? "Instagram" : "example.test",
                    unit: unit,
                    contributors: activeCause,
                    now: now,
                    openCredit: credit,
                    reminderNote: customNote,
                    locale: english,
                    timeZone: utc
                )
                XCTAssertFalse(copy.subtitle.contains(customNote), "Open-credit shield must never include custom note: \(copy.subtitle)")
                XCTAssertEqual(copy.primaryButtonLabel, "Go back")
                if unit == .app {
                    XCTAssertEqual(copy.subtitle, expectedAppSubtitle)
                }
            }
        }

        // Available credit still preserves secondary spend button label.
        let offered = ShieldCopy(
            name: "Instagram", unit: .app, contributors: activeCause, now: now,
            openCredit: .target(preview(remaining: 2, cap: 3, duration: 300), passOnly: false),
            reminderNote: customNote, locale: english, timeZone: utc
        )
        XCTAssertEqual(offered.secondaryButtonLabel, "Use one credit · 5 minutes")

        // `.notOpenLimited` falls through cleanly to active cause + custom note.
        let notOpenLimited = ShieldCopy(
            name: "Instagram", unit: .app, contributors: activeCause, now: now,
            openCredit: .target(preview(remaining: nil, cap: nil, blockedBy: .notOpenLimited), passOnly: false),
            reminderNote: customNote, locale: english, timeZone: utc
        )
        XCTAssertEqual(notOpenLimited.subtitle, "Focus, until 12:00. Stay off feeds.")
        XCTAssertNil(notOpenLimited.secondaryButtonLabel)
    }

    // MARK: - SHN-U07: Unavailable App Group and corrupt non-String payload fail closed

    func testSHNU07_UnavailableAppGroupAndCorruptPayloadsFailClosedAndClearRecovers() throws {
        // 1. Nil App Group defaults.
        let missingStore = FlintShieldReminderNoteStore(defaults: { nil })
        XCTAssertNil(missingStore.loadNote())
        XCTAssertEqual(missingStore.readState(), .unavailable)
        XCTAssertEqual(missingStore.save("Read a book."), .unavailable)
        XCTAssertFalse(missingStore.clear())
        XCTAssertFalse(missingStore.isStorageReachable)

        // 2. Corrupt non-String payloads (Data, Int) degrade loadNote() to nil and report .unavailable in Settings.
        let (suite, defaults) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FlintShieldReminderNoteStore(defaults: { defaults })

        for corrupt: Any in [Data([0xDE, 0xAD]), 42, ["not": "a string"]] {
            defaults.set(corrupt, forKey: FlintShieldReminderNoteStore.storageKey)
            XCTAssertNil(store.loadNote(), "Extension loadNote must fail closed to nil without mutating")
            XCTAssertNotNil(defaults.object(forKey: FlintShieldReminderNoteStore.storageKey),
                            "Extension loadNote must never mutate storage")
            XCTAssertEqual(store.readState(), .unavailable)

            // Host clear() removes the corrupt key cleanly and restores .defaultNote.
            XCTAssertTrue(store.clear())
            XCTAssertNil(defaults.object(forKey: FlintShieldReminderNoteStore.storageKey))
            XCTAssertEqual(store.readState(), .defaultNote)
        }

        // Saving blank/whitespace input removes the key cleanly.
        XCTAssertEqual(store.save("Keep going."), .saved("Keep going."))
        XCTAssertEqual(store.save("   \n\t  "), .clearedToDefault)
        XCTAssertNil(defaults.object(forKey: FlintShieldReminderNoteStore.storageKey))
        XCTAssertEqual(store.readState(), .defaultNote)
    }

    // MARK: - SHN-U08: Privacy boundary (CSV, widgets, Shortcuts, Focus Filter, zero logging, zero raw ember)

    func testSHNU08_PrivacyBoundaryCSVZeroExternalReadsAndZeroRawEmber() throws {
        let secretNote = "Private personal note"
        let (suite, defaults) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FlintShieldReminderNoteStore(defaults: { defaults })
        XCTAssertEqual(store.save(secretNote), .saved(secretNote))

        // 1. Focus history CSV export must never include the reminder note.
        let start = now.addingTimeInterval(-1_800)
        let events: [FlintHistoryEvent] = [
            FlintHistoryEvent(type: .started, session: "sess-1", at: start, timeZone: utc,
                              plannedEnd: now, tier: BreakLevel.hardcore.rawValue,
                              source: FlintSessionSource.manual.rawValue, name: "Deep Work"),
            FlintHistoryEvent(type: .completed, session: "sess-1", at: now, timeZone: utc)
        ]
        let snapshot = FlintHistorySnapshot(events: events, historyStart: start, availability: .value)
        let exported = FlintHistoryCSVExporter.export(snapshot, now: now, timeZone: utc)
        guard case let .ready(csv, _) = exported else {
            return XCTFail("Expected ready CSV export, got \(exported)")
        }
        XCTAssertFalse(csv.contains(secretNote), "CSV focus history must never contain the blocked-screen reminder note")

        // 2. Static boundary check: zero references to FlintShieldReminderNote* in Widgets, Glance, Shortcuts, FocusFilter, or Notifications.
        let iosAppRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let forbiddenDirs = [
            "Extensions/FlintWidgetsExtension",
            "GlanceShared",
            "Flint/Features/Shortcuts",
            "Flint/Features/FocusFilter",
        ]
        let fm = FileManager.default
        for relDir in forbiddenDirs {
            let dirURL = iosAppRoot.appendingPathComponent(relDir)
            guard let enumerator = fm.enumerator(at: dirURL, includingPropertiesForKeys: nil) else { continue }
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                let source = try String(contentsOf: fileURL, encoding: .utf8)
                XCTAssertFalse(source.contains("FlintShieldReminderNote"),
                               "Reminder note must never be referenced in \(relDir)/\(fileURL.lastPathComponent)")
                XCTAssertFalse(source.contains("shieldReminderNote"),
                               "Reminder note key must never be referenced in \(relDir)/\(fileURL.lastPathComponent)")
            }
        }

        // 3. Static check: zero raw `FlintBrand.ember` foregrounds and zero logging in ShieldReminderNoteSettingsView.swift & FlintShieldReminderNote.swift.
        let viewURL = iosAppRoot.appendingPathComponent("Flint/Features/Settings/ShieldReminderNoteSettingsView.swift")
        let viewSource = try String(contentsOf: viewURL, encoding: .utf8)
        let codeLines = viewSource
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        let rawEmberMatches = codeLines.components(separatedBy: "FlintBrand.ember")
            .dropFirst()
            .filter { !$0.hasPrefix("Text") && !$0.hasPrefix("Top") }
        XCTAssertTrue(rawEmberMatches.isEmpty, "ShieldReminderNoteSettingsView must have 0 raw FlintBrand.ember foregrounds")
        XCTAssertFalse(codeLines.contains("print("), "Reminder note UI must never log note text")
        XCTAssertFalse(codeLines.contains("os_log"), "Reminder note UI must never log note text")

        let coreURL = iosAppRoot.appendingPathComponent("Packages/FlintCore/Sources/FlintCore/FlintShieldReminderNote.swift")
        let coreSource = try String(contentsOf: coreURL, encoding: .utf8)
        XCTAssertFalse(coreSource.contains("print("), "Reminder note store must never log note text")
        XCTAssertFalse(coreSource.contains("Logger("), "Reminder note store must never log note text")
    }

    // MARK: - Announcement Tracker & 375pt Light/Dark Default+AX5 Hosting

    func testVoiceOverAnnouncementTrackerIsStrictlyTransitionOnly() {
        var tracker = ShieldReminderNoteAnnouncementTracker(initialCount: 0)
        XCTAssertNil(tracker.onDraftChanged(newCount: 1, wasClipped: false))
        XCTAssertNil(tracker.onDraftChanged(newCount: 59, wasClipped: false))
        XCTAssertEqual(tracker.onDraftChanged(newCount: 60, wasClipped: false), "10 characters remaining.")
        XCTAssertNil(tracker.onDraftChanged(newCount: 61, wasClipped: false))
        XCTAssertNil(tracker.onDraftChanged(newCount: 69, wasClipped: false))
        XCTAssertEqual(tracker.onDraftChanged(newCount: 70, wasClipped: false), "70-character limit reached.")
        XCTAssertNil(tracker.onDraftChanged(newCount: 70, wasClipped: false))
        XCTAssertEqual(tracker.onDraftChanged(newCount: 70, wasClipped: true), "Shortened to 70 characters.")
        XCTAssertEqual(ShieldReminderNoteAnnouncementTracker.saveAnnouncement(savedCustom: true), "Blocked screen note saved.")
        XCTAssertEqual(ShieldReminderNoteAnnouncementTracker.saveAnnouncement(savedCustom: false), "Blocked screen note reset to default.")
        XCTAssertEqual(ShieldReminderNoteAnnouncementTracker.resetAnnouncement, "Blocked screen note reset to default.")
    }

    @MainActor
    func testShieldReminderNoteSettingsViewFits375ptLightDarkDefaultAndAX5() throws {
        let (suite, defaults) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FlintShieldReminderNoteStore(defaults: { defaults })

        let states: [(String, FlintShieldReminderNoteReadState, Bool)] = [
            ("default", .defaultNote, true),
            ("nearLimit", .custom("Take a slow breath, close this app, and get back to chapter 4 right."), true),
            ("unavailable", .unavailable, false),
        ]

        for (label, state, writable) in states {
            let view = NavigationStack {
                ShieldReminderNoteSettingsView(store: store, initialState: state, storageWritable: writable)
            }
            for scheme in [ColorScheme.light, .dark] {
                for typeSize in [DynamicTypeSize.large, .accessibility5] {
                    let host = UIHostingController(
                        rootView: view
                            .environment(\.colorScheme, scheme)
                            .environment(\.dynamicTypeSize, typeSize)
                    )
                    let size = host.sizeThatFits(in: CGSize(width: 375, height: 812))
                    XCTAssertLessThanOrEqual(size.width, 375.5,
                                             "ShieldReminderNoteSettingsView (\(label)) must not overflow 375pt (\(scheme), \(typeSize))")
                    XCTAssertGreaterThan(size.height, 200)
                }
            }
        }
    }
}
