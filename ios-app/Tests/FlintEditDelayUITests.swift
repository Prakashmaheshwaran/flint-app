import XCTest
import SwiftUI
import UIKit
@testable import Flint
@testable import FlintCore

/// SwiftUI view-hosting, accessibility, formatting, and fixture tests for Voluntary Edit Delay UI.
/// Verifies 375pt Light/Dark Default & AX5 layout bounds, transition-only VoiceOver announcements,
/// and all `EditDelayPreviewFixture` scenarios (`ED-S01..ED-S04`).
@MainActor
final class FlintEditDelayUITests: XCTestCase {

    func testFormattingAndSpokenCopy() {
        XCTAssertEqual(FlintEditDelayFormatting.displayRemaining(0), "0s")
        XCTAssertEqual(FlintEditDelayFormatting.displayRemaining(42), "42s")
        XCTAssertEqual(FlintEditDelayFormatting.displayRemaining(15 * 60), "15m")
        XCTAssertEqual(FlintEditDelayFormatting.displayRemaining(3_600), "1h")
        XCTAssertEqual(FlintEditDelayFormatting.displayRemaining(4 * 3_600 + 12 * 60), "4h 12m")

        XCTAssertEqual(FlintEditDelayFormatting.spokenRemaining(0), "less than a second")
        XCTAssertEqual(FlintEditDelayFormatting.spokenRemaining(30), "30 seconds")
        XCTAssertEqual(FlintEditDelayFormatting.spokenRemaining(60), "1 minute")
        XCTAssertEqual(FlintEditDelayFormatting.spokenRemaining(42 * 60), "42 minutes")
        XCTAssertEqual(FlintEditDelayFormatting.spokenRemaining(3_600), "1 hour")
        XCTAssertEqual(FlintEditDelayFormatting.spokenRemaining(4 * 3_600 + 12 * 60), "4 hours and 12 minutes")
    }

    func testVoiceOverAnnouncementTrackerFiresOnlyOnStateTransitions() {
        var tracker = FlintEditDelayAnnouncementTracker()
        XCTAssertEqual(
            tracker.announcement(for: .started(ruleName: "Bedtime", durationSeconds: 3_600)),
            "Edit Delay started for Bedtime. Ready in 1 hour."
        )
        // Re-evaluating identical state produces nil (no announcement spam on timer ticks).
        XCTAssertNil(tracker.announcement(for: .started(ruleName: "Bedtime", durationSeconds: 3_600)))
        XCTAssertEqual(
            tracker.announcement(for: .deferredToActive(ruleName: "Bedtime")),
            "Pending change for Bedtime is waiting for the active block to end."
        )
        XCTAssertNil(tracker.announcement(for: .deferredToActive(ruleName: "Bedtime")))
        XCTAssertEqual(
            tracker.announcement(for: .deleteVetoed(ruleName: "Bedtime")),
            "Deletion of Bedtime is paused while an active block is running."
        )
        XCTAssertNil(tracker.announcement(for: .deleteVetoed(ruleName: "Bedtime")))
        XCTAssertEqual(
            tracker.announcement(for: .cancelled(ruleName: "Bedtime")),
            "Pending change for Bedtime cancelled."
        )
        XCTAssertEqual(
            tracker.announcement(for: .applied(ruleName: "Bedtime")),
            "Pending change for Bedtime applied."
        )
        XCTAssertEqual(
            tracker.announcement(for: .settingChanged("Edit Delay set to 1 hour.")),
            "Edit Delay set to 1 hour."
        )
        XCTAssertNil(tracker.announcement(for: .settingChanged("Edit Delay set to 1 hour.")))
    }

    func testPreviewFixtureLoadsAllTenScenarios() {
        let scenarios: [EditDelayPreviewFixture.Scenario] = [
            .off, .armed, .pending, .reboot, .pendingReduction,
            .overlap, .unavailableWritable, .unavailableUnwritable,
            .readyForHostDelete, .deleteVetoed
        ]
        for scenario in scenarios {
            let config = EditDelayPreviewFixture.load(arguments: ["-FlintUIPreviewEditDelay", scenario.rawValue])
            XCTAssertNotNil(config, "Expected fixture for \(scenario.rawValue)")
            XCTAssertEqual(config?.scenario, scenario)
        }
        XCTAssertNil(EditDelayPreviewFixture.load(arguments: []))
    }

