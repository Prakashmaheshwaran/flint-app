import Foundation
#if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
import DeviceActivity
import Darwin
import CryptoKit

/// The extension's narrow integration seam. Exact activity + event revisions and the persisted
/// logical end are checked before any store write. No session or credit-expiry ownership here.
public final class FlintRuleMonitor {
    public enum Callback { case start, end, threshold(String) }
    private let env: FlintRuleReloadEnvironment
    public init() { env = .live }
    init(environment: FlintRuleReloadEnvironment) { env = environment }

    @discardableResult
    public func handle(_ callback: Callback, activity: String, prepareSchedule: () -> Bool = { true }) -> Bool {
        let domain = FlintRuleStoreKey.allCases.first { activity.hasPrefix($0.prefix) }
        guard let domain else { return false }
        var contended = false
        if domain == .schedules {
            guard let defaults = env.defaults else { return true }
            // A synchronous callback inside a save must not observe the writer's snapshot
            // or try to acquire the session transition from inside the pair lock.
            if FlintSleepPair.insideAccess {
                deferSchedules(activity, wait: false)
                return true
            }
            guard FlintSleepPair.access(defaults, onContention: { contended = true }, { true }) == true else {
                if contended { deferSchedules(activity, wait: true) }
                return true
            }
            guard prepareSchedule() else {
                deferSchedules(activity, wait: false)
                return true
            }
        }
        defer { env.reconcileRemovalGuard() }
        if case let .threshold(event) = callback { env.observeLimitThreshold(activity, event) }
        let acquired: Void? = FlintRuleStoreLock.withLock(environment: env) {
            switch domain {
            case .schedules:
                guard let defaults = env.defaults else { return }
                _ = FlintSleepPair.access(defaults, onContention: { contended = true }) {
                    process(FlintScheduleRule.self, callback: callback, activity: activity)
                }
            case .limits: process(FlintLimitRule.self, callback: callback, activity: activity)
            case .openLimits: process(FlintOpenLimitRule.self, callback: callback, activity: activity)
            }
        }
        if contended {
            deferSchedules(activity, wait: true)
        } else if acquired == nil {
            switch domain {
            case .schedules:
                deferSchedules(activity, wait: false)
                restorePositiveSnapshot(FlintScheduleRule.self, callback: callback, activity: activity)
            case .limits: restorePositiveSnapshot(FlintLimitRule.self, callback: callback, activity: activity)
            case .openLimits: restorePositiveSnapshot(FlintOpenLimitRule.self, callback: callback, activity: activity)
            }
            env.recordState(domain.domain, .init(enabled: env.loadHealth().domains[domain.domain]?.enabled ?? 0,
                attempted: 0, armed: 0, failures: [.init(activityName: activity,
                    reason: "Rule transition is busy. Readable current start/threshold protection was retained; retry reconciliation.")]))
        }
        return true // includes unavailable: preserve protection, never fall through to stale cleanup
    }

    // Keep only the activity identity for retirement. Never replay an edge, timestamp
    // or policy snapshot. Unique receipts prevent a drain from consuming a later wake.
    private static let pending = "FlintScheduleChecks"
    private static let checks = FlintScheduleChecks.domain
    private static let draining = "FlintRuleMonitor.draining"
    private static let queue = DispatchQueue(label: "app.flint.schedule-reconcile")
    // Coalesce wakeups, including a release racing the end of an earlier drain.
    private static let wake: DispatchSourceUserDataAdd = {
        let source = DispatchSource.makeUserDataAddSource(queue: queue)
        source.setEventHandler {
            guard let defaults = UserDefaults.flintGroup, let directory = FlintSleepPair.directory(defaults) else { return }
            FlintRuleMonitor().drainSchedules(in: directory)
        }
        source.activate()
        return source
    }()

