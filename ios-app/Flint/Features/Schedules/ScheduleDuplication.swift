import FamilyControls
import FlintCore
import Foundation

/// Identifiable wrapper for presenting a newly duplicated, unsaved schedule draft in `ScheduleEditor`.
struct DuplicatedScheduleDraft: Identifiable {
    let id = UUID()
    let rule: FlintScheduleRule
}

/// Pure, fail-closed duplication logic for copying a saved schedule into an independent draft.
/// Performs no storage writes or rule mutations; callers reload saved schedules fresh before
/// presenting the draft in `ScheduleEditor`.
enum ScheduleDuplication {
    enum Problem: Error, Equatable {
        case unavailable
        case changed
        case invalidSelection(FlintSelectionIssue, FlintSelectionContext)

        var title: String { "Couldn’t duplicate schedule" }

        var message: String {
            switch self {
            case .unavailable:
                "Saved schedules are unavailable right now. Your existing schedules were not changed."
            case .changed:
                "That schedule changed or was removed. Check the refreshed list before trying again."
            case let .invalidSelection(issue, context):
                issue.message(for: context)
            }
        }
    }

    /// Generates a clean, non-colliding copy name (`"<stem> copy"`, `"<stem> copy 2"`, ...)
    /// without stacking `"copy copy"` suffixes.
    static func defaultCopyName(for rawName: String, existingNames: [String]) -> String {
        let trimmed = FlintDisplayText.trimmedName(rawName, fallback: "Schedule")
        let stem = copyStem(from: trimmed)
        let normalizedExisting = Set(
            existingNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )

        let firstCandidate = "\(stem) copy"
        if !normalizedExisting.contains(firstCandidate.lowercased()) {
            return firstCandidate
        }

        var suffix = 2
        while true {
            let candidate = "\(stem) copy \(suffix)"
            if !normalizedExisting.contains(candidate.lowercased()) {
                return candidate
            }
            suffix += 1
        }
    }

    /// Validates the saved schedule against a fresh read and builds a detached, unsaved draft
    /// with a brand-new ID and fresh `FlintRuleProtection`.
    static func makeDraft(
        from expected: FlintScheduleRule,
        reloading: () -> [FlintScheduleRule]?,
        now: Date = Date()
    ) -> Result<FlintScheduleRule, Problem> {
        makeDraft(
            from: expected,
            reloading: reloading,
            now: now,
            makeID: { String(UUID().uuidString.prefix(8)) }
        )
    }

    static func makeDraft(
        from expected: FlintScheduleRule,
        reloading: () -> [FlintScheduleRule]?,
        now: Date = Date(),
        makeID: () -> String
    ) -> Result<FlintScheduleRule, Problem> {
        guard let rules = reloading() else {
            return .failure(.unavailable)
        }
        guard !expected.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              rules.filter({ $0.id == expected.id }) == [expected] else {
            return .failure(.changed)
        }

        let copiedSelection = detachedSelection(from: expected.selection, allowList: expected.allowListMode)
        let context: FlintSelectionContext = expected.allowListMode ? .allowList : .blockList
        if let issue = FlintSelectionValidation.issue(for: copiedSelection, context: context) {
            return .failure(.invalidSelection(issue, context))
        }

        let sourceZone = expected.protection.flatMap { TimeZone(identifier: $0.timeZoneID) } ?? .current
        let projectedSchedule: FlintSchedule
        let projectedOneShot: FlintRuleWindow?
        if let window = expected.oneShot {
            let projected = projectOneShot(
                window,
                fallbackSchedule: expected.schedule,
                zone: sourceZone,
                now: now
            )
            projectedSchedule = projected.schedule
            projectedOneShot = projected.oneShot
        } else {
            projectedSchedule = expected.schedule
            projectedOneShot = nil
        }

        let existingIDs = Set(rules.map(\.id))
        var newID = makeID()
        while newID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || existingIDs.contains(newID) {
            newID = String(UUID().uuidString.prefix(8))
        }

        let draft = FlintScheduleRule(
            id: newID,
            name: defaultCopyName(for: expected.name, existingNames: rules.map(\.name)),
            schedule: projectedSchedule,
            breakLevel: expected.breakLevel,
            selection: copiedSelection,
            allowListMode: expected.allowListMode,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: sourceZone.identifier),
            oneShot: projectedOneShot,
            skippedOccurrence: nil
        )
        return .success(draft)
    }

    static func detachedSelection(
        from selection: FamilyActivitySelection,
        allowList: Bool
    ) -> FamilyActivitySelection {
        if allowList {
            var copy = FamilyActivitySelection(includeEntireCategory: false)
            copy.applicationTokens = selection.applicationTokens
            return copy
        }
        var copy = FamilyActivitySelection(includeEntireCategory: selection.includeEntireCategory)
        copy.applicationTokens = selection.applicationTokens
        copy.categoryTokens = selection.categoryTokens
        copy.webDomainTokens = selection.webDomainTokens
        return copy
    }

    private static func copyStem(from trimmed: String) -> String {
        if let range = trimmed.range(of: " copy", options: [.backwards, .caseInsensitive, .anchored]) {
            let prefix = trimmed[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            return prefix.isEmpty ? "Schedule" : prefix
        }
        if let range = trimmed.range(of: " copy ", options: [.backwards, .caseInsensitive]) {
            let suffix = trimmed[range.upperBound...]
            if !suffix.isEmpty,
               suffix.allSatisfy({ $0.isASCII && $0.isNumber }),
               let number = Int(suffix),
               number >= 2 {
                let prefix = trimmed[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                return prefix.isEmpty ? "Schedule" : prefix
            }
        }
        return trimmed
    }

    private static func projectOneShot(
        _ window: FlintRuleWindow,
        fallbackSchedule: FlintSchedule,
        zone: TimeZone,
        now: Date
    ) -> (schedule: FlintSchedule, oneShot: FlintRuleWindow) {
        if window.start > now {
            return (fallbackSchedule, window)
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let startComps = calendar.dateComponents([.hour, .minute], from: window.start)
        let endComps = calendar.dateComponents([.hour, .minute], from: window.end)
        let startMinute = (startComps.hour ?? 0) * 60 + (startComps.minute ?? 0)
        let endMinute = (endComps.hour ?? 0) * 60 + (endComps.minute ?? 0)

        func projectedWindow(on day: Date) -> FlintRuleWindow? {
            let dayComps = calendar.dateComponents([.year, .month, .day], from: day)
            guard let year = dayComps.year, let month = dayComps.month, let dayNumber = dayComps.day else {
                return nil
            }
            return FlintOneShotSchedule.window(
                year: year,
                month: month,
                day: dayNumber,
                startMinute: startMinute,
                endMinute: endMinute,
                zone: zone
            )
        }

        let today = calendar.startOfDay(for: now)
        for dayOffset in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: today),
                  let candidate = projectedWindow(on: day),
                  candidate.start > now,
                  FlintOneShotSchedule.issue(for: candidate, now: now, startChanged: true) == nil else {
                continue
            }
            return (FlintOneShotSchedule.mirrorSchedule(for: candidate, zone: zone), candidate)
        }

        return (fallbackSchedule, window)
    }
}
