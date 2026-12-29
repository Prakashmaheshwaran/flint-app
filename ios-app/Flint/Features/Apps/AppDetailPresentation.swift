import Foundation
import FlintCore

/// What the App/Site detail screen says about one picked app or site, derived only from lane B's
/// read-only `FlintProtectionStatus.contributors` result. Pure so its wording is testable; it never
/// guesses a cause the query didn't return (ADR-012 §3, §5, §8).
struct AppDetailPresentation: Equatable {
    struct Input: Equatable {
        var state: FlintProtectionStatusSnapshot.State
        var causes: [FlintProtectionStatusSnapshot.Cause]
        var openCount: Int?
        var openCap: Int?
        var coverageUncertain: Bool
        var ordinaryBreakEnd: Date?
    }

    struct Row: Equatable, Identifiable {
        let id: String
        let name: String
        let kind: String
        let tier: String
        let detail: String

        var accessibilitySummary: String {
            let spokenDetail = detail.replacingOccurrences(of: " · ", with: ", ")
            return [name, kind, tier, spokenDetail].joined(separator: ", ")
        }
    }

    enum Headline: Equatable {
        case unavailable
        case paused
        /// `others` = how many more enforcing rules also block it; `until` = when the last known
        /// one ends, nil when one of them runs until it's stopped (ADR-012 §3).
        case blocked(name: String, others: Int, until: Date?)
        case coveredNotBlocking
        /// Only limits cover it and Flint can't confirm whether one is blocking right now.
        case coveredByLimitUnconfirmed
        case uncertain
        case notCovered
    }

    let headline: Headline
    let rows: [Row]
    /// "2 of 3" when the shared daily counter is readable; nil when no Open Limit covers it.
    let opens: OpensLine?
    let showsUncertaintyNote: Bool
    let showsDegradedNote: Bool
    let ordinaryBreakEnd: Date?

    enum OpensLine: Equatable {
        case used(Int, of: Int)
        case unavailable(cap: Int)
    }

    init(_ input: Input) {
        let causes = Self.ordered(input.causes)
        let strongest = causes.first { $0.enforcing }
        switch input.state {
        case .unavailable:
            headline = .unavailable
        case .suspended:
            headline = .paused
        default:
            if let strongest {
                // "Until" is when the last known enforcing contributor ends; nil = until stopped.
                let enforcing = causes.filter(\.enforcing)
                let until = enforcing.contains { $0.end == nil } ? nil : enforcing.compactMap(\.end).max()
                headline = .blocked(name: FlintDisplayText.trimmedName(strongest.displayName, fallback: "a rule"),
                                    others: enforcing.count - 1, until: until)
            } else if input.state == .degraded {
                headline = .uncertain
            } else if causes.contains(where: { Self.isLimit($0.kind) }) {
                headline = .coveredByLimitUnconfirmed
            } else if input.coverageUncertain {
                headline = .uncertain
            } else if !causes.isEmpty {
                headline = .coveredNotBlocking
            } else {
                headline = .notCovered
            }
        }
        rows = input.state == .unavailable ? [] : causes.map { Self.row($0, input: input) }
        if input.state == .unavailable {
            opens = nil
        } else if let cap = input.openCap {
            opens = input.openCount.map { .used($0, of: cap) } ?? .unavailable(cap: cap)
        } else {
            opens = nil
        }
        showsUncertaintyNote = input.state != .unavailable && input.coverageUncertain && !causes.isEmpty
        showsDegradedNote = input.state == .degraded
        ordinaryBreakEnd = input.state == .protected || input.state == .notProtected ? input.ordinaryBreakEnd : nil
    }

    /// Strongest first: tier, then latest end (no end = ongoing, latest), then stable id.
    static func ordered(_ causes: [FlintProtectionStatusSnapshot.Cause]) -> [FlintProtectionStatusSnapshot.Cause] {
        causes.sorted { a, b in
            if a.enforcing != b.enforcing { return a.enforcing }
            if rank(a.tier) != rank(b.tier) { return rank(a.tier) > rank(b.tier) }
            let ae = a.end ?? .distantFuture, be = b.end ?? .distantFuture
            if ae != be { return ae > be }
            return a.id < b.id
        }
    }

    private static func rank(_ tier: BreakLevel) -> Int {
        switch tier {
        case .easy: 0
        case .harder: 1
        case .hardcore: 2
        }
    }

    /// Limits report blocking only when their monitor's state is known; never claim "not
    /// blocking" for them (ADR-012 §5/§8).
    static func isLimit(_ kind: FlintProtectionStatusSnapshot.Kind) -> Bool {
        kind == .timeLimit || kind == .openLimit
    }

    static func endText(_ end: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(end, inSameDayAs: now)
            ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    private static func row(_ cause: FlintProtectionStatusSnapshot.Cause, input: Input) -> Row {
        let end = cause.end.map { endText($0) }
        let cooldown = cause.isCooldown
        let isUsageCooldown = FlintUsageCooldownRule.isCooldownCommitment(cause.id)
        let delayed = cause.kind == .oneShotSchedule && cause.id == FlintDelayedBlock.commitmentID
        let kind = cooldown && !isUsageCooldown ? String(localized: "Instagram preset")
            : cooldown ? String(localized: "Usage cooldown")
            : delayed ? String(localized: "Delayed block") : kindName(cause.kind)
        let detail: String
        switch (cause.enforcing, end) {
        case _ where input.state == .suspended:
            detail = String(localized: "Paused by Emergency Pass")
        case (true, let end?): detail = String(localized: "Active in Flint until \(end)")
        case (true, nil): detail = String(localized: "Active in Flint with no set end time")
        case _ where input.state == .degraded:
            detail = String(localized: "Flint can’t confirm this block right now")
        case (false, _) where input.coverageUncertain:
            detail = String(localized: "Flint can’t confirm this block right now")
        case (false, _) where cooldown:
            detail = String(localized: "The cooldown starts when the usage limit is reached")
        case (false, _) where delayed:
            detail = String(localized: "Flint can’t confirm the timer has started blocking")
        case (false, _) where cause.kind == .timeLimit:
            detail = String(localized: "Blocks once today’s time is used")
        case (false, _) where cause.kind == .openLimit:
            detail = String(localized: "Blocks between the opens you’re allowed")
        case (false, let end?): detail = String(localized: "Active, not blocking right now · ends \(end)")
        case (false, nil): detail = String(localized: "Active, not blocking right now")
        }
        let name = FlintDisplayText.trimmedName(cause.displayName, fallback: kind)
        return Row(id: cause.id, name: name, kind: kind,
                   tier: isUsageCooldown && cause.tier == .hardcore ? "Pro" : tierName(cause.tier), detail: detail)
    }

    static func kindName(_ kind: FlintProtectionStatusSnapshot.Kind) -> String {
        switch kind {
        case .session: String(localized: "Focus session")
        case .pomodoro: String(localized: "Pomodoro")
        case .recurringSchedule: String(localized: "Schedule")
        case .oneShotSchedule: String(localized: "One-time schedule")
        case .sleep: String(localized: "Sleep")
        case .timeLimit: String(localized: "Time limit")
        case .openLimit: String(localized: "Open limit")
        }
    }

    static func tierName(_ tier: BreakLevel) -> String {
        switch tier {
        case .easy: String(localized: "Easy")
        case .harder: String(localized: "Harder")
        case .hardcore: String(localized: "Hardcore")
        }
    }
}
