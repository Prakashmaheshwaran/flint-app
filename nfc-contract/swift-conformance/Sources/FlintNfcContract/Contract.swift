//
//  Contract.swift
//  Flint NFC — S2 contract, Swift port (TEST-ONLY harness)
//
//  STATUS: NOT COMPILED / NOT EXECUTED. This host has no Swift toolchain.
//  Run on macOS with the instructions in RUN-ON-MAC.md.
//
//  This exists so the Swift implementation can be proven equal to the Java and Kotlin
//  implementations against the shared fixture vectors. It is NOT in ios-app and must not be
//  added there without authorisation.
//

import Foundation

public enum FlintNfcContract {

    public static let mimeType = "application/x-flint-nfc"
    public static let version: UInt8 = 0x01
    public static let length = 19
    public static let tokenBytes = 16
    public static let maxAliasScalars = 64

    // MARK: - CRC-8/ATM (poly 0x07, init 0x00, RefIn/RefOut false, XorOut 0x00)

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

    private static let table: [UInt8] = (0..<256).map { v -> UInt8 in
        var crc = UInt8(v)
        for _ in 0..<8 {
            crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) : (crc << 1)
        }
        return crc
    }

    public static func crc8Table(_ bytes: Data, offset: Int = 0, length: Int? = nil) -> UInt8 {
        let count = length ?? (bytes.count - offset)
        var crc: UInt8 = 0x00
        for i in offset..<(offset + count) { crc = table[Int(crc ^ bytes[i])] }
        return crc
    }

    // MARK: - Payload

    public enum Rejection: String, Equatable, Sendable {
        case wrongLength = "wrong_length"
        case unsupportedVersion = "unsupported_version"
        case badToken = "bad_token"
        case badCRC = "bad_crc"
    }

    public struct Decoded: Equatable, Sendable {
        public let token: Data
        public let flags: UInt8
    }

    public enum DecodeResult: Equatable, Sendable {
        case ok(Decoded)
        case rejected(Rejection)
    }

    public static func encode(token: Data, flags: UInt8 = 0) -> Data? {
        guard token.count == tokenBytes,
              !token.allSatisfy({ $0 == 0 }),
              flags == 0 else { return nil }
        var out = Data(count: length)
        out[0] = version
        out.replaceSubrange(1..<17, with: token)
        out[17] = flags
        out[18] = crc8(out, offset: 0, length: 18)
        return out
    }

    public static func decode(_ raw: Data?) -> DecodeResult {
        guard let raw, raw.count == length else { return .rejected(.wrongLength) }
        guard raw[0] == version else { return .rejected(.unsupportedVersion) }
        let token = raw.subdata(in: 1..<17)
        guard !token.allSatisfy({ $0 == 0 }) else { return .rejected(.badToken) }
        guard crc8(raw, offset: 0, length: 18) == raw[18] else { return .rejected(.badCRC) }
        return .ok(Decoded(token: token, flags: raw[17]))
    }

    // MARK: - Identifiers

    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    public static func canonicalTokenHex(_ token: Data?) -> String? {
        guard let token, token.count == tokenBytes, !token.allSatisfy({ $0 == 0 }) else { return nil }
        return hex(token)
    }

    public static func canonicaliseTokenHex(_ text: String?) -> String? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        guard raw.count == 32, raw.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        guard !raw.allSatisfy({ $0 == "0" }) else { return nil }
        return raw
    }

    /// D-19: Unicode SCALAR VALUES.
    /// Note: a Swift `String` cannot hold an unpaired surrogate, so an invalid-sequence case
    /// cannot arise from a native string. A JSON-decoded string may already be substituted
    /// (U+FFFD) by the decoder; this function therefore never returns a negative count.
    public static func scalarCount(_ text: String) -> Int {
        text.unicodeScalars.count
    }

    // MARK: - Registration

    public struct Registration: Equatable, Sendable {
        public var tokenHex: String
        public var alias: String
        public var targetKind: String
        public var targetId: String
        public var durationMinutes: Int
        public var breakLevel: String        // "easy" | "harder"
        public var enabled: Bool
        public var createdAtMs: Int64
        public var uidHintHex: String?
        public var schemaVersion: Int

        public init(tokenHex: String, alias: String, targetKind: String = "app_group",
                    targetId: String, durationMinutes: Int = 25, breakLevel: String = "easy",
                    enabled: Bool = true, createdAtMs: Int64 = 0,
                    uidHintHex: String? = nil, schemaVersion: Int = 2) {
            self.tokenHex = tokenHex; self.alias = alias
            self.targetKind = targetKind; self.targetId = targetId
            self.durationMinutes = durationMinutes; self.breakLevel = breakLevel
            self.enabled = enabled; self.createdAtMs = createdAtMs
            self.uidHintHex = uidHintHex; self.schemaVersion = schemaVersion
        }
    }

    public enum ValidationError: String, Equatable, Sendable {
        case tokenInvalid = "token_invalid"
        case aliasEmpty = "alias_empty"
        case aliasTooLong = "alias_too_long"
        case aliasControlChars = "alias_control_chars"
        case targetEmpty = "target_empty"
        case durationRange = "duration_range"
        case breakLevelInvalid = "break_level_invalid"
        case schemaUnsupported = "schema_unsupported"
    }

    public static func validate(_ r: Registration) -> ValidationError? {
        guard r.schemaVersion == 2 else { return .schemaUnsupported }
        guard canonicaliseTokenHex(r.tokenHex) != nil else { return .tokenInvalid }
        guard !r.alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .aliasEmpty }
        guard scalarCount(r.alias) <= maxAliasScalars else { return .aliasTooLong }
        if r.alias.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return .aliasControlChars
        }
        guard !r.targetId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .targetEmpty }
        guard (1...1440).contains(r.durationMinutes) else { return .durationRange }
        guard r.breakLevel == "easy" || r.breakLevel == "harder" else { return .breakLevelInvalid }
        return nil
    }

    // MARK: - Registry (reference wire form, matches Java/Kotlin)

    public final class Registry {
        private var byToken: [String: Registration] = [:]

        public enum RegistryError: Error { case duplicateToken, invalidRecord }

        public init() {}

        public var count: Int { byToken.count }

        public func add(_ r: Registration) throws {
            guard validate(r) == nil else { throw RegistryError.invalidRecord }
            guard let key = canonicaliseTokenHex(r.tokenHex) else { throw RegistryError.invalidRecord }
            guard byToken[key] == nil else { throw RegistryError.duplicateToken }
            byToken[key] = r
        }

        public func get(_ tokenHex: String?) -> Registration? {
            guard let key = canonicaliseTokenHex(tokenHex) else { return nil }
            return byToken[key]
        }

        public func remove(_ tokenHex: String?) {
            guard let key = canonicaliseTokenHex(tokenHex) else { return }
            byToken.removeValue(forKey: key)
        }

        public func serialise() -> String {
            var out = "FLINT-NFC-REGISTRY\t1\n"
            for r in byToken.values.sorted(by: { $0.tokenHex < $1.tokenHex }) {
                out += [
                    r.tokenHex,
                    Registry.b64(r.alias),
                    Registry.b64(r.targetKind),
                    Registry.b64(r.targetId),
                    String(r.durationMinutes),
                    r.breakLevel,
                    r.enabled ? "1" : "0",
                    String(r.createdAtMs),
                    r.uidHintHex ?? "",
                    String(r.schemaVersion),
                ].joined(separator: "\t") + "\n"
            }
            return out
        }

        public static func deserialise(_ text: String) throws -> Registry {
            let reg = Registry()
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let header = lines.first, header.hasPrefix("FLINT-NFC-REGISTRY") else {
                throw RegistryError.invalidRecord
            }
            for line in lines.dropFirst() where !line.isEmpty {
                let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard f.count == 10 else { throw RegistryError.invalidRecord }
                let r = Registration(
                    tokenHex: f[0], alias: unb64(f[1]), targetKind: unb64(f[2]),
                    targetId: unb64(f[3]), durationMinutes: Int(f[4]) ?? -1,
                    breakLevel: f[5], enabled: f[6] == "1",
                    createdAtMs: Int64(f[7]) ?? -1,
                    uidHintHex: f[8].isEmpty ? nil : f[8],
                    schemaVersion: Int(f[9]) ?? -1
                )
                try reg.add(r)
            }
            return reg
        }

        private static func b64(_ s: String) -> String {
            s.data(using: .utf8)!.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        private static func unb64(_ s: String) -> String {
            var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while t.count % 4 != 0 { t += "=" }
            return Data(base64Encoded: t).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
    }

    // MARK: - Resolver

    public enum Decision: String, Equatable, Sendable {
        case execute = "EXECUTE"
        case noopUnknown = "NOOP_UNKNOWN"
        case noopDisabled = "NOOP_DISABLED"
        case noopDeletedTarget = "NOOP_DELETED_TARGET"
        case noopDebounced = "NOOP_DEBOUNCED"
        case noopSessionActive = "NOOP_SESSION_ACTIVE"
        case rejectMalformed = "REJECT_MALFORMED"
    }

    public final class Debounce {
        public let windowMs: Int64
        private var last: [String: Int64] = [:]
        public init(windowMs: Int64) { self.windowMs = windowMs }
        public func isSuppressed(_ key: String, nowMs: Int64) -> Bool {
            guard let previous = last[key] else { return false }
            return nowMs - previous < windowMs
        }
        public func record(_ key: String, nowMs: Int64) { last[key] = nowMs }
    }

    public static func resolve(payload: Data?, registry: Registry,
                               targetExists: (String) -> Bool,
                               sessionActive: Bool, debounce: Debounce?, nowMs: Int64) -> Decision {
        guard case .ok(let decoded) = decode(payload),
              let key = canonicalTokenHex(decoded.token) else { return .rejectMalformed }
        guard let r = registry.get(key) else { return .noopUnknown }
        guard r.enabled else { return .noopDisabled }
        guard targetExists(r.targetId) else { return .noopDeletedTarget }
        if let d = debounce, d.isSuppressed(key, nowMs: nowMs) { return .noopDebounced }
        guard !sessionActive else { return .noopSessionActive }
        debounce?.record(key, nowMs: nowMs)
        return .execute
    }

    // MARK: - D-05 O2 dual-field source

    public enum SourceView: String, Equatable, Sendable {
        case manual, preset, shortcut, pomodoro, legacy, unknown, nfc
        case focusFilter = "focus_filter"
    }

    public enum WireClass: Equatable, Sendable { case known, future, malformed }

    private static let knownSources: Set<String> = [
        "manual", "preset", "shortcut", "pomodoro", "focus_filter", "legacy", "unknown", "nfc",
    ]

    public static func classify(_ raw: Any?) -> WireClass {
        guard let s = raw as? String, !s.isEmpty else { return .malformed }
        let scalars = Array(s.unicodeScalars)
        guard (1...32).contains(scalars.count) else { return .malformed }
        // Grammar: ^[a-z][a-z0-9_]{0,31}$ — checked on raw scalar values, no Character juggling.
        func isLower(_ v: UInt32) -> Bool { v >= 0x61 && v <= 0x7A }
        func isDigit(_ v: UInt32) -> Bool { v >= 0x30 && v <= 0x39 }
        guard isLower(scalars[0].value) else { return .malformed }
        let ok = scalars.allSatisfy { sc in
            let v = sc.value
            return isLower(v) || isDigit(v) || v == 0x5F      // 0x5F == "_"
        }
        guard ok else { return .malformed }
        return knownSources.contains(s) ? .known : .future
    }

    public struct AuthoritySource: Equatable, Sendable {
        public let typed: SourceView
        public let effectiveWire: String
        public let storeWire: Bool
        public var sourceField: String { typed.rawValue }
        public var sourceWireField: String? { storeWire ? effectiveWire : nil }
        public var provenance: String { effectiveWire }
    }

    /// Returns nil for malformed OR inconsistent data (fail closed).
    public static func decodeAuthoritySource(source: String?, sourceWire: String?) -> AuthoritySource? {
        guard let source, classify(source) != .malformed,
              let typed = SourceView(rawValue: source) else { return nil }
        guard let wire = sourceWire else {
            return AuthoritySource(typed: typed, effectiveWire: source, storeWire: false)
        }
        guard classify(wire) != .malformed else { return nil }
        if wire == source { return AuthoritySource(typed: typed, effectiveWire: source, storeWire: false) }
        guard typed == .unknown, classify(wire) == .future else { return nil }
        return AuthoritySource(typed: typed, effectiveWire: wire, storeWire: true)
    }
}