    func testEditDelaySettingsViewFits375ptInLightDarkDefaultAndAX5() {
        let now = FlintLedgerInstant(clock: .system)
        let pendingSetting = FlintEditDelayPendingSetting(
            target: .off,
            anchor: FlintEditDelayAnchor(duration: 21_600, remainingSeconds: 4 * 3_600 + 12 * 60, instant: now)
        )
        let states: [(String, FlintEditDelayReadState, Bool)] = [
            ("off", .absent, true),
            ("armed", .loaded(FlintEditDelayConfig(duration: .hour1)), true),
            ("pendingReduction", .loaded(FlintEditDelayConfig(duration: .hours6, pendingChange: pendingSetting)), true),
            ("unavailableWritable", .unavailable, true),
            ("unavailableUnwritable", .unavailable, false)
        ]

        for (label, state, writable) in states {
            for scheme in [ColorScheme.light, .dark] {
                for size in [DynamicTypeSize.large, .accessibility5] {
                    let view = NavigationStack {
                        EditDelaySettingsView(initialState: state, storageWritable: writable)
                    }
                    .environment(\.colorScheme, scheme)
                    .environment(\.dynamicTypeSize, size)

                    let host = UIHostingController(rootView: view)
                    let target = CGSize(width: 375, height: 812)
                    host.view.frame = CGRect(origin: .zero, size: target)
                    host.view.setNeedsLayout()
                    host.view.layoutIfNeeded()
                    let fitting = host.sizeThatFits(in: CGSize(width: 375, height: UIView.layoutFittingExpandedSize.height))
                    XCTAssertLessThanOrEqual(fitting.width, 375.5, "Horizontal overflow in \(label) \(scheme) \(size)")
                    XCTAssertGreaterThan(fitting.height, 0, "Zero height in \(label) \(scheme) \(size)")
                }
            }
        }
    }

    func testPendingEditDelayCardFits375ptInLightDarkDefaultAndAX5() {
        let now = FlintLedgerInstant(clock: .system)
        let cards: [(String, FlintPendingEditDelay, Date?)] = [
            ("countingDown", FlintPendingEditDelay(
                action: .turnOff, baseRevision: 2, snapshot: Data("x".utf8), fingerprint: "fp1",
                anchor: FlintEditDelayAnchor(duration: 3_600, remainingSeconds: 42 * 60, instant: now),
                status: .countingDown
            ), nil),
            ("reboot", FlintPendingEditDelay(
                action: .turnOff, baseRevision: 2, snapshot: Data("x".utf8), fingerprint: "fp2",
                anchor: FlintEditDelayAnchor(duration: 86_400, remainingSeconds: 20 * 3_600, instant: now, reanchoredAfterReboot: true),
                status: .countingDown
            ), nil),
            ("overlap", FlintPendingEditDelay(
                action: .turnOff, baseRevision: 2, snapshot: Data("x".utf8), fingerprint: "fp3",
                anchor: FlintEditDelayAnchor(duration: 3_600, remainingSeconds: 0, instant: now),
                status: .deferredToActiveOccurrence
            ), now.wall.addingTimeInterval(30 * 60)),
            ("readyForHostDelete", FlintPendingEditDelay(
                action: .delete, baseRevision: 2, snapshot: nil, fingerprint: "fp4",
                anchor: FlintEditDelayAnchor(duration: 900, remainingSeconds: 0, instant: now),
                status: .readyForHostDelete
            ), nil),
            ("deleteVetoed", FlintPendingEditDelay(
                action: .delete, baseRevision: 2, snapshot: nil, fingerprint: "fp5",
                anchor: FlintEditDelayAnchor(duration: 900, remainingSeconds: 0, instant: now),
                status: .deleteVetoed
            ), nil)
        ]

        for (label, pending, activeEnd) in cards {
            for scheme in [ColorScheme.light, .dark] {
                for size in [DynamicTypeSize.large, .accessibility5] {
                    let view = PendingEditDelayCard(
                        ruleName: "Bedtime",
                        pending: pending,
                        activeOccurrenceEnd: activeEnd,
                        onCommitDelete: pending.status == .readyForHostDelete ? {} : nil,
                        onCancel: { true }
                    )
                    .padding(16)
                    .environment(\.colorScheme, scheme)
                    .environment(\.dynamicTypeSize, size)

                    let host = UIHostingController(rootView: view)
                    let fitting = host.sizeThatFits(in: CGSize(width: 375, height: UIView.layoutFittingExpandedSize.height))
                    XCTAssertLessThanOrEqual(fitting.width, 375.5, "Horizontal overflow in card \(label) \(scheme) \(size)")
                    XCTAssertGreaterThan(fitting.height, 44, "Card too small in \(label) \(scheme) \(size)")
                }
            }
        }
    }
}
