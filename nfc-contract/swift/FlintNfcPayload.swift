//
//  FlintNfcPayload.swift
//  Flint NFC — S2 payload codec (iOS/Swift reference)
//
//  STATUS: NOT COMPILED. No Swift toolchain exists on this host, and S2 authorises no iOS
//  production code. Verify against `nfc-contract/payload-vectors.txt` and the Java conformance
//  suite before use.
//
//  DO NOT place this in ios-app/Packages/FlintCore yet — S2 is contract-only.
//

import Foundation

public enum FlintNfcPayload {

    public static let mimeType = "application/x-flint-nfc"
    public static let version: UInt8 = 0x01
    public static let length = 19
    public static let tokenBytes = 16
    private static let offsetToken = 1
    private static let offsetFlags = 17
    private static let offsetCRC = 18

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

    /// CRC-8/ATM: poly 0x07, init 0x00, no reflection, no final XOR.
    public static func crc8(_ bytes: Data, offset: Int = 0, length: Int? = nil) -> UInt8 {
        let count = length ?? (bytes.count - offset)
        var crc: UInt8 = 0x00
        for i in offset..<(offset + count) {
            crc ^= bytes[i]
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) : (crc << 1)
            }
        }
        return crc
    }

    /// Writers MUST use flags = 0. Returns nil on developer error; never traps on tag input.
    public static func encode(token: Data, flags: UInt8 = 0) -> Data? {
        guard token.count == tokenBytes, !token.allSatisfy({ $0 == 0 }), flags == 0 else { return nil }
        var out = Data(count: length)
        out[0] = version
        out.replaceSubrange(offsetToken..<(offsetToken + tokenBytes), with: token)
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

    /// Canonical registry key: 32 lowercase hex characters, or nil when the shape is invalid.
    public static func canonicalTokenHex(_ token: Data?) -> String? {
        guard let token, token.count == tokenBytes, !token.allSatisfy({ $0 == 0 }) else { return nil }
        return token.map { String(format: "%02x", $0) }.joined()
    }

    public static func token(fromHex hex: String?) -> Data? {
        guard let hex else { return nil }
        let s = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard s.count == 32, s.allSatisfy({ $0.isHexDigit }) else { return nil }
        guard !s.allSatisfy({ $0 == "0" }) else { return nil }
        var data = Data(capacity: 16)
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(idx, offsetBy: 2)
            guard let byte = UInt8(s[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        return data
    }
}
