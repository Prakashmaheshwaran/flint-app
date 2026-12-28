import Foundation
import CryptoKit
import CommonCrypto

/// Atomic, versioned App Lock PIN record stored as a single encoded payload so partial
/// hash/salt writes cannot occur.
/// - Version 1 (`.sha256Salted`): legacy salted SHA-256 hex digest (read/verify compatible).
/// - Version 2 (`.pbkdf2SHA256`): PBKDF2-HMAC-SHA256 with a 128-bit random salt (default for
///   newly saved PINs).
public struct FlintPINRecord: Codable, Equatable, Sendable {
    public enum Algorithm: String, Codable, Equatable, Sendable {
        case sha256Salted = "sha256-salted"
        case pbkdf2SHA256 = "pbkdf2-sha256"
    }

    public static let currentVersion = 2
    public static let defaultPBKDF2Iterations = 100_000
    public static let minimumPBKDF2Iterations = 10_000
    public static let maximumPBKDF2Iterations = 1_000_000

    public let version: Int
    public let algorithm: Algorithm
    public let hash: String
    public let salt: String
    public let iterations: Int?

    public init(version: Int, algorithm: Algorithm, hash: String, salt: String, iterations: Int?) {
        self.version = version
        self.algorithm = algorithm
        self.hash = hash
        self.salt = salt
        self.iterations = iterations
    }

    public var isValid: Bool {
        guard !hash.isEmpty, !salt.isEmpty else { return false }
        guard Self.isHexString(hash, expectedLength: 64) else { return false }
        switch algorithm {
        case .sha256Salted:
            return version == 1 && iterations == nil
        case .pbkdf2SHA256:
            guard version == 2, let iterations else { return false }
            return (Self.minimumPBKDF2Iterations...Self.maximumPBKDF2Iterations).contains(iterations)
        }
    }

    private static func isHexString(_ value: String, expectedLength: Int) -> Bool {
        value.utf8.count == expectedLength && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0)
        }
    }
}

/// Explicit PIN storage outcome so callers distinguish "no PIN configured" from unreadable or
/// corrupt storage (P1-1 fail-closed).
public enum FlintPINStorageState: Equatable, Sendable {
    case notSet
    case set(FlintPINRecord)
    case unavailable
}

/// Persisted brute-force backoff state shared across unlock, change, and remove flows (P1-2).
public struct FlintPINLockoutState: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maxFailedAttempts = 10_000

    public var version: Int
    public var failedAttempts: Int
    public var cooldownSeconds: TimeInterval
    public var anchor: FlintLedgerInstant?
    public var reanchoredAfterReboot: Bool

    public init(
        version: Int = Self.currentVersion,
        failedAttempts: Int = 0,
        cooldownSeconds: TimeInterval = 0,
        anchor: FlintLedgerInstant? = nil,
        reanchoredAfterReboot: Bool = false
    ) {
        self.version = version
        self.failedAttempts = failedAttempts
        self.cooldownSeconds = cooldownSeconds
        self.anchor = anchor
        self.reanchoredAfterReboot = reanchoredAfterReboot
    }

    public static let empty = FlintPINLockoutState()

    public var isValid: Bool {
        guard version == Self.currentVersion,
              failedAttempts >= 0,
              failedAttempts <= Self.maxFailedAttempts,
              cooldownSeconds.isFinite,
              cooldownSeconds >= 0,
              cooldownSeconds <= FlintPINLockoutPolicy.maxTierCooldown else {
            return false
        }
        if cooldownSeconds > 0 {
            guard failedAttempts >= FlintPINLockoutPolicy.thresholdAttempt,
                  anchor != nil else {
                return false
            }
        }
        if let anchor {
            guard anchor.monotonic.isFinite,
                  anchor.monotonic >= 0,
                  anchor.wall.timeIntervalSinceReferenceDate.isFinite else {
                return false
            }
            if anchor.bootID != nil && !anchor.hasValidBootID {
                return false
            }
        }
        return true
    }
}

public enum FlintPINLockoutStorageState: Equatable, Sendable {
    case absent
    case loaded(FlintPINLockoutState)
    case unavailable
}

/// Shared progressive lockout ladder: 5->30s, 6->1m, 7->5m, 8->15m, 9+->30m cap.
public enum FlintPINLockoutPolicy {
    public static let thresholdAttempt = 5
    public static let maxTierAttempt = 9
    public static let maxTierCooldown: TimeInterval = 1_800

    public static func cooldownDuration(forFailedAttempts failedAttempts: Int) -> TimeInterval {
        switch failedAttempts {
        case ...4: return 0
        case 5: return 30
        case 6: return 60
        case 7: return 300
        case 8: return 900
        default: return maxTierCooldown
        }
    }
}

/// App-open PIN (part of the anti-bypass suite). Stores only a salted key-derived hash — never
/// the PIN itself. Note: the *strong* anti-uninstall guarantee on iOS is the **system Screen Time
/// passcode** (surface that in onboarding); this app PIN just gates opening Flint.
public enum FlintPIN {

    public static func status(_ store: FlintGroupStore?) -> FlintPINStorageState {
        store?.pinStorageState() ?? .unavailable
    }

    public static func isSet(_ store: FlintGroupStore?) -> Bool {
        if case .set = status(store) { return true }
        return false
    }

