//
//  FlintNfcPayload.swift
//  Flint NFC — S2 payload codec (iOS/Swift production port)
//
//  Ported from the reviewed contract implementation in
//  `nfc-contract/swift/FlintNfcPayload.swift` and cross-checked against the shared fixture
//  vectors in `nfc-contract/payload-vectors.txt` plus the Java and Kotlin conformance suites
//  (all three agree byte-for-byte).
//
//  No CoreNFC import: the codec is platform-agnostic and unit-testable without a reader session.

import Foundation

public enum FlintNfcPayload {

    public static let mimeType = "application/x-flint-nfc"
    public static let version: UInt8 = 0x01
    public static let length = 19
    public static let tokenBytes = 16
    public static let maxAliasScalars = 64

    private static let offsetToken = 1
    private static let offsetFlags = 17
    private static let offsetCRC = 18

    // MARK: - Typed decode result

    public enum Rejection: String, Equatable, Sendable {
        case wrongLength = "wrong_length"
        case unsupportedVersion = "unsupported_version"
        case badToken = "bad_token"
        case badCRC = "bad_crc"
    }

    public struct Decoded: Equatable, Sendable {
        public let token: Data
        public let flags: UInt8
        public var tokenHex: String { FlintNfcPayload.canonicalTokenHex(token) ?? "" }
    }

    public enum DecodeResult: Equatable, Sendable {
        case ok(Decoded)
        case rejected(Rejection)
    }

    // MARK: - CRC-8/ATM (poly 0x07, init 0x00, RefIn/RefOut false, XorOut 0x00; check "123456789" -> 0xF4)

    public static func crc8(_ bytes: Data, offset: Int = 0, length: Int? = nil) -> UInt8 {
        let count = length ?? (bytes.count - offset)
        var crc: UInt8 = 0x00
        for i in offset..<(offset + count) {
            crc ^= bytes[i]
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? ((crc &<< 1) ^ 0x07) : (crc &<< 1)
            }
        }
        return crc
    }

    // MARK: - Encode / decode

    /// Writers MUST use flags = 0. Returns nil on developer error; never traps on tag input.
    public static func encode(token: Data, flags: UInt8 = 0) -> Data? {
        guard token.count == tokenBytes, !token.allSatisfy({ $0 == 0 }), flags == 0 else { return nil }
        var out = Data(count: length)
        out[0] = version
        for (index, byte) in token.enumerated() { out[offsetToken + index] = byte }
        out[offsetFlags] = flags
        out[offsetCRC] = crc8(out, offset: 0, length: offsetCRC)
        return out
    }

    /// Fail-closed decode. Flags are ignored by v1 readers.
    public static func decode(_ raw: Data?) -> DecodeResult {
        guard let raw, raw.count == length else { return .rejected(.wrongLength) }
        guard raw[0] == version else { return .rejected(.unsupportedVersion) }
        let token = raw.subdata(in: offsetToken..<(offsetToken + tokenBytes))
        guard !token.allSatisfy({ $0 == 0 }) else { return .rejected(.badToken) }
        guard crc8(raw, offset: 0, length: offsetCRC) == raw[offsetCRC] else { return .rejected(.badCRC) }
        return .ok(Decoded(token: token, flags: raw[offsetFlags]))
    }

    // MARK: - Hex helpers

    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// Canonical registry key: 32 lowercase hex characters, or nil when the shape is invalid.
    public static func canonicalTokenHex(_ token: Data?) -> String? {
        guard let token, token.count == tokenBytes, !token.allSatisfy({ $0 == 0 }) else { return nil }
        return hex(token)
    }

    /// Parse a 32-character lowercase-hex token into its 16 bytes; nil when malformed or all-zero.
    public static func token(fromHex hex: String?) -> Data? {
        guard let hexText = hex else { return nil }
        let text = hexText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.count == 32, text.allSatisfy({ Self.isLowerHex($0) }), !text.allSatisfy({ $0 == "0" }) else { return nil }
        var data = Data(capacity: tokenBytes)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    /// Canonical, trimmed, lowercased registry key; nil when the shape is invalid.
    public static func canonicaliseTokenHex(_ text: String?) -> String? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        guard raw.count == 32, raw.allSatisfy({ Self.isLowerHex($0) }), !raw.allSatisfy({ $0 == "0" }) else { return nil }
        return raw
    }

    private static func isLowerHex(_ character: Character) -> Bool {
        let value = character.unicodeScalars.first?.value ?? 0
        return (value >= 0x30 && value <= 0x39) || (value >= 0x61 && value <= 0x66)
    }

    // MARK: - Unicode scalar counting (D-19)

    /// Unicode SCALAR VALUES. Note: a Swift `String` cannot hold an unpaired surrogate, so an
    /// invalid-sequence case cannot arise from a native string; a JSON-decoded string may already
    /// be substituted (U+FFFD) by the decoder, so this never returns a negative count.
    public static func scalarCount(_ text: String) -> Int {
        text.unicodeScalars.count
    }
}
