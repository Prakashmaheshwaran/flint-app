import Foundation
import CryptoKit
import Darwin

/// One synchronous retry, on its calling thread only. No URLs, errors' localized
/// descriptions, defaults contents or activity names cross the UI boundary.
public enum FlintStorageDiagnostics {
    #if DEBUG
    private static let key = "FlintStorageDiagnostics.retry"
    private final class Attempt: NSObject { var stages: [String] = [] }

    public static func capture(_ body: () -> Void) -> String {
        let thread = Thread.current.threadDictionary
        let previous = thread[key]
        let attempt = Attempt()
        thread[key] = attempt
        defer {
            if let previous { thread[key] = previous } else { thread.removeObject(forKey: key) }
        }
        body()
        return attempt.stages.isEmpty ? "No storage failure captured." : attempt.stages.joined(separator: ". ")
    }
    #endif

    static func note(_ stage: StaticString, _ code: Int32? = nil) {
        #if DEBUG
        guard let attempt = Thread.current.threadDictionary[key] as? Attempt, attempt.stages.count < 8 else { return }
        let text = stage.description + (code.map { ", errno \($0)" } ?? "")
        if !attempt.stages.contains(text) { attempt.stages.append(text) }
        #endif
    }

    static func note(_ stage: StaticString, error: Error) {
        #if DEBUG
        let outer = error as NSError
        let cause = (outer.userInfo[NSUnderlyingErrorKey] as? NSError) ?? outer
        note(stage, cause.domain == NSPOSIXErrorDomain ? Int32(exactly: cause.code) : nil)
        #endif
    }
}

enum FlintStorageLock {
    static func openFile(_ url: URL, stage: StaticString) -> Int32 {
        var fd: Int32
        repeat {
            fd = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        } while fd < 0 && errno == EINTR
        guard fd >= 0 else { FlintStorageDiagnostics.note(stage, errno); return -1 }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            FlintStorageDiagnostics.note(stage, errno); close(fd); return -1
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            FlintStorageDiagnostics.note("Invalid lock file"); close(fd); return -1
        }
        return fd
    }

    /// Durable parent-directory sync after atomic rename so a subsequent lock-inode
    /// ownership marker (`ftruncate(lockFD, 1) + fsync(lockFD)`) cannot outlive a
    /// lost directory entry on sudden power loss. Returns 0 on success, or POSIX errno.
    static func syncParentDirectory(of file: URL, stage: StaticString) -> Int32 {
        let dir = file.deletingLastPathComponent()
        var fd: Int32
        repeat {
            fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        } while fd < 0 && errno == EINTR
        guard fd >= 0 else {
            let code = errno
            FlintStorageDiagnostics.note(stage, code)
            return code == 0 ? EIO : code
        }
        var synced: Int32
        repeat { synced = fsync(fd) } while synced != 0 && errno == EINTR
        let syncErr = synced == 0 ? 0 : errno
        let closed = close(fd) == 0
        let closeErr = closed ? 0 : errno
        if syncErr != 0 {
            FlintStorageDiagnostics.note(stage, syncErr)
            return syncErr
        }
        if closeErr != 0 {
            FlintStorageDiagnostics.note(stage, closeErr)
            return closeErr
        }
        return 0
    }
}

/// Stable persisted keys shared by strict reconciliation and legacy convenience readers.
enum FlintRuleStoreKey: String, CaseIterable {
    case schedules = "flint.rules"
    case limits = "flint.limits"
    case openLimits = "flint.openLimit.rules"

    var domain: String {
        switch self { case .schedules: return "schedules"; case .limits: return "limits"; case .openLimits: return "openLimits" }
    }
    var prefix: String {
        switch self { case .schedules: return "flint.rule."; case .limits: return "flint.limit."; case .openLimits: return "flint.openLimit." }
    }
    var marker: String { rawValue + ".initialized.adr012" }
    var original: String { rawValue + ".original.adr012" }
    /// Write-once evidence that a pre-marker domain existed, without migrating its policy.
    var ownership: String { rawValue + ".owned.adr012" }
    /// Write-once proof that legacy initialization found this domain absent with no evidence
    /// and wrote its empty array itself (R2p2-N03). Only the Open-credit import reads it.
    var neverUsed: String { rawValue + ".neverUsed.adr012" }
}

