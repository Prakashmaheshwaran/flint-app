import XCTest
import FamilyControls
import ManagedSettings
@testable import FlintCore

/// The iOS NFC behaviour: the shared payload codec against the shared fixture vectors, the CRC-8
/// known answer, the full rejection matrix, token handling, and the coordinator's typed outcomes
/// (malformed -> refused, disabled -> never triggers, debounce -> duplicate tap).
final class FlintNfcPayloadTests: XCTestCase {

    /// Fixture hex is bytes, not text: decoding a hex string as UTF-8 would produce a 38-byte
    /// payload and every assertion below would fail on length instead of the behaviour under test.
    private func hexData(_ hex: String) -> Data {
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return data
    }

    // MARK: - Shared fixture vectors

    func testSharedVectorsRoundTrip() {
        let vectors: [(tokenHex: String, payloadHex: String)] = [
            ("000102030405060708090a0b0c0d0e0f", "01000102030405060708090a0b0c0d0e0f00ea"),
            ("101112131415161718191a1b1c1d1e1f", "01101112131415161718191a1b1c1d1e1f00bf"),
            ("ffffffffffffffffffffffffffffffff", "01ffffffffffffffffffffffffffffffff00c2"),
            ("00112233445566778899aabbccddeeff", "0100112233445566778899aabbccddeeff00ce"),
        ]
        for vector in vectors {
            guard let token = FlintNfcPayload.token(fromHex: vector.tokenHex) else {
                XCTFail("Invalid token hex in shared vector: \(vector.tokenHex)")
                continue
            }
            let payload = FlintNfcPayload.encode(token: token)
            XCTAssertEqual(FlintNfcPayload.hex(payload ?? Data()), vector.payloadHex)
        }
    }

    func testCRC8KnownAnswer() {
        // CRC-8/ATM: poly 0x07, init 0x00, no reflect, no xorout. Check value "123456789" -> 0xF4.
        XCTAssertEqual(FlintNfcPayload.crc8(Data("123456789".utf8)), 0xF4)
    }

    // MARK: - Rejection matrix (fail closed, never a silent unknown)

    func testDecodeRejections() {
        // Wrong length.
        XCTAssertEqual(FlintNfcPayload.decode(Data(count: 18)), .rejected(.wrongLength))
        // Unsupported version.
        var badVersion = hexData("01000102030405060708090a0b0c0d0e0f00ea")
        badVersion[0] = 0x02
        XCTAssertEqual(FlintNfcPayload.decode(badVersion), .rejected(.unsupportedVersion))
        // Bad CRC.
        var badCRC = hexData("01000102030405060708090a0b0c0d0e0f00ea")
        badCRC[18] ^= 0xFF
        XCTAssertEqual(FlintNfcPayload.decode(badCRC), .rejected(.badCRC))
        // All-zero token (19 bytes): version + 16 zero token bytes + flags 00 + CRC.
        let zeroTokenPayload = hexData("0100000000000000000000000000000000002a")
        XCTAssertEqual(FlintNfcPayload.decode(zeroTokenPayload), .rejected(.badToken))
        // Nil payload is malformed, never ok.
        XCTAssertEqual(FlintNfcPayload.decode(nil), .rejected(.wrongLength))
    }

    // MARK: - Token handling

    func testTokenHelpersRejectMalformedShapes() {
        XCTAssertNil(FlintNfcPayload.canonicaliseTokenHex("0"))
        XCTAssertNil(FlintNfcPayload.canonicaliseTokenHex("00000000000000000000000000000000"))
        XCTAssertEqual(FlintNfcPayload.canonicaliseTokenHex("000102030405060708090A0B0C0D0E0F"), "000102030405060708090a0b0c0d0e0f")
        XCTAssertEqual(FlintNfcPayload.canonicaliseTokenHex(" 000102030405060708090a0b0c0d0e0f "), "000102030405060708090a0b0c0d0e0f")
        XCTAssertEqual(FlintNfcPayload.scalarCount("Focus 2"), 7)
    }

