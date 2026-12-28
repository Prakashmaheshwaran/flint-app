import Foundation
#if canImport(DeviceActivity)
import DeviceActivity

/// Small OS seam: tests exercise real schedules/events against a fake center, never Screen Time.
protocol FlintActivityRegistering {
    var activities: [DeviceActivityName] { get }
    func schedule(for name: DeviceActivityName) -> DeviceActivitySchedule?
    func events(for name: DeviceActivityName) -> [DeviceActivityEvent.Name: DeviceActivityEvent]
    func startMonitoring(_ name: DeviceActivityName, during schedule: DeviceActivitySchedule,
                         events: [DeviceActivityEvent.Name: DeviceActivityEvent]) throws
    func stopMonitoring(_ names: [DeviceActivityName])
}

extension DeviceActivityCenter: FlintActivityRegistering {}

struct FlintActivityRegistration {
    let name: String
    let schedule: DeviceActivitySchedule
    var events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]
    // Schedule selection/day/allow-list edits are not represented in OS schedules/events.
    var configurationChanged = false
    /// End of the current or most recently started window (never a future window's end).
    /// A future value therefore means that window contains now. nil for Open Limits.
    var retainedUntil: Date? = nil
    /// Rule's trusted timeline instant for comparing `retainedUntil` and saved receipts.
    /// Defaults to `reconcile`'s `now` parameter when nil.
    var retainedNow: Date? = nil
    var definition: FlintActivityDefinition { .init(schedule: schedule, events: events) }

    static func reconcile(
        _ desired: [Self],
        prefix: String,
        enabled: Int,
        validationFailures: [FlintArmingHealth.Failure],
        center: FlintActivityRegistering = DeviceActivityCenter(),
        defaults: UserDefaults? = .flintGroup,
        now: Date = Date(),
        onRemove: (String) -> Void = { _ in }
    ) -> FlintArmingHealth.DomainReport {
        let wanted = Set(desired.map { DeviceActivityName($0.name) })
        // Client-side refusal does not authorize retiring an already armed version of that
        // rule. Keep its native end and last-good store within their saved finite bounds.
        let invalidIDs = Set(validationFailures.compactMap { FlintRuleActivity.ruleID($0.activityName, prefix: prefix) })
        func invalid(_ name: String) -> Bool {
            FlintRuleActivity.ruleID(name, prefix: prefix).map(invalidIDs.contains) ?? false
        }
        let before = Set(center.activities)
        var definitions = FlintActivityDefinition.load(from: defaults)
        let retainedRead = FlintRetainedProtection.load(from: defaults)
        var retained: [String: FlintRetainedProtection.Receipt]
        switch retainedRead {
        case .available(let receipts): retained = receipts
        case .unavailable: retained = [:]
        }
        let removed = before.filter { $0.rawValue.hasPrefix(prefix) && !wanted.contains($0) && !invalid($0.rawValue) }
        // A removed cause can still have a retained store after its native activity vanished.
        let removedReceipts = retained.filter {
            $0.key.hasPrefix(prefix) && !wanted.contains(.init($0.key)) && !$0.value.cleared && !invalid($0.key)
        }.map(\.key)
        var attempted = 0
        var armed = 0
        var failures = validationFailures
        var accepted: Set<String> = []
        for request in desired {
            let expected = request.definition
            let name = DeviceActivityName(request.name)
            let liveSchedule = before.contains(name) ? center.schedule(for: name) : nil
            let liveEvents = liveSchedule != nil ? center.events(for: name) : [:]
            let eventsMatch = liveSchedule != nil && expected.matchesLiveEvents(liveEvents)
            let matchesNative = liveSchedule.map {
                expected.matchesNative(schedule: $0, events: liveEvents)
            } ?? false
            if before.contains(name), liveSchedule != nil, !request.configurationChanged, eventsMatch,
               matchesNative || definitions[request.name] == expected {
                // Already held by iOS, with matching live events and requested definition.
                // No restart/callback churn.
                armed += 1
                accepted.insert(request.name)
                definitions[request.name] = expected
                continue
            }
            attempted += 1
            do {
                try center.startMonitoring(name, during: request.schedule, events: request.events)
                armed += 1
                accepted.insert(request.name)
                definitions[request.name] = expected
            } catch {
                // A refused replacement is not authority to erase a last-good registration or
                // shield (including a spent Time Limit or non-expiring Open-Limit shield).
                // A refused new attempt has no newly applied shield to clear. Report the fault.
                failures.append(.init(activityName: request.name, reason: String(describing: error)))
            }
        }
        // Observe after writes as well. Acceptance and observation are separate facts.
        let after = Set(center.activities)
        var eventMismatches: Set<String> = []
        let observed = desired.filter { request in
            let name = DeviceActivityName(request.name)
            let expected = request.definition
            guard accepted.contains(request.name),
                  after.contains(name),
                  center.schedule(for: name) != nil,
                  definitions[request.name] == expected else {
                return false
            }
            // Real name observation + accepted/persisted definition tolerates OS schedule
            // normalization beyond the fields above, but live usage events must still match
            // (including on persisted-definition hits and after a successful startMonitoring).
            guard expected.matchesLiveEvents(center.events(for: name)) else {
                eventMismatches.insert(request.name)
                return false
            }
            return true
        }.map(\.name).sorted()
        for request in desired where !observed.contains(request.name)
            && !failures.contains(where: { $0.activityName == request.name }) {
            let reason = eventMismatches.contains(request.name)
                ? "The requested usage event was missing or did not match in iOS after reconciliation."
                : "The requested registration was not observed in iOS after reconciliation."
            failures.append(.init(activityName: request.name, reason: reason))
        }
        // Retire only AFTER replacement registration/observation. A refused successor never
        // authorizes removal of its predecessor's end callback or last-good shield (PC-12).
        let retired = Set(removed.map(\.rawValue) + removedReceipts).filter { old in
            guard let id = FlintRuleActivity.ruleID(old, prefix: prefix),
                  let successor = desired.first(where: { FlintRuleActivity.ruleID($0.name, prefix: prefix) == id }) else { return true }
            return observed.contains(successor.name)
        }
        retired.forEach(onRemove)
        let stop = removed.filter { retired.contains($0.rawValue) }
        if !stop.isEmpty { center.stopMonitoring(Array(stop)) }
        definitions = definitions.filter { !retired.contains($0.key) }
        retained = retained.filter { !retired.contains($0.key) }
        // Do not cache accepted-but-unobserved requests as a later no-churn baseline.
        let previous = FlintActivityDefinition.load(from: defaults)
        for request in desired where !observed.contains(request.name) {
            definitions[request.name] = previous[request.name]
        }
        FlintActivityDefinition.save(definitions, to: defaults)
        let observedNames = Set(observed)
        var clearedThisPass: Set<String> = []
        var unbounded: Set<String> = []
        func clearRetained(_ name: String, reason: String) {
            if clearedThisPass.insert(name).inserted { onRemove(name) }
            let previousReasons = failures.filter { $0.activityName == name }.map(\.reason)
            failures.removeAll { $0.activityName == name }
            failures.append(.init(activityName: name,
                reason: ([reason] + previousReasons.filter { $0 != reason }).joined(separator: " ")))
        }
        // Acceptance can be unobserved without throwing. Evaluate every finite cause only
        // after the native read, including whether an older registration still has an end.
        let survivingPredecessors = Set(removed.map(\.rawValue)).subtracting(retired)
        for request in desired {
            guard let end = request.retainedUntil else { continue } // Open Limits have no finite expiry.
            let retainedNow = request.retainedNow ?? now
            let isObserved = observedNames.contains(request.name)
            let name = DeviceActivityName(request.name)
            let hasSurvivingPredecessorEnd = FlintRuleActivity.ruleID(request.name, prefix: prefix).map { id in
                survivingPredecessors.contains { old in
                    FlintRuleActivity.ruleID(old, prefix: prefix) == id
                        && after.contains(.init(old))
                        && center.schedule(for: .init(old)) != nil
                }
            } ?? false
            let hasEnd = (after.contains(name) && center.schedule(for: name) != nil) || hasSurvivingPredecessorEnd
            if isObserved {
                // Outside an active window, clear the abandoned store BEFORE dropping its
                // expired bound. A repaired current window has its own observed native end;
                // keep its shield even when an old window's receipt expired before this edit.
                if let receipt = retained[request.name], !receipt.cleared,
                   retainedNow >= receipt.endsAt, retainedNow >= end {
                    clearRetained(request.name,
                        reason: "The previous protection window ended before registration recovered. Its retained shield was cleared.")
                }
                retained.removeValue(forKey: request.name)
            } else if !hasEnd {
                unbounded.insert(request.name)
                guard case .available = retainedRead else {
                    // An unreadable old bound is never permission to pin a fresh deadline.
                    // Treat it as expired and leave the unreadable blob untouched.
                    clearRetained(request.name,
                        reason: "The retained protection deadline is unavailable. Its retained shield was cleared instead of extending it.")
                    continue
                }
                var receipt = retained[request.name] ?? .init(endsAt: end, cleared: false)
                if retainedNow >= receipt.endsAt, !receipt.cleared {
                    clearRetained(request.name,
                        reason: "The previous protection window ended without a registered end. Its retained shield was cleared.")
                    receipt.cleared = true
                }
                retained[request.name] = receipt
            }
        }
        for name in observed { retained.removeValue(forKey: name) }
        if case .available = retainedRead,
           !FlintRetainedProtection.save(retained, prefix: prefix, to: defaults) {
            // A write failure or newly unreadable blob cannot leave an unpersisted bound.
            for name in unbounded where retained[name]?.cleared != true && !clearedThisPass.contains(name) {
                clearRetained(name,
                    reason: "The retained protection deadline could not be saved. Its retained shield was cleared.")
            }
        }
        return .init(enabled: enabled, attempted: attempted, armed: armed, failures: failures,
                     observedActivities: observed)
    }
}