/// Test suites can supply a private container and interrupt individual staging operations.
protocol FlintPairFixture {
    var pairDirectory: URL { get }
    func permits(_ step: FlintSleepPair.Step) -> Bool
    var permitsPublishedRead: Bool { get }
}
extension FlintPairFixture { var permitsPublishedRead: Bool { true } }

#if DEBUG
protocol FlintRuleIndexFixture: FlintPairFixture {}
#endif

/// The shared rule index holds bootstrap data, sibling domains and immutable
/// recovery references. Sleep/schedule edits remain exclusively in the pair.
/// An absent entry inherits its pre-upgrade preference; an unreadable index
/// never falls back. Take this leaf lock last and never call policy under it.
enum FlintRuleIndex {
    private static func decode(_ bytes: Data) throws -> [String: Any] {
        guard bytes.count > 32, Data(SHA256.hash(data: bytes.dropFirst(32))) == bytes.prefix(32),
              let record = try PropertyListSerialization.propertyList(from: Data(bytes.dropFirst(32)), format: nil) as? [String: Any],
              record["version"] as? Int == 1, let entries = record["entries"] as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return entries
    }

    private static func publish(_ entries: [String: Any], to file: URL) throws {
        let payload = try PropertyListSerialization.data(fromPropertyList: ["version": 1, "entries": entries],
                                                         format: .binary, options: 0)
        let bytes = Data(SHA256.hash(data: payload)) + payload
        let stage = file.appendingPathExtension("stage")
        guard unlink(stage.path) == 0 || errno == ENOENT else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let fd = open(stage.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard FlintSleepPair.protect(stage) else { throw CocoaError(.fileWriteNoPermission) }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        guard let check = try FlintSleepPair.read(stage), check == bytes,
              try NSDictionary(dictionary: decode(check)).isEqual(to: entries) else { throw CocoaError(.fileWriteUnknown) }
        guard rename(stage.path, file.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let dirSyncErr = FlintStorageLock.syncParentDirectory(of: file, stage: "Rule index directory sync")
        guard dirSyncErr == 0 else { throw POSIXError(.init(rawValue: dirSyncErr) ?? .EIO) }
    }

    enum File: String { case rules = "flint-rule-index.v1", health = "flint-health.v1" }

    // Ledger peeks and health displays must not create a lock or wait on a writer.
    // Atomic replacement exposes a complete generation. A missing established
    // file, or any error inspecting its ownership marker, is never legacy absence.
    static func snapshot(in directory: URL, file name: File) -> [String: Any]? {
        let file = directory.appendingPathComponent(name.rawValue)
        do {
            if let bytes = try FlintSleepPair.read(file) { return try decode(bytes) }
            var info = stat()
            if lstat(file.appendingPathExtension("lock").path, &info) != 0 {
                return errno == ENOENT ? [:] : nil
            }
            return info.st_mode & S_IFMT == S_IFREG && info.st_size == 0 ? [:] : nil
        } catch { FlintStorageDiagnostics.note("Storage snapshot unavailable", error: error); return nil }
    }

    static func access(in directory: URL, file name: File = .rules, replacing changes: [String: Any] = [:]) -> [String: Any]? {
        let file = directory.appendingPathComponent(name.rawValue)
        let fd = FlintStorageLock.openFile(file.appendingPathExtension("lock"), stage: "Rule index lock open")
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while flock(fd, (changes.isEmpty ? LOCK_SH : LOCK_EX) | LOCK_NB) != 0 {
            let code = errno
            guard (code == EINTR || code == EWOULDBLOCK), ProcessInfo.processInfo.systemUptime < deadline else {
                FlintStorageDiagnostics.note("Rule index lock acquire", code); return nil
            }
            usleep(2_000)
        }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let bytes = try FlintSleepPair.read(file)
            guard bytes != nil || info.st_size == 0 else { throw CocoaError(.fileReadNoSuchFile) }
            var entries = try bytes.map(decode) ?? [:]
            if changes.isEmpty { return entries }
            // As with the pair, interruption before the first real commit must
            // preserve the legacy view. The inode fences subsequent file loss.
            if bytes == nil { try publish(entries, to: file) }
            if info.st_size == 0 {
                guard ftruncate(fd, 1) == 0, fsync(fd) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            }
            entries.merge(changes) { _, new in new }
            try publish(entries, to: file)
            return entries
        } catch { FlintStorageDiagnostics.note("Rule index read or commit", error: error); return nil }
    }

    enum UpdateDecision {
        case commit
        case unchanged
        case failed
    }

    enum UpdateOutcome {
        case updated([String: Any])
        case unchanged([String: Any])
        case failed

        var succeeded: Bool {
            switch self {
            case .updated, .unchanged: return true
            case .failed: return false
            }
        }
    }

    /// Atomic read-modify-write under a single exclusive `LOCK_EX` hold so concurrent
    /// cross-process updates to sibling keys or sub-domains cannot clobber each other.
    /// Explicitly distinguishes `.commit`, `.unchanged` (skips publication and fsync), and
    /// `.failed` (propagates decode/encode/validation failure to the caller).
    static func update(in directory: URL, file name: File = .rules,
                       _ transform: (inout [String: Any]) -> UpdateDecision) -> UpdateOutcome {
        let file = directory.appendingPathComponent(name.rawValue)
        let fd = FlintStorageLock.openFile(file.appendingPathExtension("lock"), stage: "Rule index lock open")
        guard fd >= 0 else { return .failed }
        defer { close(fd) }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard (code == EINTR || code == EWOULDBLOCK), ProcessInfo.processInfo.systemUptime < deadline else {
                FlintStorageDiagnostics.note("Rule index lock acquire", code); return .failed
            }
            usleep(2_000)
        }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let bytes = try FlintSleepPair.read(file)
            guard bytes != nil || info.st_size == 0 else { throw CocoaError(.fileReadNoSuchFile) }
            var entries = try bytes.map(decode) ?? [:]
            let original = entries
            switch transform(&entries) {
            case .unchanged:
                return .unchanged(entries)
            case .failed:
                return .failed
            case .commit:
                break
            }
            if bytes == nil { try publish(original, to: file) }
            if info.st_size == 0 {
                guard ftruncate(fd, 1) == 0, fsync(fd) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            }
            try publish(entries, to: file)
            return .updated(entries)
        } catch { FlintStorageDiagnostics.note("Rule index read or commit", error: error); return .failed }
    }
}

