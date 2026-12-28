import XCTest
import SwiftUI
import FamilyControls
import FlintCore
@testable import Flint

@MainActor
final class TodayProtectionPillTests: XCTestCase {
    func testRelaunchRevocationAndRegrant() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let report = FlintArmingHealth.DomainReport(enabled: 1, attempted: 1, armed: 1,
            failures: [], updatedAt: now, observedActivities: ["a"])
        let health = FlintArmingHealth(domains: ["schedules": report])
        func label(_ authorized: Bool, _ date: Date?, names: [String] = ["a"]) -> String {
            let observation = date.map {
                FlintProtectionObservation(observedAt: $0, trigger: .launch, domains: health.domains)
            }
            return TodayView.protectionPill(authorized: authorized, enabledNames: names,
                health: health, observation: observation, at: now).text
        }

        XCTAssertEqual(label(true, nil), "Not verified")
        XCTAssertEqual(label(false, now), "Setup needed")
        XCTAssertEqual(label(true, now.addingTimeInterval(-86_401)), "Not verified")
        XCTAssertEqual(label(true, now.addingTimeInterval(1)), "Not verified")
        XCTAssertEqual(label(true, now, names: ["a", "b"]), "Not verified")
        XCTAssertEqual(label(true, now), "1 schedule enabled")
        XCTAssertEqual(label(true, now, names: []), "No enabled schedules")
    }

    func testForegroundAuthorizationAndRefreshedEvidence() throws {
        var approved = true
        let auth = AuthorizationModel(readStatus: { approved ? .approved : .denied }, request: {})
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let report = FlintArmingHealth.DomainReport(enabled: 2, attempted: 2, armed: 2,
            failures: [], updatedAt: now, observedActivities: ["a", "b"])
        let health = FlintArmingHealth(domains: ["schedules": report])
        let fresh = FlintProtectionObservation(observedAt: now, trigger: .foreground, domains: health.domains)
        var observation: FlintProtectionObservation? = fresh
        var loads = 0
        func load() -> TodayView.Evidence {
            loads += 1
            return (health, observation)
        }
        func foreground() throws -> String {
            let evidence = try XCTUnwrap(TodayView.handleScenePhase(.active, auth: auth, load: load))
            return TodayView.protectionPill(authorized: auth.status == .approved,
                enabledNames: ["a", "b"], health: evidence.health, observation: evidence.observation, at: now).text
        }
        XCTAssertEqual(try foreground(), "2 schedules enabled")
        approved = false
        XCTAssertNil(TodayView.handleScenePhase(.inactive, auth: auth, load: load))
        XCTAssertNil(TodayView.handleScenePhase(.background, auth: auth, load: load))
        XCTAssertEqual(auth.status, .approved)
        XCTAssertEqual(loads, 1)
        XCTAssertEqual(try foreground(), "Setup needed")
        approved = true
        observation = nil
        let missing = try foreground()
        XCTAssertEqual(missing, "Not verified")
        XCTAssertEqual(TodayView.spokenStatus(missing), "Schedule protection not verified.")
        observation = fresh
        XCTAssertEqual(try foreground(), "2 schedules enabled")
        XCTAssertEqual(loads, 4)
    }

    func testStatusWrapsAtAccessibility5() {
        let pill = TodayView.protectionPill(authorized: true, enabledNames: [],
            health: FlintArmingHealth(), observation: nil, at: Date())
        let host = UIHostingController(rootView: TodayView.statusLabel(pill).dynamicTypeSize(.accessibility5))
        let wide = host.sizeThatFits(in: CGSize(width: 800, height: 1000))
        let narrow = host.sizeThatFits(in: CGSize(width: 240, height: 1000))
        XCTAssertLessThanOrEqual(narrow.width, 240)
        XCTAssertGreaterThan(narrow.height, wide.height)
    }

    func testFailureTakesPriorityOverMissingEvidence() {
        let now = Date()
        let report = FlintArmingHealth.DomainReport(enabled: 1, attempted: 1, armed: 0,
            failures: [.init(activityName: "other", reason: "Unavailable")], updatedAt: now)
        let health = FlintArmingHealth(domains: ["limits": report])
        XCTAssertEqual(TodayView.protectionPill(authorized: true, enabledNames: ["a"],
            health: health, observation: nil, at: now).text, "Needs attention")
    }

    func testEmergencyPassRecoveryOverridesEnabledPillWhenAuthorized() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let report = FlintArmingHealth.DomainReport(enabled: 1, attempted: 1, armed: 1,
            failures: [], updatedAt: now, observedActivities: ["a"])
        let health = FlintArmingHealth(domains: ["schedules": report])
        let obs = FlintProtectionObservation(observedAt: now, trigger: .foreground, domains: health.domains)

        let recovering = TodayView.protectionPill(
            authorized: true,
            enabledNames: ["a"],
            health: health,
            observation: obs,
            at: now,
            recoveryGate: .suspended(until: now.addingTimeInterval(3600))
        )
        XCTAssertEqual(recovering.text, "Recovery active")
        XCTAssertEqual(TodayView.spokenStatus(recovering.text), "Protection suspended for recovery.")

        // Revoked authorization still takes precedence over recovery.
        let revokedDuringRecovery = TodayView.protectionPill(
            authorized: false,
            enabledNames: ["a"],
            health: health,
            observation: obs,
            at: now,
            recoveryGate: .suspended(until: now.addingTimeInterval(3600))
        )
        XCTAssertEqual(revokedDuringRecovery.text, "Setup needed")

        // An unreadable recovery ledger must render an explicit unknown state rather than
        // falling back to an enforcing enabled-schedules pill.
        let unavailable = TodayView.protectionPill(
            authorized: true,
            enabledNames: ["a"],
            health: health,
            observation: obs,
            at: now,
            recoveryGate: .unavailable
        )
        XCTAssertEqual(unavailable.text, "State unavailable")
        XCTAssertEqual(TodayView.spokenStatus(unavailable.text), "Protection state unavailable.")

        let revokedWhileUnavailable = TodayView.protectionPill(
            authorized: false,
            enabledNames: ["a"],
            health: health,
            observation: obs,
            at: now,
            recoveryGate: .unavailable
        )
        XCTAssertEqual(revokedWhileUnavailable.text, "Setup needed")
    }
}
