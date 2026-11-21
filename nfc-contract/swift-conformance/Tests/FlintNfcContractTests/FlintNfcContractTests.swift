//
//  FlintNfcContractTests.swift
//  S2 Swift conformance — 27 test methods
//
//  STATUS: NOT COMPILED / NOT EXECUTED on the authoring host (Windows, no Swift toolchain).
//  See ../RUN-ON-MAC.md for the exact commands to execute this on macOS.
//

import XCTest
@testable import FlintNfcContract

final class FlintNfcContractTests: XCTestCase {

    // Shared fixture vectors — must equal nfc-contract/payload-vectors.txt.
    private let fixtures: [(String, String)] = [
        ("000102030405060708090a0b0c0d0e0f", "01000102030405060708090a0b0c0d0e0f00ea"),
        ("101112131415161718191a1b1c1d1e1f", "01101112131415161718191a1b1c1d1e1f00bf"),
        ("ffffffffffffffffffffffffffffffff", "01ffffffffffffffffffffffffffffffff00c2"),
        ("00112233445566778899aabbccddeeff", "0100112233445566778899aabbccddeeff00ce"),
    ]

    private func data(hex: String) -> Data {
        var out = Data(capacity: hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let n = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<n], radix: 16)!)
            i = n
        }
        return out
    }

    private var tokenA: Data { data(hex: "000102030405060708090a0b0c0d0e0f") }
    private var tokenB: Data { data(hex: "101112131415161718191a1b1c1d1e1f") }

    private func registration(_ token: Data, _ alias: String, _ target: String,
                              enabled: Bool = true) -> FlintNfcContract.Registration {
        FlintNfcContract.Registration(
            tokenHex: FlintNfcContract.hex(token), alias: alias, targetId: target,
            durationMinutes: 25, breakLevel: "easy", enabled: enabled,
            createdAtMs: 1_700_000_000_000
        )
    }

    // MARK: 1–4 payload + fixtures

    func test01_FixturesMatchReference() {
        for (tokenHex, payloadHex) in fixtures {
            let encoded = FlintNfcContract.encode(token: data(hex: tokenHex))
            XCTAssertEqual(FlintNfcContract.hex(encoded!), payloadHex)
        }
    }

    func test02_PayloadLayout() {
        let enc = FlintNfcContract.encode(token: tokenA)!
        XCTAssertEqual(enc.count, 19)
        XCTAssertEqual(enc[0], 0x01)
        XCTAssertEqual(FlintNfcContract.hex(enc.subdata(in: 1..<17)), FlintNfcContract.hex(tokenA))
        XCTAssertEqual(enc[17], 0x00)
        XCTAssertEqual(enc[18], FlintNfcContract.crc8(enc, offset: 0, length: 18))
    }

    func test03_DecodeRoundTrip() {
        let enc = FlintNfcContract.encode(token: tokenA)!
        guard case .ok(let decoded) = FlintNfcContract.decode(enc) else {
            return XCTFail("valid payload rejected")
        }
        XCTAssertEqual(FlintNfcContract.hex(decoded.token), FlintNfcContract.hex(tokenA))
    }

    func test04_VersionRejected() {
        var v2 = FlintNfcContract.encode(token: tokenA)!
        v2[0] = 0x02
        v2[18] = FlintNfcContract.crc8(v2, offset: 0, length: 18)
        guard case .rejected(let reason) = FlintNfcContract.decode(v2) else {
            return XCTFail("v2 accepted")
        }
        XCTAssertEqual(reason, .unsupportedVersion)
    }

    // MARK: 5–9 CRC + corruption

    func test05_CRCKnownAnswer() {
        let check = Data("123456789".utf8)
        XCTAssertEqual(FlintNfcContract.crc8(check, offset: 0, length: 9), 0xF4)
    }

    func test06_CRCEmptyIsInit() {
        XCTAssertEqual(FlintNfcContract.crc8(Data(), offset: 0, length: 0), 0x00)
    }

    func test07_CRCTableMatchesBitwise() {
        let check = Data("123456789".utf8)
        XCTAssertEqual(FlintNfcContract.crc8Table(check, offset: 0, length: 9),
                       FlintNfcContract.crc8(check, offset: 0, length: 9))
        for v in 0...255 {
            let b = Data([UInt8(v)])
            XCTAssertEqual(FlintNfcContract.crc8Table(b), FlintNfcContract.crc8(b), "byte \(v)")
        }
    }

    func test08_SingleBitCorruptionRejected() {
        let good = FlintNfcContract.encode(token: tokenA)!
        for bit in 0..<(19 * 8) {
            var bad = good
            bad[bit / 8] ^= UInt8(1 << (bit % 8))
            if case .ok = FlintNfcContract.decode(bad) {
                XCTFail("bit \(bit) corruption accepted")
            }
        }
    }

    func test09_TruncationRejected() {
        let good = FlintNfcContract.encode(token: tokenA)!
        for len in 0...30 where len != 19 {
            if case .ok = FlintNfcContract.decode(good.prefix(len)) {
                XCTFail("length \(len) accepted")
            }
        }
    }

    // MARK: 10–14 identifiers + Unicode

    func test10_AllZeroTokenRejected() {
        var raw = Data(count: 19)
        raw[0] = 0x01
        raw[18] = FlintNfcContract.crc8(raw, offset: 0, length: 18)
        guard case .rejected(let reason) = FlintNfcContract.decode(raw) else {
            return XCTFail("all-zero token accepted")
        }
        XCTAssertEqual(reason, .badToken)
    }

    func test11_FlagsIgnored() {
        var flagged = FlintNfcContract.encode(token: tokenA)!
        flagged[17] = 0x01
        flagged[18] = FlintNfcContract.crc8(flagged, offset: 0, length: 18)
        guard case .ok = FlintNfcContract.decode(flagged) else {
            return XCTFail("nonzero flags should be tolerated by v1 readers")
        }
    }

    func test12_ScalarCounting() {
        XCTAssertEqual(FlintNfcContract.scalarCount("Bedroom"), 7)
        XCTAssertEqual(FlintNfcContract.scalarCount("🌙"), 1)
        XCTAssertEqual(FlintNfcContract.scalarCount("\u{1D11E}"), 1)
        XCTAssertEqual(FlintNfcContract.scalarCount("e\u{0301}"), 2)
        XCTAssertEqual(FlintNfcContract.scalarCount(String(repeating: "a", count: 64)), 64)
    }

    func test13_SixtyFourScalarsThatAreSixtyFiveUTF16UnitsAccepted() {
        let alias = String(repeating: "a", count: 63) + "🌙"
        XCTAssertEqual(alias.utf16.count, 65)                       // a UTF-16 limit would wrongly reject
        XCTAssertEqual(FlintNfcContract.scalarCount(alias), 64)
        XCTAssertNil(FlintNfcContract.validate(registration(tokenA, alias, "g1")))
    }

    func test14_SixtyFiveScalarsRejected() {
        let alias = String(repeating: "a", count: 64) + "🌙"
        XCTAssertEqual(FlintNfcContract.validate(registration(tokenA, alias, "g1")), .aliasTooLong)
    }

    func test15_ControlCharactersRejected() {
        XCTAssertEqual(FlintNfcContract.validate(registration(tokenA, "bed\nroom", "g1")), .aliasControlChars)
        XCTAssertEqual(FlintNfcContract.validate(registration(tokenA, "bed\u{0}room", "g1")), .aliasControlChars)
        XCTAssertEqual(FlintNfcContract.validate(registration(tokenA, "bed\u{7F}room", "g1")), .aliasControlChars)
    }

    func test16_CombiningAndSupplementaryAccepted() {
        XCTAssertNil(FlintNfcContract.validate(registration(tokenA, "e\u{0301}tude", "g1")))
        XCTAssertNil(FlintNfcContract.validate(registration(tokenA, "\u{1D11E} Study", "g1")))
    }

    // MARK: 17–19 debounce

    func test17_DebounceBoundaries() {
        let d = FlintNfcContract.Debounce(windowMs: 2000)
        XCTAssertFalse(d.isSuppressed("k", nowMs: 0))
        d.record("k", nowMs: 0)
        XCTAssertTrue(d.isSuppressed("k", nowMs: 1999))
        XCTAssertFalse(d.isSuppressed("k", nowMs: 2000))
        XCTAssertFalse(d.isSuppressed("k", nowMs: 2001))
        XCTAssertFalse(d.isSuppressed("other", nowMs: 1999))
    }

    func test18_SuppressionDoesNotSlide() {
        let d = FlintNfcContract.Debounce(windowMs: 2000)
        d.record("k", nowMs: 0)
        _ = d.isSuppressed("k", nowMs: 1999)
        XCTAssertFalse(d.isSuppressed("k", nowMs: 2001))
    }

    func test19_BackwardsClockStillSuppresses() {
        let d = FlintNfcContract.Debounce(windowMs: 2000)
        d.record("k", nowMs: 10_000)
        XCTAssertTrue(d.isSuppressed("k", nowMs: 9_000))
    }

    // MARK: 20–23 O2 dual-field

    func test20_KnownSourceRoundTrip() {
        let v = FlintNfcContract.decodeAuthoritySource(source: "manual", sourceWire: nil)
        XCTAssertEqual(v?.typed, .manual)
        XCTAssertNil(v?.sourceWireField)
        XCTAssertEqual(v?.sourceField, "manual")
    }

    func test21_FutureSourcePreserved() {
        let v = FlintNfcContract.decodeAuthoritySource(source: "unknown", sourceWire: "gesture_2027")
        XCTAssertEqual(v?.typed, .unknown)
        XCTAssertEqual(v?.sourceWireField, "gesture_2027")
        XCTAssertEqual(v?.provenance, "gesture_2027")
    }

    func test22_FutureSourceRoundTripIsLossless() {
        guard let first = FlintNfcContract.decodeAuthoritySource(source: "unknown", sourceWire: "gesture_2027"),
              let second = FlintNfcContract.decodeAuthoritySource(source: first.sourceField,
                                                                 sourceWire: first.sourceWireField) else {
            return XCTFail("round trip failed")
        }
        XCTAssertEqual(second.provenance, "gesture_2027")
        XCTAssertEqual(second.typed, .unknown)
    }

    func test23_InconsistentAndMalformedRejected() {
        XCTAssertNil(FlintNfcContract.decodeAuthoritySource(source: "manual", sourceWire: "gesture_2027"))
        XCTAssertNil(FlintNfcContract.decodeAuthoritySource(source: "shortcut", sourceWire: "manual"))
        XCTAssertNil(FlintNfcContract.decodeAuthoritySource(source: "NFC", sourceWire: nil))
        XCTAssertNil(FlintNfcContract.decodeAuthoritySource(source: "", sourceWire: nil))
        XCTAssertNil(FlintNfcContract.decodeAuthoritySource(source: "unknown", sourceWire: "9nfc"))
    }

    func test24_LegacyRecordsUnchanged() {
        for s in ["manual", "preset", "shortcut", "pomodoro", "focus_filter", "legacy", "unknown"] {
            let v = FlintNfcContract.decodeAuthoritySource(source: s, sourceWire: nil)
            XCTAssertNotNil(v, s)
            XCTAssertNil(v?.sourceWireField, s)
            XCTAssertEqual(v?.sourceField, s)
        }
    }

    // MARK: 25–27 registry + resolver

    func test25_RegistrationSerializationRoundTrip() throws {
        let reg = FlintNfcContract.Registry()
        try reg.add(registration(tokenA, "Bedroom | Sleep", "group-1"))
        try reg.add(registration(tokenB, "Desk", "group-2", enabled: false))

        let restored = try FlintNfcContract.Registry.deserialise(reg.serialise())
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(restored.get(FlintNfcContract.hex(tokenA))?.alias, "Bedroom | Sleep")
        XCTAssertEqual(restored.get(FlintNfcContract.hex(tokenB))?.enabled, false)
        XCTAssertEqual(restored.get(FlintNfcContract.hex(tokenA))?.schemaVersion, 2)
    }

    func test26_ResolverExecuteAndUnknown() {
        let reg = FlintNfcContract.Registry()
        try? reg.add(registration(tokenA, "Bedroom", "group-1"))
        let pa = FlintNfcContract.encode(token: tokenA)!
        let pb = FlintNfcContract.encode(token: tokenB)!

        XCTAssertEqual(FlintNfcContract.resolve(payload: pa, registry: reg,
                                                targetExists: { $0 == "group-1" },
                                                sessionActive: false,
                                                debounce: FlintNfcContract.Debounce(windowMs: 2000),
                                                nowMs: 0), .execute)

        XCTAssertEqual(FlintNfcContract.resolve(payload: pb, registry: reg,
                                                targetExists: { $0 == "group-1" },
                                                sessionActive: false,
                                                debounce: FlintNfcContract.Debounce(windowMs: 2000),
                                                nowMs: 0), .noopUnknown)
    }

    func test27_ResolverMalformedDeletedAndDebounce() {
        let reg = FlintNfcContract.Registry()
        try? reg.add(registration(tokenA, "Bedroom", "group-1"))
        let pa = FlintNfcContract.encode(token: tokenA)!

        XCTAssertEqual(FlintNfcContract.resolve(payload: Data([0, 1, 2]), registry: reg,
                                                targetExists: { _ in true }, sessionActive: false,
                                                debounce: nil, nowMs: 0), .rejectMalformed)

        XCTAssertEqual(FlintNfcContract.resolve(payload: pa, registry: reg,
                                                targetExists: { _ in false }, sessionActive: false,
                                                debounce: nil, nowMs: 0), .noopDeletedTarget)

        let d = FlintNfcContract.Debounce(windowMs: 2000)
        _ = FlintNfcContract.resolve(payload: pa, registry: reg, targetExists: { _ in true },
                                     sessionActive: false, debounce: d, nowMs: 0)
        XCTAssertEqual(FlintNfcContract.resolve(payload: pa, registry: reg, targetExists: { _ in true },
                                                sessionActive: false, debounce: d, nowMs: 500), .noopDebounced)
        XCTAssertEqual(FlintNfcContract.resolve(payload: pa, registry: reg, targetExists: { _ in true },
                                                sessionActive: true, debounce: d, nowMs: 3000), .noopSessionActive)
    }
}