extension UserDefaults {
    // Only the canonical suite uses the shared files. Injected preferences
    // retain their own synchronization and failure semantics.
    var usesRuleIndex: Bool {
        #if DEBUG
        if self is FlintRuleIndexFixture { return true }
        #endif
        return self === Self.flintGroup
    }
    var ruleReadReady: Bool { usesRuleIndex ? FlintSleepPair.directory(self) != nil : flintSynchronize() }

    static let clearedRuleMarker = "cleared-v1"
    private static let clearableIndexedKeys: Set<String> = [
        "flint.activeSession",
        "flint.activeSession.selection",
        "flint.pin.record",
        "flint.pin.hash",
        "flint.pin.salt",
        "flint.pin.lockout"
    ]

    func ruleObject(_ key: String) -> Any? {
        guard usesRuleIndex else { return object(forKey: key) }
        guard let directory = FlintSleepPair.directory(self), let values = FlintRuleIndex.access(in: directory) else {
            return NSNull() // present but invalid, never "unused"
        }
        // An explicit clear must shadow its pre-upgrade preference.
        // Only the SHA-256-verified indexed marker has this meaning; malformed legacy data stays visible.
        if Self.clearableIndexedKeys.contains(key),
           values[key] as? String == Self.clearedRuleMarker { return nil }
        return values[key] ?? object(forKey: key)
    }

    func storeSessionProjection(_ data: Data?, key: String) {
        if usesRuleIndex {
            let value: Any = data.map { $0 as Any } ?? Self.clearedRuleMarker
            if !commitRuleValues([key: value]) { FlintStorageDiagnostics.note("Session projection unavailable") }
        } else if let data {
            set(data, forKey: key)
        } else {
            removeObject(forKey: key)
        }
    }

    func commitRuleValues(_ values: [String: Any]) -> Bool {
        guard usesRuleIndex, let directory = FlintSleepPair.directory(self) else { return false }
        return FlintRuleIndex.access(in: directory, replacing: values) != nil
    }

