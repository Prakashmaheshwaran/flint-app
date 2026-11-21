import XCTest
@testable import FlintCore

final class FlintNfcSessionStarterTests: XCTestCase {

    private let genericFallback = "Couldn't start the session. Nothing was changed."

    func testRefusalMessagesForRequiredCasesAreSpecificAndDistinct() {
        let cases: [(String, FlintSessionError)] = [
            ("resumeProtectionFirst", .resumeProtectionFirst),
            ("capacityUnavailable", .capacityUnavailable(runningName: "Deep work", until: nil)),
            ("replacementWaiting", .replacementWaiting(remaining: 600)),
            ("notAuthorized", .notAuthorized),
            ("emptySelection", .emptySelection),
            ("armingFailed", .armingFailed(reason: "x"))
        ]

        var messages: [String] = []
        for (label, error) in cases {
            let message = FlintNfcSessionStarter.refusalMessage(for: error)
            XCTAssertFalse(message.isEmpty, "\(label) message should be non-empty")
            XCTAssertNotEqual(message, genericFallback, "\(label) must not use the generic fallback")
            messages.append(message)
        }

        XCTAssertEqual(Set(messages).count, messages.count, "Each required refusal case must produce a different message")
    }

    func testRefusalMessagesIncludeRequiredCaseData() {
        let capacity = FlintNfcSessionStarter.refusalMessage(
            for: .capacityUnavailable(runningName: "Deep work", until: nil)
        )
        XCTAssertTrue(capacity.contains("Deep work"), "capacityUnavailable must name the running session")

        let waiting = FlintNfcSessionStarter.refusalMessage(for: .replacementWaiting(remaining: 600))
        XCTAssertTrue(waiting.contains("10 minutes"), "replacementWaiting must state how long to wait in minutes")

        let tooMany = FlintNfcSessionStarter.refusalMessage(for: .tooManyTokens(count: 60, cap: 50))
        XCTAssertTrue(tooMany.contains("50"), "tooManyTokens must include the cap")
        XCTAssertNotEqual(tooMany, genericFallback)
        XCTAssertFalse(tooMany.isEmpty)

        let notAuthorized = FlintNfcSessionStarter.refusalMessage(for: .notAuthorized)
        let emptySelection = FlintNfcSessionStarter.refusalMessage(for: .emptySelection)
        XCTAssertNotEqual(notAuthorized, emptySelection, "Different errors must produce different messages")
    }

    func testDifferentErrorsNeverProduceTheSameStringPairwiseSample() {
        let sample: [FlintSessionError] = [
            .resumeProtectionFirst,
            .capacityUnavailable(runningName: "Deep work", until: nil),
            .replacementWaiting(remaining: 600),
            .notAuthorized,
            .emptySelection,
            .armingFailed(reason: "x"),
            .appGroupUnavailable,
            .needsFiniteEnd,
            .protectionStateUnavailable,
            .confirmInFlint
        ]

        let messages = sample.map { FlintNfcSessionStarter.refusalMessage(for: $0) }
        for message in messages {
            XCTAssertFalse(message.isEmpty)
            XCTAssertNotEqual(message, genericFallback)
        }

        for i in messages.indices {
            for j in messages.indices where i < j {
                XCTAssertNotEqual(
                    messages[i], messages[j],
                    "Different errors must not share a refusal message (\(sample[i]) vs \(sample[j]))"
                )
            }
        }
    }
}