    // MARK: - Coordinator outcomes

    private final class StubSessionStart: FlintNfcSessionStartPort {
        var startedCount = 0
        func start(groupId: String, alias: String, durationMinutes: Int, breakLevel: FlintNfcBreakLevel) -> FlintNfcStartResult {
            startedCount += 1
            return .started
        }
    }

    private func makeGroup() -> FlintAppGroup {
        FlintAppGroup(id: "group-target", name: "Work", selection: FamilyActivitySelection())
    }

    func testDisabledTagNeverTriggersASession() {
        let suiteName = "FlintNfcPayloadTests.\(UUID().uuidString)"
        guard let registry = FlintNfcRegistry(suiteName: suiteName) else {
            XCTFail("Could not open the NFC registry suite")
            return
        }
        let stub = StubSessionStart()
        let group = makeGroup()
        let coordinator = FlintNfcTriggerCoordinator(
            registry: registry, groups: { [group] }, session: stub, nowMs: { 0 })
        _ = try? registry.add(FlintNfcRegistration(tokenHex: "000102030405060708090a0b0c0d0e0f",
                                                    alias: "Bedtime", targetGroupId: "group-target",
                                                    durationMinutes: 25, breakLevel: .easy, enabled: false))
        let outcome = coordinator.handle(payload: hexData("01000102030405060708090a0b0c0d0e0f00ea"))
        XCTAssertEqual(outcome, .noOpDisabled)
        XCTAssertEqual(stub.startedCount, 0, "a disabled tag must never reach the session port")
    }

    func testMalformedPayloadRefusesBeforeRegistryLookup() {
        let suiteName = "FlintNfcPayloadTests.\(UUID().uuidString)"
        guard let registry = FlintNfcRegistry(suiteName: suiteName) else {
            XCTFail("Could not open the NFC registry suite")
            return
        }
        let stub = StubSessionStart()
        let group = makeGroup()
        let coordinator = FlintNfcTriggerCoordinator(
            registry: registry, groups: { [group] }, session: stub, nowMs: { 0 })
        let outcome = coordinator.handle(payload: Data([0x00, 0x01, 0x02]))
        XCTAssertEqual(outcome, .refusedMalformed)
        XCTAssertEqual(stub.startedCount, 0)
    }

    func testDebounceSuppressesRapidRetaps() throws {
        let suiteName = "FlintNfcPayloadTests.\(UUID().uuidString)"
        guard let registry = FlintNfcRegistry(suiteName: suiteName) else {
            XCTFail("Could not open the NFC registry suite")
            return
        }
        _ = try? registry.add(FlintNfcRegistration(tokenHex: "000102030405060708090a0b0c0d0e0f",
                                                    alias: "Bedtime", targetGroupId: "group-target",
                                                    durationMinutes: 25, breakLevel: .easy))
        let debounce = FlintNfcDebounce(windowMs: 2_000)
        var selection = FamilyActivitySelection()
        let token: ApplicationToken = try fictionalRuleToken("NFC")
        selection.applicationTokens = [token]
        let group = FlintAppGroup(id: "group-target", name: "Work", selection: selection)
        let coordinator = FlintNfcTriggerCoordinator(
            registry: registry, groups: { [group] }, session: StubSessionStart(), debounce: debounce, nowMs: { 0 })
        let payload = hexData("01000102030405060708090a0b0c0d0e0f00ea")
        // First tap reaches the session-start attempt and records debounce; the retap inside the window is a duplicate.
        XCTAssertEqual(coordinator.handle(payload: payload), .started("Bedtime"))
        XCTAssertEqual(coordinator.handle(payload: payload), .refusedDuplicateTap)
        XCTAssertEqual(debounce.isSuppressed("000102030405060708090a0b0c0d0e0f", nowMs: 1_000), true)
        XCTAssertEqual(debounce.isSuppressed("000102030405060708090a0b0c0d0e0f", nowMs: 2_000), false)
    }
}