    func updateRuleValues(_ transform: (inout [String: Any]) -> FlintRuleIndex.UpdateDecision) -> FlintRuleIndex.UpdateOutcome {
        guard usesRuleIndex, let directory = FlintSleepPair.directory(self) else { return .failed }
        return FlintRuleIndex.update(in: directory, file: .rules, transform)
    }
}

enum FlintSleepPair {
    enum Step: CaseIterable { case create, protect, write, sync, close, verify, replace }
    static let pending = "flint.sleepPair.pending.v1"
    private static let schedules = FlintRuleStoreKey.schedules
    private static let sleep = "flint.sleepConfig"
    private static let initialized = sleep + ".initialized"
    private static let held = "FlintSleepPair.lock"

    private struct Image: Codable, Equatable {
        var rules: Data?
        var marker: Data?
        var config: Data?
        var initialized: Int?

        static func read(_ defaults: UserDefaults) -> Self? {
            let rules = defaults.ruleObject(schedules.rawValue)
            let marker = defaults.ruleObject(schedules.marker)
            let config = defaults.object(forKey: sleep)
            let flag = defaults.object(forKey: FlintSleepPair.initialized)
            guard rules == nil || rules is Data, marker == nil || marker is Data,
                  config == nil || config is Data, flag == nil || flag as? Int == 1 else { return nil }
            return .init(rules: rules as? Data, marker: marker as? Data, config: config as? Data,
                         initialized: flag as? Int)
        }
    }

    private struct Journal: Codable {
        let version: Int
        let before: Image
        let after: Image

        func owns(_ current: Image) -> Bool {
            [before.rules, after.rules].contains(current.rules)
                && [before.marker, after.marker].contains(current.marker)
                && [before.config, after.config].contains(current.config)
                && [before.initialized, after.initialized].contains(current.initialized)
        }
    }

    private struct Record: Codable {
        let version: Int
        let image: Image
        // A legacy journal cannot be retired by deleting a cached preference.
        // Bind its exact bytes and interrupted image to the recovered generation.
        var undo: Undo?
    }

    private struct Undo: Codable, Equatable {
        let digest: Data
        let interrupted: Image

        func matches(_ defaults: UserDefaults) -> Bool {
            guard let data = defaults.object(forKey: pending) as? Data else { return false }
            return Data(SHA256.hash(data: data)) == digest && Image.read(defaults) == interrupted
        }
    }

    private final class Snapshot {
        let owner: UserDefaults
        let url: URL
        var image: Image
        var bytes: Data?
        var undo: Undo?
        var writable = true
        var lockFD: Int32 = -1
        init(_ owner: UserDefaults, _ url: URL, _ image: Image, _ bytes: Data?) {
            self.owner = owner; self.url = url; self.image = image; self.bytes = bytes
        }
    }

    private static var snapshot: Snapshot? { Thread.current.threadDictionary[held] as? Snapshot }

    static func directory(_ defaults: UserDefaults) -> URL? {
        if defaults === UserDefaults.flintGroup {
            return FlintGroupStore.container
        }
        #if DEBUG
        if let fixture = defaults as? FlintPairFixture { return fixture.pairDirectory }
        // Distinct UserDefaults instances can refer to the same synthetic suite.
        let key = "flint.fixture.pairDirectory"
        let id = (defaults.object(forKey: key) as? String) ?? UUID().uuidString
        guard UUID(uuidString: id) != nil else { return nil }
        if defaults.object(forKey: key) == nil {
            defaults.set(id, forKey: key)
            guard defaults.flintSynchronize(), defaults.object(forKey: key) as? String == id else { return nil }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url }
        catch { return nil }
        #else
        return nil
        #endif
    }

    /// Only ENOENT permits legacy import. A protected, truncated or unknown file fences reads.
    fileprivate static func read(_ url: URL) throws -> Data? {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        return try Data(contentsOf: url)
    }

    private static func decode(_ bytes: Data) -> Record? {
        guard bytes.count > 32, Data(SHA256.hash(data: bytes.dropFirst(32))) == bytes.prefix(32),
              let record = try? PropertyListDecoder().decode(Record.self, from: bytes.dropFirst(32)),
              record.version == 1 else { return nil }
        return record
    }