/// A schedule also depends on its selection, day gate and allow-list mode. Persist its last
/// accepted definition separately; never turn an unobserved/failed attempt into the new baseline.
enum FlintScheduleRegistrationState {
    private static let key = "flint.protection.scheduleDefinitions.v1"

    static func load(from defaults: UserDefaults? = .flintGroup) -> [String: FlintScheduleRule] {
        guard let defaults else { return [:] }
        let raw: Any?
        if defaults.usesRuleIndex {
            raw = defaults.ruleObject(key)
        } else {
            _ = defaults.flintSynchronize()
            raw = defaults.object(forKey: key)
        }
        guard let data = raw as? Data,
              let rules = try? JSONDecoder().decode([String: FlintScheduleRule].self, from: data) else { return [:] }
        return rules
    }

    static func changed(_ rule: FlintScheduleRule, previous: FlintScheduleRule?) -> Bool {
        // Seed an upgrade's baseline from its first matching native observation. Renaming or
        // changing break difficulty does not change monitoring or the callback's selection.
        guard let previous else { return false }
        return previous.schedule != rule.schedule || previous.selection != rule.selection
            || previous.allowListMode != rule.allowListMode
    }

    static func save(_ rules: [FlintScheduleRule], observed: [String],
                     to defaults: UserDefaults? = .flintGroup) {
        guard let defaults else { return }
        let names = Set(rules.map(\.monitorName))
        if defaults.usesRuleIndex {
            _ = defaults.updateRuleValues { entries in
                let raw = entries[key] ?? defaults.object(forKey: key)
                var byName = (raw as? Data).flatMap {
                    try? JSONDecoder().decode([String: FlintScheduleRule].self, from: $0)
                } ?? [:]
                byName = byName.filter { names.contains($0.key) }
                for rule in rules where observed.contains(rule.monitorName) { byName[rule.monitorName] = rule }
                guard let data = try? JSONEncoder().encode(byName) else { return .failed }
                entries[key] = data
                return .commit
            }
            return
        }
        var byName = load(from: defaults).filter { names.contains($0.key) }
        for rule in rules where observed.contains(rule.monitorName) { byName[rule.monitorName] = rule }
        guard let data = try? JSONEncoder().encode(byName) else { return }
        defaults.set(data, forKey: key)
        defaults.flintSynchronize()
    }
}
#endif