    /// New PINs must be exactly 4–6 ASCII digits. Never trim, truncate or filter input:
    /// doing so could save a different PIN from the one the user entered.
    public static func isValidNewPIN(_ pin: String) -> Bool {
        (4...6).contains(pin.utf8.count) && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// Refuses invalid new PINs without replacing an existing record. Newly saved PINs use
    /// version 2 PBKDF2-HMAC-SHA256 stored atomically as a single encoded record.
    @discardableResult
    public static func set(_ pin: String, _ store: FlintGroupStore?) -> Bool {
        guard let store, isValidNewPIN(pin) else { return false }
        let salt = generateSalt()
        let iterations = FlintPINRecord.defaultPBKDF2Iterations
        guard let derived = pbkdf2Hash(pin, salt: salt, iterations: iterations) else { return false }
        let record = FlintPINRecord(
            version: FlintPINRecord.currentVersion,
            algorithm: .pbkdf2SHA256,
            hash: derived,
            salt: salt,
            iterations: iterations
        )
        return store.savePINRecord(record)
    }

    /// Verify the exact saved value, including legacy PINs outside the new-PIN policy, using
    /// constant-time byte comparison.
    public static func verify(_ pin: String, _ store: FlintGroupStore?) -> Bool {
        guard let store, case let .set(record) = store.pinStorageState() else { return false }
        return verify(pin, against: record)
    }

    public static func verify(_ pin: String, against record: FlintPINRecord) -> Bool {
        guard record.isValid else { return false }
        let expected = record.hash.lowercased()
        switch record.algorithm {
        case .sha256Salted:
            return constantTimeEquals(hash(pin, salt: record.salt), expected)
        case .pbkdf2SHA256:
            guard let iterations = record.iterations,
                  let computed = pbkdf2Hash(pin, salt: record.salt, iterations: iterations) else {
                return false
            }
            return constantTimeEquals(computed, expected)
        }
    }

    @discardableResult
    public static func clear(_ store: FlintGroupStore?) -> Bool {
        store?.clearPINRecord() ?? false
    }

    /// Legacy salted SHA-256, lowercase hex. Pure & deterministic for testing and v1 verification.
    public static func hash(_ pin: String, salt: String) -> String {
        SHA256.hash(data: Data((pin + salt).utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// PBKDF2-HMAC-SHA256, 32-byte lowercase hex. Pure & deterministic for testing and v2 records.
    public static func pbkdf2Hash(
        _ pin: String,
        salt: String,
        iterations: Int = FlintPINRecord.defaultPBKDF2Iterations
    ) -> String? {
        guard iterations > 0, iterations <= Int(UInt32.max) else { return nil }
        let passwordBytes = Array(pin.utf8)
        let saltBytes = Array(salt.utf8)
        let emptyPassword: [Int8] = [0]
        let emptySalt: [UInt8] = [0]
        var derived = [UInt8](repeating: 0, count: 32)
        let status: Int32 = derived.withUnsafeMutableBufferPointer { derivedBuf in
            func run(passwordPtr: UnsafePointer<Int8>, saltPtr: UnsafePointer<UInt8>) -> Int32 {
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordPtr,
                    passwordBytes.count,
                    saltPtr,
                    saltBytes.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    derivedBuf.baseAddress,
                    derivedBuf.count
                )
            }
            if passwordBytes.isEmpty {
                return emptyPassword.withUnsafeBufferPointer { pBuf in
                    if saltBytes.isEmpty {
                        return emptySalt.withUnsafeBufferPointer { sBuf in
                            run(passwordPtr: pBuf.baseAddress!, saltPtr: sBuf.baseAddress!)
                        }
                    }
                    return saltBytes.withUnsafeBufferPointer { sBuf in
                        run(passwordPtr: pBuf.baseAddress!, saltPtr: sBuf.baseAddress!)
                    }
                }
            }
            return passwordBytes.withUnsafeBytes { pRaw in
                let pPtr = pRaw.bindMemory(to: Int8.self).baseAddress!
                if saltBytes.isEmpty {
                    return emptySalt.withUnsafeBufferPointer { sBuf in
                        run(passwordPtr: pPtr, saltPtr: sBuf.baseAddress!)
                    }
                }
                return saltBytes.withUnsafeBufferPointer { sBuf in
                    run(passwordPtr: pPtr, saltPtr: sBuf.baseAddress!)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return derived.map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison over UTF-8 bytes without early exits on mismatch.
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        constantTimeEquals(Data(lhs.utf8), Data(rhs.utf8))
    }

    /// Constant-time comparison over raw byte buffers without early exits on mismatch.
    public static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        let a = [UInt8](lhs)
        let b = [UInt8](rhs)
        let maxCount = max(a.count, b.count)
        var diff: UInt8 = a.count == b.count ? 0 : 1
        for index in 0..<maxCount {
            let x: UInt8 = index < a.count ? a[index] : 0
            let y: UInt8 = index < b.count ? b[index] : 0
            diff |= x ^ y
        }
        return diff == 0
    }

    private static func generateSalt() -> String {
        let key = SymmetricKey(size: .bits128)
        return key.withUnsafeBytes { raw in
            raw.map { String(format: "%02x", $0) }.joined()
        }
    }
}