    /// Wake-up hint only. Reading the atomically replaced file doesn't take the
    /// nonblocking writer lock. A transition must reload and validate before acting.
    static func scheduleHint(in directory: URL, defaults: UserDefaults) -> Data? {
        let url = directory.appendingPathComponent("flint-sleep-pair.v2")
        do {
            if let bytes = try read(url) { return decode(bytes)?.image.rules }
            return defaults.ruleObject(schedules.rawValue) as? Data
        } catch { return nil }
    }

    /// Nested reads (including emergency scope hashing) see the same generation.
    static func object(_ key: String, in defaults: UserDefaults) -> Any? {
        guard let state = snapshot, state.owner === defaults else {
            return access(defaults) { object(key, in: defaults) } ?? nil
        }
        switch key {
        case schedules.rawValue: return state.image.rules
        case schedules.marker: return state.image.marker
        case sleep: return state.image.config
        case initialized: return state.image.initialized
        default: return defaults.ruleObject(key)
        }
    }

    fileprivate static func protect(_ url: URL) -> Bool {
        #if os(iOS)
        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                  ofItemAtPath: url.path)
        } catch { FlintStorageDiagnostics.note("Pair file protection", error: error); return false }
        #endif
        return true
    }

    enum Readiness: Equatable {
        case ready
        case contended
        case unavailable
    }

    static var insideAccess: Bool { snapshot != nil }

    static func access<T>(_ defaults: UserDefaults, recover: Bool = false, readOnlyScope: Bool = false,
                          timeout: TimeInterval = 0,
                          onContention: () -> Void = {},
                          _ body: () throws -> T) rethrows -> T? {
        let thread = Thread.current.threadDictionary
        if let state = snapshot {
            guard state.owner === defaults else {
                FlintStorageDiagnostics.note("Pair preferences identity mismatch"); return nil
            }
            return try body()
        }
        guard let directory = directory(defaults) else {
            FlintStorageDiagnostics.note("Pair container unavailable"); return nil
        }
        let lock = directory.appendingPathComponent("flint-sleep-pair.lock")
        let fd = FlintStorageLock.openFile(lock, stage: "Pair lock open")
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard protect(lock) else { return nil }
        let deadline = timeout > 0 ? ProcessInfo.processInfo.systemUptime + timeout : 0
        var result: Int32
        var code: Int32 = 0
        while true {
            repeat { result = flock(fd, LOCK_EX | LOCK_NB) } while result != 0 && errno == EINTR
            if result == 0 { break }
            code = errno
            guard code == EWOULDBLOCK, timeout > 0, ProcessInfo.processInfo.systemUptime < deadline else { break }
            usleep(2_000)
        }
        let locked = result == 0
        // A pass status check runs even for unrelated monitor callbacks. Pin one
        // immutable generation for that read; never recover or write on contention.
        guard locked || (readOnlyScope && !recover && code == EWOULDBLOCK) else {
            FlintStorageDiagnostics.note("Pair lock acquire", code)
            if code == EWOULDBLOCK { onContention() }
            return nil
        }
        defer {
            if locked {
                flock(fd, LOCK_UN)
                #if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
                FlintRuleMonitor.pairReleased(in: directory, defaults: defaults)
                #endif
            }
        }
        guard defaults.ruleReadReady else { return nil }
        let url = directory.appendingPathComponent("flint-sleep-pair.v2")
        do {
            if let bytes = try read(url) {
                guard let record = decode(bytes),
                      record.undo?.matches(defaults) ?? (defaults.object(forKey: pending) == nil) else {
                    FlintStorageDiagnostics.note("Pair record conflict or invalid format"); return nil
                }
                let state = Snapshot(defaults, url, record.image, bytes)
                state.undo = record.undo
                thread[held] = state
            } else {
                // Once a baseline file exists, losing it must not resurrect stale preferences.
                var info = stat()
                guard fstat(fd, &info) == 0 else { FlintStorageDiagnostics.note("Pair lock inspection", errno); return nil }
                guard info.st_size == 0 else { FlintStorageDiagnostics.note("Pair record missing"); return nil }
                guard let image = Image.read(defaults) else {
                    FlintStorageDiagnostics.note("Legacy pair format invalid"); return nil
                }
                let state = Snapshot(defaults, url, image, nil)
                if defaults.object(forKey: pending) != nil {
                    guard locked, recover, Bundle.main.bundleURL.pathExtension != "appex", restore(state),
                          state.undo == nil || (ftruncate(fd, 1) == 0 && fsync(fd) == 0) else {
                        FlintStorageDiagnostics.note("Legacy pair recovery unavailable"); return nil
                    }
                }
                if !locked {
                    guard defaults.ruleReadReady, defaults.object(forKey: pending) == nil,
                          Image.read(defaults) == image, try read(url) == nil else { return nil }
                }
                thread[held] = state
            }
        } catch { FlintStorageDiagnostics.note("Pair record read", error: error); return nil }
        snapshot?.writable = locked
        snapshot?.lockFD = fd
        defer { thread.removeObject(forKey: held) }
        return try body()
    }

    static func configData(in defaults: UserDefaults) -> Data? {
        access(defaults) { object(sleep, in: defaults) as? Data } ?? nil
    }

    /// Nested access returns the in-memory image. Reopen the published name
    /// while we still own the pair lock and verify the entire generation.
    static func verifiesPublished(_ expected: FlintSleepConfig, in defaults: UserDefaults) -> Bool {
        guard let state = snapshot, state.owner === defaults, state.writable,
              (defaults as? FlintPairFixture)?.permitsPublishedRead != false,
              let bytes = try? read(state.url), bytes == state.bytes,
              let record = decode(bytes), record.image == state.image,
              record.image.initialized == 1, let data = record.image.config,
              (try? JSONDecoder().decode(FlintSleepConfig.self, from: data)) == expected else {
            FlintStorageDiagnostics.note("Published Sleep readback unconfirmed")
            return false
        }
        return true
    }

    static func established(in defaults: UserDefaults) -> Bool {
        // Initialization evidence only: an unrelated limit callback needn't acquire the
        // editor lock. Rename exposes either complete generation, never the staging bytes.
        access(defaults, readOnlyScope: true) {
            object(schedules.marker, in: defaults) != nil ||
                (object(schedules.rawValue, in: defaults) != nil && defaults.ruleObject(schedules.ownership) != nil)
        } == true
    }

    static var hasRecord: Bool { snapshot?.bytes != nil }

    static func legacyReady(_ defaults: UserDefaults?) -> Bool {
        guard let defaults, defaults.ruleReadReady else { return false }
        return defaults.object(forKey: pending) == nil || ready(defaults, recover: true)
    }

    static func ready(_ defaults: UserDefaults?, recover: Bool = false, timeout: TimeInterval = 0) -> Bool {
        guard let defaults else { return false }
        return access(defaults, recover: recover, timeout: timeout) { true } == true
    }

    static func readiness(_ defaults: UserDefaults?, recover: Bool = false,
                          readOnlyScope: Bool = false, timeout: TimeInterval = 0) -> Readiness {
        guard let defaults else { return .unavailable }
        var contended = false
        if access(defaults, recover: recover, readOnlyScope: readOnlyScope, timeout: timeout,
                  onContention: { contended = true }, { true }) == true {
            return .ready
        }
        return contended ? .contended : .unavailable
    }

    /// Reconciler storage gate: waits briefly for transient monitor lock contention, and if
    /// still contended verifies read-only storage integrity (distinguishing ordinary cross-process
    /// lock contention from corrupt storage or an unrecovered legacy pending journal).
    static func readyForReconciler(_ defaults: UserDefaults?, timeout: TimeInterval = 0.1) -> Bool {
        switch readiness(defaults, recover: true, timeout: timeout) {
        case .ready:
            return true
        case .unavailable:
            return false
        case .contended:
            return readiness(defaults, recover: false, readOnlyScope: true, timeout: 0) == .ready
        }
    }

    private static func restore(_ state: Snapshot) -> Bool {
        let defaults = state.owner
        guard let bytes = defaults.data(forKey: pending), bytes.count > 32,
              Data(SHA256.hash(data: bytes.dropFirst(32))) == bytes.prefix(32),
              let journal = try? PropertyListDecoder().decode(Journal.self, from: bytes.dropFirst(32)),
              journal.version == 1, let current = Image.read(defaults), current == state.image,
              journal.owns(current) else { return false }
        let old = journal.before
        if defaults.usesRuleIndex {
            state.undo = Undo(digest: Data(SHA256.hash(data: bytes)), interrupted: current)
            return publish(old, state: state)
        }
        // Replay is idempotent, including a crash during restoration. A third value
        // (a newer edit or an unknown representation) fences the entire recovery.
        if current.rules != old.rules { defaults.set(old.rules, forKey: schedules.rawValue) }
        if current.marker != old.marker { defaults.set(old.marker, forKey: schedules.marker) }
        if current.config != old.config { defaults.set(old.config, forKey: sleep) }
        if current.initialized != old.initialized { defaults.set(old.initialized, forKey: initialized) }
        guard defaults.flintSynchronize(), Image.read(defaults) == old else { return false }
        // Legacy undo only. Even an unconfirmed deletion now leaves the verified BEFORE image.
        guard defaults.data(forKey: pending) == bytes else { return false }
        defaults.removeObject(forKey: pending)
        guard defaults.flintSynchronize(), defaults.object(forKey: pending) == nil else { return false }
        state.image = old
        return true
    }

    /// No preference write, journal retirement or other fallible operation follows rename.
    static func commit(_ config: Data? = nil, rules: Data? = nil, marker: Data? = nil,
                       in defaults: UserDefaults) -> Bool {
        guard let state = snapshot, state.owner === defaults, state.writable else { return false }
        var after = state.image
        if let config { after.config = config; after.initialized = 1 }
        if let rules { after.rules = rules }
        if let marker { after.marker = marker }
        // Establish the unchanged legacy image before marking the lock inode. Interruption
        // anywhere in this bootstrap still reads exactly the pre-edit values.
        if state.bytes == nil, !publish(state.image, state: state) { return false }
        var info = stat()
        guard fstat(state.lockFD, &info) == 0 else {
            FlintStorageDiagnostics.note("Pair commit lock inspection", errno); return false
        }
        if info.st_size == 0 {
            guard ftruncate(state.lockFD, 1) == 0, fsync(state.lockFD) == 0 else {
                FlintStorageDiagnostics.note("Pair ownership marker", errno); return false
            }
        }
        return publish(after, state: state)
    }

    private static func publish(_ after: Image, state: Snapshot) -> Bool {
        let defaults = state.owner
        guard let payload = try? PropertyListEncoder().encode(Record(version: 1, image: after, undo: state.undo)) else { return false }
        let bytes = Data(SHA256.hash(data: payload)) + payload
        let stage = state.url.appendingPathExtension("stage")
        func permits(_ step: Step) -> Bool { (defaults as? FlintPairFixture)?.permits(step) ?? true }
        // Only the lock owner touches staging. A crash may leave an uncommitted file.
        guard permits(.create) else { return false }
        guard unlink(stage.path) == 0 || errno == ENOENT else {
            FlintStorageDiagnostics.note("Pair staging preparation", errno); return false
        }
        let fd = open(stage.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { FlintStorageDiagnostics.note("Pair staging open", errno); return false }
        let wrote = permits(.protect) && protect(stage) && permits(.write) &&
            bytes.withUnsafeBytes {
                let count = write(fd, $0.baseAddress, $0.count)
                if count < 0 { FlintStorageDiagnostics.note("Pair staging write", errno) }
                return count == $0.count
            }
        let synced = wrote && permits(.sync) && fsync(fd) == 0
        if wrote && !synced { FlintStorageDiagnostics.note("Pair staging sync", errno) }
        let closed = close(fd) == 0
        if !closed { FlintStorageDiagnostics.note("Pair staging close", errno) }
        do {
            guard synced, closed, permits(.close), permits(.verify), try read(stage) == bytes,
                  let record = decode(bytes), record.image == after, record.undo == state.undo,
                  defaults.ruleReadReady, state.undo?.matches(defaults) ?? (defaults.object(forKey: pending) == nil),
                  try read(state.url) == state.bytes, state.bytes != nil || Image.read(defaults) == state.image,
                  permits(.replace) else { FlintStorageDiagnostics.note("Pair commit unverified"); return false }
            guard rename(stage.path, state.url.path) == 0 else {
                FlintStorageDiagnostics.note("Pair replacement", errno); return false
            }
            guard FlintStorageLock.syncParentDirectory(of: state.url, stage: "Pair directory sync") == 0 else {
                return false
            }
        } catch { FlintStorageDiagnostics.note("Pair commit readback", error: error); return false }
        state.bytes = bytes
        state.image = after
        return true
    }
}