    private static func requests(in directory: URL) -> [URL] {
        let folder = directory.appendingPathComponent(pending, isDirectory: true)
        var parent = stat()
        guard lstat(folder.path, &parent) == 0, parent.st_mode & S_IFMT == S_IFDIR else { return [] }
        return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter {
                var info = stat()
                return $0.pathExtension == "request" && lstat($0.path, &info) == 0
                    && info.st_mode & S_IFMT == S_IFREG
            }) ?? []
    }

    // Called only after LOCK_UN, on both successful and failed writes. The caller may
    // still hold session, domain or ledger locks. Never synchronously enter policy here.
    static func pairReleased(in directory: URL, defaults: UserDefaults) {
        guard Thread.current.threadDictionary[draining] == nil else { return }
        if defaults === UserDefaults.flintGroup {
            guard FlintSleepPair.directory(defaults) == directory else { return }
            wake.add(data: 1)
        } else if let environment = FlintRuleStoreLock.currentEnvironment, environment.defaults === defaults,
                  !requests(in: directory).isEmpty {
            queue.async { FlintRuleMonitor(environment: environment).drainSchedules(in: directory) }
        }
    }

    // The outer transition may outlast a worker's lock budget. Kick again after
    // that transition, preserving the writer's own injected environment in tests.
    static func transitionReleased(_ environment: FlintRuleReloadEnvironment) {
        guard Thread.current.threadDictionary[draining] == nil, let defaults = environment.defaults,
              let directory = FlintSleepPair.directory(defaults) else { return }
        if defaults === UserDefaults.flintGroup {
            wake.add(data: 1)
        } else if !FlintSleepPair.insideAccess,
                  environment.scheduleStoreMismatch != nil || !requests(in: directory).isEmpty,
                  FlintSleepPair.ready(defaults) {
            queue.async { FlintRuleMonitor(environment: environment).drainSchedules(in: directory) }
        }
    }

    // A directory lease needs no new file on a full volume. Producers share it
    // through publication of the receipt or error. A resolver never waits for
    // producers, and producers release it before entering a policy transition.
    private static func producerLease(in directory: URL) -> Int32 {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return -1 }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.1
        repeat {
            if flock(fd, LOCK_SH | LOCK_NB) == 0 { return fd }
            guard errno == EWOULDBLOCK || errno == EINTR else { break }
            usleep(1_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        close(fd)
        return -1
    }

    private func deferSchedules(_ activity: String, wait: Bool) {
        guard let defaults = env.defaults, let directory = FlintSleepPair.directory(defaults) else { return }
        var lease = Self.producerLease(in: directory)
        // If a resolver is stalled inside its final check, invalidate its
        // acknowledgement before publishing anything outside the lease.
        if lease < 0 { env.scheduleCheckStore?.reportScheduleCheck(queued: true) }
        defer {
            if lease >= 0 { close(lease) }
        }
        let folder = directory.appendingPathComponent(Self.pending, isDirectory: true)
        let queued: Bool
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(UUID().uuidString + ".request")
            let bytes = Data(activity.utf8)
            let receipt = Data(SHA256.hash(data: bytes)) + bytes
            try receipt.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            queued = true
        } catch { queued = false }
        if wait {
            // Wait only outside policy locks. Probe and release before taking the normal
            // session -> rule -> pair order. The writer also checks the marker on exit.
            let probe = open(directory.appendingPathComponent("flint-sleep-pair.lock").path,
                             O_RDWR | O_CLOEXEC | O_NOFOLLOW)
            var available = false
            if probe >= 0 {
                let deadline = ProcessInfo.processInfo.systemUptime + 1
                repeat {
                    if flock(probe, LOCK_EX | LOCK_NB) == 0 { available = true; break }
                    guard errno == EWOULDBLOCK || errno == EINTR else { break }
                    usleep(10_000)
                } while ProcessInfo.processInfo.systemUptime < deadline
                close(probe)
            }
            if available {
                if lease >= 0 { close(lease); lease = -1 }
                if drainSchedules(in: directory, fallback: queued ? nil : activity) { return }
                lease = Self.producerLease(in: directory)
            }
        }
        if queued && !FlintSleepPair.insideAccess {
            Self.transitionReleased(env)
        }
        if !queued || (wait && !Self.requests(in: directory).isEmpty) {
            env.scheduleCheckStore?.reportScheduleCheck(queued: queued)
        }
    }

    // A failed enumeration, symlink, unexpected entry or unfinished atomic write
    // is not evidence of an empty queue. Only an absent directory or empty listing is.
    private static func queueIsEmpty(in directory: URL) -> Bool {
        let folder = directory.appendingPathComponent(pending, isDirectory: true)
        var info = stat()
        if lstat(folder.path, &info) != 0 { return errno == ENOENT }
        guard info.st_mode & S_IFMT == S_IFDIR else { return false }
        return (try? FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty) == true
    }

    // Only called under session -> domain -> pair. Compare the original report
    // again after verification so an intervening failure cannot be acknowledged.
    private func resolveWarning(_ original: FlintArmingHealth.DomainReport?, versions: [String: String]?, in directory: URL,
                                defaults: UserDefaults) -> Bool {
        guard var report = original, let store = env.scheduleCheckStore, let versions,
              let verify = env.verifyScheduleStore,
              let rules = FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: defaults,
                  at: env.clock.now(), migrating: false, recoveryDirectory: env.recoveryDirectory),
              rules.allSatisfy({ rule in
                  let current = rule.enabled ? rule.occurrence(at: env.clock.now(), clock: env.clock) : nil
                  return rule.protection != nil && rule.protection?.occurrence == current && verify(rule, current != nil)
              }), env.recoveryGate().permitsApplication else { return false }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, defaults.ruleReadReady,
              env.loadHealth().domains[Self.checks] == original, Self.queueIsEmpty(in: directory) else { return false }
        report.failures.removeAll(where: FlintScheduleChecks.owns)
        return store.resolveScheduleChecks(versions) && env.loadHealth().domains[Self.checks] == report
    }

    // Plain legacy receipts still prompt a full check, but only an intact receipt
    // can identify a retired store. Never follow links or block on special files.
    private static func retirementName(_ file: URL) throws -> String? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
              (33...512).contains(info.st_size) else { return nil }
        var data = Data(count: Int(info.st_size))
        guard data.withUnsafeMutableBytes({ read(fd, $0.baseAddress, $0.count) }) == info.st_size else {
            throw CocoaError(.fileReadUnknown)
        }
        guard Data(SHA256.hash(data: data.dropFirst(32))) == data.prefix(32),
              let name = String(data: data.dropFirst(32), encoding: .utf8),
              let id = FlintRuleActivity.ruleID(name, prefix: FlintRuleStoreKey.schedules.prefix),
              !id.isEmpty, id.utf8.count <= 100 else { return nil }
        return name
    }

    // A full disk can prevent *all* evidence of delivery. Compare durable occurrence
    // metadata and actual stores on the next access, even in a fresh process.
    // Never request repair to arm an active rule whose OS monitor is not observed (P1-6).
    private func needsRepair(_ rules: [FlintScheduleRule]) -> Bool {
        rules.contains { rule in
            let current = rule.enabled ? rule.occurrence(at: env.clock.now(), clock: env.clock) : nil
            if rule.protection?.occurrence != current { return true }
            guard let mismatch = env.scheduleStoreMismatch else { return false }
            if current != nil {
                return env.hasObservedMonitor(rule) && mismatch(rule, true)
            }
            return mismatch(rule, false)
        }
    }

    @discardableResult
    func drainSchedules(in directory: URL, fallback: String? = nil) -> Bool {
        guard let defaults = env.defaults, !FlintSleepPair.insideAccess,
              FlintSleepPair.directory(defaults) == directory else { return false }
        let thread = Thread.current.threadDictionary
        guard thread[Self.draining] == nil else { return false }
        thread[Self.draining] = true
        defer { thread.removeObject(forKey: Self.draining) }
        // A suspended store is intentionally empty. Don't keep replaying a live
        // pass on every read. Recheck after the serialized transition as well.
        guard env.recoveryGate().permitsApplication else { return false }
        let report = env.loadHealth().domains[Self.checks]
        let warning = report?.failures.contains(where: FlintScheduleChecks.owns) == true ? report : nil
        let versions = warning == nil ? nil : env.scheduleCheckStore?.scheduleCheckVersions()
        if fallback == nil && Self.requests(in: directory).isEmpty {
            // Avoid a policy transition (and any writes or status notifications) on
            // ordinary reads. Never carry this hint across the transition boundary.
            guard let data = FlintSleepPair.scheduleHint(in: directory, defaults: defaults),
                  let rules = try? JSONDecoder().decode([FlintScheduleRule].self, from: data),
                  rules.allSatisfy({ $0.validationIssue == nil }) else { return false }
            guard needsRepair(rules) || warning != nil else { return true }
        }
        var reconciled = false
        var resolved = false
        let completed = FlintRuleStoreLock.withLock(environment: env) {
            FlintSleepPair.access(defaults) {
                guard env.recoveryGate().permitsApplication else { return false }
                let files = Self.requests(in: directory)
                if files.isEmpty && fallback == nil && warning != nil {
                    guard let current = FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules,
                        from: defaults, at: env.clock.now(), migrating: false,
                        recoveryDirectory: env.recoveryDirectory) else { return false }
                    if !needsRepair(current) {
                        resolved = resolveWarning(warning, versions: versions, in: directory, defaults: defaults)
                        return true
                    }
                }
                var activities = Set([fallback].compactMap { $0 })
                var readable: [URL] = []
                for file in files {
                    do {
                        if let name = try Self.retirementName(file) { activities.insert(name) }
                        readable.append(file)
                    } catch { continue }
                }
                guard !readable.isEmpty || files.isEmpty || fallback != nil else { return false }
                // A single freeze commits expired occurrences and clears their stores.
                // Reapply every currently active owner, including overlapping windows
                // and replacements whose revision changed while the writer held the lock.
                guard FlintRuleArbiter(environment: env).applyQueued(FlintScheduleRule.self),
                      let rules = env.observedRules(FlintScheduleRule.self) else { return false }
                guard !files.isEmpty || fallback != nil || needsRepair(rules) else { return true }
                guard let freeze = env.freezeOccurrencesResult(rules) else { return false }
                let frozen = freeze.rules
                var applied = !freeze.applyFailed
                for rule in frozen {
                    if rule.enabled && rule.occurrence(at: env.clock.now(), clock: env.clock) != nil {
                        // Never arm a shield without verifying an observed OS monitor (P1-6).
                        guard env.hasObservedMonitor(rule) else { continue }
                        if !freeze.applied.contains(rule.id), !env.applyProtection(rule) { applied = false }
                    } else if (!rule.enabled || rule.protection?.occurrence == nil) && env.scheduleStoreMismatch?(rule, false) == true {
                        env.clearStore(rule.storeName)
                    }
                }
                let pendingCleanups = FlintPendingRuleCleanup.load(
                    prefix: FlintRuleStoreKey.schedules.prefix, from: env.defaults
                )
                for activity in activities where !frozen.contains(where: { $0.enabled && $0.activityName == activity }) {
                    var shouldClearPending = false
                    if FlintRuleActivity.ruleID(activity, prefix: FlintRuleStoreKey.schedules.prefix) != nil {
                        if pendingCleanups.contains(activity) {
                            FlintRuleCleanup.clearPending(activity, rules: frozen, environment: env)
                            shouldClearPending = true
                        } else {
                            FlintRuleCleanup.clearRemoved(activity, rules: frozen, environment: env)
                        }
                    }
                    env.center.stopMonitoring([.init(activity)])
                    if shouldClearPending {
                        FlintPendingRuleCleanup.clear([activity], in: env.defaults)
                    }
                }
                guard applied else { return false }
                reconciled = true
                var removed = readable.count == files.count
                for file in readable where unlink(file.path) != 0 && errno != ENOENT { removed = false }
                if removed {
                    resolved = resolveWarning(warning, versions: versions, in: directory, defaults: defaults)
                }
                return removed
            } ?? false
        } == true
        if completed && (reconciled || resolved) {
            if reconciled { env.reconcileRemovalGuard() }
            env.publishStatus()
        }
        return completed
    }

    private func process<Rule: FlintGatedRule>(_ type: Rule.Type, callback: Callback, activity: String) {
        if Rule.domain == .openLimits { env.reconcileOpenCredits() }
        let preservingLimitActivity: (activity: String, event: String)?
        if case let .threshold(event) = callback, Rule.domain == .limits {
            preservingLimitActivity = (activity: activity, event: event)
        } else {
            preservingLimitActivity = nil
        }
        guard FlintRuleArbiter(environment: env).applyQueued(type, preservingLimitActivity: preservingLimitActivity),
              let all = env.observedRules(type) else {
            restorePositiveSnapshot(type, callback: callback, activity: activity, markThreshold: true)
            env.recordState(Rule.domain.domain, FlintDesiredRules.unavailable(Rule.domain.domain, previous: env.loadHealth()))
            return
        }
        guard let index = all.firstIndex(where: { $0.activityName == activity && $0.enabled }) else {
            // Close the crash window between `save(all)` (disabling/deleting/ending a rule,
            // moving a schedule to an inactive window, or rolling over a daily Time Limit)
            // and `finish()` (P1-8): clear orphaned stores when no active replacement revision
            // owns the shared store, then stop the stale activity. Ignore unrelated unheld
            // foreign threshold/start probes that have no disabled rule, pending cleanup, or
            // live store.
            var shouldClearPending = false
            if let id = FlintRuleActivity.ruleID(activity, prefix: Rule.domain.prefix) {
                let isRegistered = env.center.activities.contains(.init(activity))
                let matchesDisabledOrEnded = isRegistered && all.contains { rule in
                    rule.id == id && (!rule.enabled || (rule.absoluteWindow.map {
                        FlintRuleOccurrenceClock.isOver($0, for: rule, clock: env.clock)
                    } ?? false))
                }
                let hasPendingCleanup = FlintPendingRuleCleanup.load(prefix: Rule.domain.prefix, from: env.defaults).contains(activity)
                let store = FlintRuleCleanup.storeName(forID: id, domain: Rule.domain)
                let hasRetainedStore = env.storeHasAppliedSettings?(store) == true
                let isRegisteredEnd: Bool
                if case .end = callback { isRegisteredEnd = isRegistered }
                else { isRegisteredEnd = false }
                if hasPendingCleanup {
                    FlintRuleCleanup.clearPending(activity, rules: all, environment: env)
                    shouldClearPending = true
                } else if matchesDisabledOrEnded || hasRetainedStore || isRegisteredEnd {
                    FlintRuleCleanup.clearRemoved(activity, rules: all, environment: env)
                }
            }
            env.center.stopMonitoring([.init(activity)])
            if shouldClearPending {
                FlintPendingRuleCleanup.clear([activity], in: env.defaults)
            }
            return
        }
        let rule = all[index]
        let now = env.clock.now()
        let current = rule.occurrence(at: now, clock: env.clock)
        let timeline = FlintRuleOccurrenceClock.date(for: rule, clock: env.clock)
        let normalDailyEndHandoff: Bool
        if case .end = callback, rule.window == nil, rule.absoluteWindow == nil,
           let expected = rule.protection?.occurrence,
           env.center.schedule(for: .init(rule.activityName))?.repeats == true,
           abs(now.timeIntervalSince(timeline)) <= FlintTimeIntegrity.discontinuityThreshold,
           !FlintRuleOccurrenceClock.isOver(expected, for: rule, clock: env.clock),
           expected.end.timeIntervalSince(timeline) <= FlintTimeIntegrity.endSlack {
            // Daily Time/Open Limits register 00:00:00 -> 23:59:59 while their logical day
            // ends at 00:00:00. A non-discontinuous 23:59:59 callback within `endSlack` is
            // the normal nightly handoff, not a premature end; keep protection until 00:00:00
            // without repairing the carrier or logging a false failure.
            normalDailyEndHandoff = true
        } else {
            normalDailyEndHandoff = false
        }
        let prematureEnd: Bool
        if case .end = callback, let expected = rule.protection?.occurrence {
            prematureEnd = !FlintRuleOccurrenceClock.isOver(expected, for: rule, clock: env.clock)
                && !normalDailyEndHandoff
        } else { prematureEnd = false }
        let prematureStart: Bool
        if case .start = callback {
            prematureStart = rule.templateOccurrence(at: now) != current
                && (current == nil || current == rule.protection?.occurrence)
        }
        else { prematureStart = false }
        if prematureEnd || prematureStart {
            // The native carrier follows editable wall time. Keep the exact old occurrence,
            // its exhausted threshold and shield, and repair the carrier to its logical end.
            if current != nil {
                if let limit = rule as? FlintLimitRule {
                    if limit.thresholdMinutes == 0 || env.timeLimitIsShielded(limit, now) { env.applyProtection(limit) }
                } else { applyPositive(rule, callback: callback) }
            }
            repairCarrier(rule, reason: prematureEnd ? "prematureEnd" : "prematureStart")
            return
        }
        let preservingLimitShields: Set<String>
        if case .threshold = callback, Rule.domain == .limits { preservingLimitShields = [rule.id] }
        else { preservingLimitShields = [] }
        guard let freeze = env.freezeOccurrencesResult(all, preservingLimitShields: preservingLimitShields) else {
            if case .end = callback {} else if current != nil { applyPositive(rule, callback: callback) }
            env.recordState(Rule.domain.domain, FlintDesiredRules.saveFailure(Rule.domain.domain, previous: env.loadHealth()))
            return
        }
        let frozen = freeze.rules
        let effective = frozen[index]
        switch callback {
        case .start:
            guard current != nil else { return }
            if !freeze.applied.contains(effective.id) {
                if let schedule = effective as? FlintScheduleRule { env.applyProtection(schedule) }
                else if let limit = effective as? FlintLimitRule {
                    if limit.thresholdMinutes == 0 { env.applyProtection(limit); env.markLimitThreshold(limit, now) }
                } else if let open = effective as? FlintOpenLimitRule { env.applyProtection(open) }
            }
        case .end:
            // A delayed old end, including a callback delivered after the next start, cannot
            // end the new window. A carrier's wall end alone is never release authority.
            if current != nil, !freeze.applied.contains(effective.id) {
                if let schedule = effective as? FlintScheduleRule { env.applyProtection(schedule) }
                else if let limit = effective as? FlintLimitRule, limit.thresholdMinutes == 0 {
                    env.applyProtection(limit); env.markLimitThreshold(limit, now)
                } else if let open = effective as? FlintOpenLimitRule { env.applyProtection(open) }
            }
            // A corrected wall carrier is finite. Register its successor at the trusted
            // boundary so the first repair does not silently disable recurring protection,
            // even when iOS prunes the completed finite carrier (`schedule(for:) == nil`)
            // before `intervalDidEnd` executes.
            let hasFiniteCarrier = effective.absoluteWindow == nil
                && env.center.schedule(for: .init(effective.activityName))?.repeats != true
            if hasFiniteCarrier
                || abs(now.timeIntervalSince(FlintRuleOccurrenceClock.date(for: effective, clock: env.clock))) > FlintTimeIntegrity.discontinuityThreshold {
                repairCarrier(effective, reason: "trustedBoundary")
            }
        case let .threshold(event):
            guard let limit = effective as? FlintLimitRule, event == limit.eventName, current != nil else { return }
            env.applyProtection(limit)
            env.markLimitThreshold(limit, now)
        }
    }

    private func repairCarrier<Rule: FlintGatedRule>(_ rule: Rule, reason: String) {
        guard rule.enabled, let window = rule.previewWindow(at: env.clock.now(), clock: env.clock) else { return }
        guard var rules = FlintDesiredRules.load(Rule.self, key: Rule.domain, from: env.defaults,
                at: env.clock.now(), migrating: false, recoveryDirectory: env.recoveryDirectory),
              let index = rules.firstIndex(where: { $0.id == rule.id && $0.activityName == rule.activityName }) else {
            recordRepair(rule, message: "\(reason): carrier repair skipped because saved rule state is unavailable.")
            return
        }
        let last = rules[index].protection?.carrierRepair
        guard last?.isValid != false else {
            recordRepair(rule, message: "\(reason): carrier repair budget unavailable; trusted protection retained without registering another carrier.")
            return
        }
        var rebootRepair = false
        if let last, last.occurrenceID == window.identity {
            if let elapsed = last.checkpoint.elapsed(until: .init(clock: env.clock)) {
                guard last.attempts < 6, elapsed >= 15 else {
                    recordRepair(rule, message: "\(reason): carrier repair skipped by its persisted spacing/attempt limit; trusted protection retained.")
                    return
                }
            } else { rebootRepair = true } // one eligible attempt on the newly observed boot
        }
        rules[index].protection?.carrierRepair = .init(occurrenceID: window.identity,
            checkpoint: .init(clock: env.clock), attempts: last?.occurrenceID == window.identity ? min(6, last!.attempts + 1) : 1)
        guard env.acceptSave(), FlintDesiredRules.save(rules, key: Rule.domain, to: env.defaults) else {
            recordRepair(rule, message: "\(reason): carrier repair skipped because its checkpoint could not be saved; trusted protection retained.")
            return
        }
        let request = rule.registration(clock: env.clock)
        var message = "\(reason): kept trusted occurrence and daily budget; repaired wall-clock carrier\(rebootRepair ? " after reboot" : "")."
        do {
            try env.center.startMonitoring(.init(request.name), during: request.schedule, events: request.events)
            if !env.center.activities.contains(.init(request.name)) || env.center.schedule(for: .init(request.name)) == nil {
                message = "\(reason): trusted protection retained; repaired carrier was not observed."
            }
        } catch { message = "\(reason): trusted protection retained; carrier repair failed: \(error.localizedDescription)" }
        recordRepair(rule, message: message)
    }

    private func recordRepair<Rule: FlintGatedRule>(_ rule: Rule, message: String) {
        let domain = "ruleTime." + Rule.domain.domain
        var report = env.loadHealth().domains[domain] ?? .init(enabled: 0, attempted: 0, armed: 0, failures: [])
        report.failures = Array((report.failures + [.init(activityName: rule.activityName, reason: message)]).suffix(64))
        env.record(domain, report)
    }

    /// No queue application, migration, counter reset or native retirement without the lock.
    /// Only add protection from an exact readable effective revision; END remains a no-op.
    private func restorePositiveSnapshot<Rule: FlintGatedRule>(_ type: Rule.Type, callback: Callback,
                                                              activity: String, markThreshold: Bool = false) {
        if case .end = callback { return }
        guard let all = FlintDesiredRules.load(type, key: Rule.domain, from: env.defaults,
            at: env.clock.now(), migrating: false, recoveryDirectory: env.recoveryDirectory),
              let rule = all.first(where: { $0.enabled && $0.activityName == activity }),
              rule.occurrence(at: env.clock.now(), clock: env.clock) != nil else { return }
        if case let .threshold(event) = callback {
            guard let limit = rule as? FlintLimitRule, event == limit.eventName else { return }
            applyPositive(limit, callback: callback)
            if markThreshold { env.markLimitThreshold(limit, env.clock.now()) }
        } else { applyPositive(rule, callback: callback) }
    }

    private func applyPositive<Rule: FlintGatedRule>(_ rule: Rule, callback: Callback) {
        if let schedule = rule as? FlintScheduleRule {
            env.applyProtection(schedule, addingOnly: true)
        } else if let limit = rule as? FlintLimitRule {
            if case .start = callback, limit.thresholdMinutes > 0 { return }
            env.applyProtection(limit, addingOnly: true)
        } else if let open = rule as? FlintOpenLimitRule {
            env.applyProtection(open, addingOnly: true)
        }
    }
}
#endif
