import Foundation
import Darwin
#if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)

/// Serializes host/extension read–check–arm–save operations. Easy mutations need no ledger,
/// but still need a cross-process revision check. Never falls back to an unlocked mutation.
enum FlintRuleStoreLock {
    enum InitializationReadiness: Equatable { case ready, contended, failed }
    private enum LockResult<Value> { case value(Value), contended, failed }
    private static let local = NSRecursiveLock()
    private final class AfterUnlock: NSObject {
        var actions: [() -> Void] = []
        var notify = false
    }
    private static let ownerKey = "FlintRuleStoreLock.environment"
    // Foundation can spell the same sandbox root /var or /private/var. Resolve
    // the parent for thread ownership only; never rewrite the authorized I/O URL.
    private static func ownershipKey(_ directory: URL) -> String {
        let parent = directory.deletingLastPathComponent().resolvingSymlinksInPath()
        return "FlintRuleStoreLock." + parent.appendingPathComponent(directory.lastPathComponent, isDirectory: true).path
    }
    static var currentEnvironment: FlintRuleReloadEnvironment? {
        Thread.current.threadDictionary[ownerKey] as? FlintRuleReloadEnvironment
    }
    static func withLock<T>(environment: FlintRuleReloadEnvironment, _ body: () -> T) -> T? {
        guard let directory = environment.lockDirectory else {
            FlintStorageDiagnostics.note("Rule container unavailable"); return nil
        }
        let key = ownershipKey(directory)
        if Thread.current.threadDictionary[key] != nil { return body() }
        guard prepareInitialization(environment: environment) else {
            FlintStorageDiagnostics.note("Rule initialization incomplete"); return nil
        }
        let afterKey = key + ".afterUnlock"
        // Pass preparation can re-enter before domainLock installs its owner.
        // Both entries must enqueue on the outer transition's registration.
        let pending = Thread.current.threadDictionary[afterKey] as? AfterUnlock
        let after = pending ?? AfterUnlock()
        if pending == nil { Thread.current.threadDictionary[afterKey] = after }
        var result: T?
        let acquired = environment.withTransitionBoundary {
            result = domainLock(directory: directory) {
                let thread = Thread.current.threadDictionary
                let previous = thread[ownerKey]
                thread[ownerKey] = environment
                defer {
                    if let previous { thread[ownerKey] = previous }
                    else { thread.removeObject(forKey: ownerKey) }
                }
                return body()
            }
        }
        if !acquired { FlintStorageDiagnostics.note("Session or pass transition unavailable") }
        if result != nil { after.notify = true }
        if pending == nil {
            Thread.current.threadDictionary.removeObject(forKey: afterKey)
            after.actions.forEach { $0() }
            if after.notify { FlintRuleMonitor.transitionReleased(environment) }
        }
        return acquired ? result : nil
    }

    @discardableResult
    static func prepareInitialization(environment: FlintRuleReloadEnvironment,
                                      timeout: TimeInterval = Thread.isMainThread ? 0 : 2) -> Bool {
        initializationReadiness(environment: environment, timeout: timeout) == .ready
    }

    static func initializationReadiness(environment: FlintRuleReloadEnvironment,
                                        timeout: TimeInterval = Thread.isMainThread ? 0 : 2) -> InitializationReadiness {
        guard let defaults = environment.defaults else {
            FlintStorageDiagnostics.note("Rule preferences unavailable"); return .failed
        }
        guard FlintSleepPair.legacyReady(defaults) else { return .failed }
        switch FlintRuleInitialization.receipt(in: defaults) {
        case .complete: return .ready
        case .invalid: FlintStorageDiagnostics.note("Invalid initialization receipt"); return .failed
        case .absent:
            // Each domain has its own evidence. A sibling's presence cannot skip another
            // domain's one-time upgrade initialization.
            if FlintRuleStoreKey.allCases.allSatisfy({ $0 == .schedules ? FlintSleepPair.established(in: defaults) :
                defaults.ruleObject($0.marker) != nil
                || (defaults.ruleObject($0.rawValue) != nil && defaults.ruleObject($0.ownership) != nil) }) { return .ready }
        case .preparing: break
        }
        // Initialization takes only the domain lock, never a ledger/session lock. Taking it
        // before withTransitionBoundary prevents first-launch ledger creation from becoming
        // false legacy evidence. Upgrade evidence uses only read-only ledger peek, no lock.
        switch domainLockResult(directory: environment.lockDirectory, timeout: timeout, {
            FlintRuleInitialization.prepare(environment: environment)
        }) {
        case let .value(ready): return ready ? .ready : .failed
        case .contended: return .contended
        case .failed: return .failed
        }
    }

    static func afterUnlock(environment: FlintRuleReloadEnvironment, _ action: @escaping () -> Void) {
        guard let directory = environment.lockDirectory else { action(); return }
        let key = ownershipKey(directory) + ".afterUnlock"
        if let pending = Thread.current.threadDictionary[key] as? AfterUnlock { pending.actions.append(action) }
        else { action() }
    }

    private static func domainLock<T>(directory: URL?, timeout: TimeInterval = 2, _ body: () -> T) -> T? {
        guard case let .value(result) = domainLockResult(directory: directory, timeout: timeout, body) else { return nil }
        return result
    }

    private static func domainLockResult<T>(directory: URL?, timeout: TimeInterval, _ body: () -> T) -> LockResult<T> {
        guard let directory else { return .failed }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !local.try() {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                FlintStorageDiagnostics.note("Rule process lock busy"); return .contended
            }
            usleep(10_000)
        }
        defer { local.unlock() }
        let key = ownershipKey(directory)
        if Thread.current.threadDictionary[key] != nil { return .value(body()) }
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { FlintStorageDiagnostics.note("Rule directory creation", error: error); return .failed }
        let fd = FlintStorageLock.openFile(directory.appendingPathComponent("mutation.lock"), stage: "Rule lock open")
        guard fd >= 0 else { return .failed }
        defer { close(fd) }
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EAGAIN || code == EINTR else {
                FlintStorageDiagnostics.note("Rule lock acquire", code); return .failed
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                FlintStorageDiagnostics.note("Rule lock busy", code); return .contended
            }
            usleep(10_000)
        }
        defer { flock(fd, LOCK_UN) }
        Thread.current.threadDictionary[key] = true
        defer { Thread.current.threadDictionary.removeObject(forKey: key) }
        return .value(body())
    }
}
#endif
