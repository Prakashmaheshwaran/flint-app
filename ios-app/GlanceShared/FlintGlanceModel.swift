import Foundation
import FlintCore

enum FlintGlanceActivityMode: String, Codable, Hashable, Sendable {
    case focus, plannedRest, ordinaryBreak, emergencyRecovery
}

/// A presentation boundary, never an enforcement decision. The production adapter reads only
/// B's versioned status snapshot and F's public history projection; fixtures implement this seam.
protocol FlintGlanceReading {
    func read(at date: Date) -> FlintGlanceInput
}

struct FlintGlanceInput: Equatable {
    enum Protection: String, CaseIterable {
        case idle, saved, armed, enforcing, suspended, pass, degraded, unavailable
    }
    struct Session: Equatable {
        enum Cause: String, CaseIterable { case manual, timer, pomodoro, other }
        /// A Pomodoro chain's phase, published only while its own boundary is still ahead.
        enum Phase: String, CaseIterable, Codable, Hashable { case focus, rest }
        let id: String
        let cause: Cause
        let tier: String
        /// Must come from a report for this exact occurrence, not aggregate rule health.
        let isArmed: Bool
        let startedAt: Date
        let endsAt: Date
        var name: String? = nil
        var phase: Phase? = nil
        var round: Int? = nil
        var rounds: Int? = nil
        /// Wall estimate of the logical phase end. Past it, the phase is never claimed.
        var phaseEndsAt: Date? = nil
    }
    struct Occurrence: Equatable {
        let startsAt: Date
        let endsAt: Date
        var name: String? = nil
    }
    struct Cause: Equatable {
        let name: String
        let kind: String
        let tier: String
        var endsAt: Date? = nil
    }
    struct OrdinaryBreak: Equatable {
        let id: String
        let tier: String
        let startedAt: Date
        let endsAt: Date
    }
    struct PassRecovery: Equatable {
        let id: String
        let startedAt: Date
        let endsAt: Date
    }
    struct History: Equatable {
        enum Availability: CaseIterable { case unavailable, degraded, empty, value }
        let availability: Availability
        let seconds: TimeInterval?
        let inProgress: Bool
        let readAt: Date
    }
    let protection: Protection
    let checkedAt: Date?
    let validUntil: Date?
    let session: Session?
    let protectionEndsAt: Date?
    let next: Occurrence?
    let history: History
    var headline: Cause? = nil
    var activeFocusSessionID: String? = nil
    var ordinaryBreak: OrdinaryBreak? = nil
    var passRecovery: PassRecovery? = nil

    static func unavailable(at date: Date, history: History? = nil) -> Self {
        .init(protection: .unavailable, checkedAt: nil, validUntil: nil, session: nil,
              protectionEndsAt: nil, next: nil,
              history: history ?? .init(availability: .unavailable, seconds: nil, inProgress: false, readAt: date))
    }

    func replacingHistory(_ value: History) -> Self {
        .init(protection: protection, checkedAt: checkedAt, validUntil: validUntil, session: session,
              protectionEndsAt: protectionEndsAt, next: next, history: value, headline: headline,
              activeFocusSessionID: activeFocusSessionID, ordinaryBreak: ordinaryBreak,
              passRecovery: passRecovery)
    }
}

struct FlintGlancePresentation: Equatable {
    enum Status: Equatable {
        case idle, saved, armed, enforcing, suspended, pass, degraded, unavailable, stale, expired
    }
    static let openURL = URL(string: "flint://open")!

    let status: Status
    let title: String
    /// Natural VoiceOver title (`0` literal `"·"`).
    let spokenTitle: String
    let detail: String
    let countdownEnd: Date?
    let plannedEnd: Date?
    let causeSummary: String?
    /// Natural VoiceOver cause summary (`0` literal `"·"`).
    let spokenCauseSummary: String?
    /// "Focus · round 2 of 4" or "Rest · focus resumes 10:25 AM". nil when the phase is unknown or
    /// past its own published boundary — a stale phase is never shown as current (design §8).
    let phaseSummary: String?
    /// Natural VoiceOver phase summary (`0` literal `"·"`).
    let spokenPhaseSummary: String?
    let nextStart: Date?
    let nextName: String?
    let historyValue: String
    let spokenHistoryValue: String
    let historyNote: String?
    /// Natural VoiceOver history note (`0` literal `"·"`).
    let spokenHistoryNote: String?
    let checkedAt: Date?

    init(_ input: FlintGlanceInput, at date: Date, calendar: Calendar = .current, locale: Locale = .current) {
        checkedAt = input.checkedAt
        // A future check time or an unbounded/malformed validity window is not evidence.
        let valid = input.checkedAt.map { $0 <= date } == true
            && input.validUntil.map { $0 > date && $0 > (input.checkedAt ?? $0) } == true
        let expired = input.protectionEndsAt.map { $0 <= date } == true
        let headlineExpired = input.protection != .pass && (input.headline?.endsAt.map { $0 <= date } == true)
        let sessionExpired = input.protection != .pass && (input.session.map { $0.endsAt <= date } == true)
        let nextStarted = input.next.map { $0.startsAt <= date } == true
        let displayEnd = input.protection == .pass
            ? input.protectionEndsAt
            : (input.headline.map { $0.endsAt } ?? input.protectionEndsAt)
        // A Pomodoro phase is truthful only inside its own published boundary and the snapshot's
        // validity. Past it, no phase is claimed at all (design §8). A planned rest is not
        // enforcing, so it is shown with its own title rather than a false protection claim.
        let phaseTexts: (display: String, spoken: String)? = {
            guard valid, !expired, !headlineExpired, !sessionExpired, !nextStarted,
                  ![.unavailable, .suspended, .pass].contains(input.protection),
                  let session = input.session, let phase = session.phase,
                  let end = session.phaseEndsAt, end > date else { return nil }
            switch phase {
            case .focus:
                let total = session.rounds ?? session.round ?? 0
                if total > 0 {
                    let round = session.round ?? 1
                    return ("Focus · round \(round) of \(total)", "Focus, round \(round) of \(total)")
                }
                return ("Focus", "Focus")
            case .rest:
                let displayEndText = FlintEndTimeFormatting.display(
                    end,
                    relativeTo: date,
                    calendar: calendar,
                    timeZone: calendar.timeZone,
                    locale: locale
                )
                let spokenEndText = FlintEndTimeFormatting.spoken(
                    end,
                    relativeTo: date,
                    calendar: calendar,
                    timeZone: calendar.timeZone,
                    locale: locale
                )
                return ("Rest · focus resumes \(displayEndText)", "Rest, focus resumes \(spokenEndText)")
            }
        }()
        let phaseText = phaseTexts?.display
        if input.protection == .unavailable || input.checkedAt == nil || input.validUntil == nil {
            status = .unavailable
        } else if expired {
            status = .expired
        } else if !valid || headlineExpired || sessionExpired || nextStarted {
            status = .stale
        } else {
            switch input.protection {
            case .idle: status = .idle
            case .saved: status = .saved
            case .armed: status = .armed
            case .enforcing: status = .enforcing
            case .suspended: status = .suspended
            case .pass: status = .pass
            case .degraded: status = .degraded
            case .unavailable: status = .unavailable
            }
        }
        switch status {
        case .idle:
            // A planned rest pauses the parent's own shield on purpose; the chain is still the
            // active commitment, so the phase names the rest instead of "no protection".
            title = phaseText == nil ? "No protection at last check" : "Pomodoro · planned rest"
            spokenTitle = phaseText == nil ? "No protection at last check" : "Pomodoro, planned rest"
            detail = phaseText == nil ? "Open Flint" : "Focus resumes at its scheduled time"
        case .saved: title = "Not armed"; spokenTitle = title; detail = "Open Flint to review"
        case .armed: title = "Armed at last check"; spokenTitle = title; detail = "Registration accepted"
        case .enforcing: title = "Enforcing at last check"; spokenTitle = title; detail = "Reported by Flint"
        case .suspended: title = "Protection suspended"; spokenTitle = title; detail = "Open Flint to review"
        case .pass: title = "Emergency Pass active"; spokenTitle = title; detail = "Protection in recovery"
        case .degraded: title = "Protection degraded"; spokenTitle = title; detail = "Open Flint to review"
        case .unavailable: title = "State unavailable"; spokenTitle = title; detail = "Open Flint to check"
        case .stale: title = "Status needs checking"; spokenTitle = title; detail = "Open Flint to refresh"
        case .expired: title = "Planned end reached"; spokenTitle = title; detail = "Open Flint to check"
        }
        phaseSummary = phaseText
        spokenPhaseSummary = phaseTexts?.spoken
        if valid, [.armed, .enforcing, .degraded].contains(status), let cause = input.headline {
            let safeName = Self.sanitizedName(cause.name)
            causeSummary = "\(safeName) · \(cause.tier)"
            spokenCauseSummary = "\(safeName), \(cause.tier)"
        } else {
            causeSummary = nil
            spokenCauseSummary = nil
        }
        plannedEnd = valid && [.armed, .enforcing, .pass].contains(status) ? displayEnd : nil
        // Stop the timer at the first unsupported boundary, including snapshot freshness.
        if valid, [.armed, .enforcing].contains(status), let end = displayEnd,
           let until = input.validUntil, end > date {
            countdownEnd = min(end, until)
        } else { countdownEnd = nil }
        if valid, let next = input.next, next.startsAt > date, next.endsAt > next.startsAt {
            nextStart = next.startsAt
            nextName = next.name.map(Self.sanitizedName)
        } else { nextStart = nil; nextName = nil }

        let history = input.history
        if !calendar.isDate(date, inSameDayAs: history.readAt) || history.readAt > date {
            historyValue = "Unavailable"
            spokenHistoryValue = "Unavailable"
            historyNote = "Open Flint to refresh"
            spokenHistoryNote = historyNote
        } else {
            switch history.availability {
            case .unavailable:
                historyValue = "Unavailable"
                spokenHistoryValue = "Unavailable"
                historyNote = "Focus history unavailable"
                spokenHistoryNote = historyNote
            case .empty:
                historyValue = "No sessions yet"
                spokenHistoryValue = "No sessions yet"
                historyNote = nil
                spokenHistoryNote = nil
            case .degraded, .value:
                let duration = history.seconds.map(Self.duration) ?? "No data"
                let spoken = history.seconds.map(Self.spokenDuration) ?? "No data"
                let supported = valid && !expired && !headlineExpired && !sessionExpired && !nextStarted
                if history.inProgress {
                    historyValue = supported ? "\(duration) · in progress at update" : "\(duration) · as of update"
                    spokenHistoryValue = supported ? "\(spoken), in progress at update" : "\(spoken), as of update"
                } else {
                    historyValue = duration
                    spokenHistoryValue = spoken
                }
                if history.availability == .degraded {
                    historyNote = "Some history couldn't be read"
                    spokenHistoryNote = historyNote
                } else if history.inProgress {
                    historyNote = supported ? "In progress · as of update" : "Open Flint to refresh"
                    spokenHistoryNote = supported ? "In progress, as of update" : "Open Flint to refresh"
                } else {
                    historyNote = nil
                    spokenHistoryNote = nil
                }
            }
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "Unavailable" }
        let minutes = Int(min(seconds / 60, Double(Int.max / 60)))
        if seconds > 0 && minutes == 0 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    static func spokenDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "Unavailable" }
        let minutes = Int(min(seconds / 60, Double(Int.max / 60)))
        if seconds > 0 && minutes == 0 { return "under 1 minute" }
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 {
            return "\(minutes) \(minutes == 1 ? "minute" : "minutes")"
        }
        let hourPart = "\(hours) \(hours == 1 ? "hour" : "hours")"
        if rest == 0 { return hourPart }
        return "\(hourPart) \(rest) \(rest == 1 ? "minute" : "minutes")"
    }

    static func sanitizedName(_ value: String) -> String {
        let scalars = value.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
        }
        let text = String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? "Focus session" : String(text.prefix(64))
    }

    /// Future entries may retire an old claim; they never predict arming or completion.
    static func boundaries(_ input: FlintGlanceInput, after date: Date, calendar: Calendar = .current) -> [Date] {
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))
        return Set([input.validUntil, input.protectionEndsAt, input.session?.endsAt,
                    input.session?.phaseEndsAt, input.ordinaryBreak?.endsAt,
                    input.passRecovery?.endsAt, input.headline?.endsAt, input.next?.startsAt, midnight]
                    .compactMap { $0 }.filter { $0 > date }).sorted()
    }
}

/// Eligibility is based on the authority's armed status, never the existence of activeSession.
struct FlintGlanceActivityPlan: Equatable {
    typealias Mode = FlintGlanceActivityMode

    let sessionID: String
    let cause: String
    let tier: String
    let startedAt: Date
    let endsAt: Date
    let staleAt: Date
    let phase: FlintGlanceInput.Session.Phase?
    let phaseEndsAt: Date?
    let mode: Mode
    let windowEndsAt: Date?

    init(sessionID: String, cause: String, tier: String, startedAt: Date, endsAt: Date,
         staleAt: Date, phase: FlintGlanceInput.Session.Phase? = nil, phaseEndsAt: Date? = nil,
         mode: Mode? = nil, windowEndsAt: Date? = nil) {
        self.sessionID = sessionID
        self.cause = cause
        self.tier = tier
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.staleAt = staleAt
        self.phase = phase
        self.phaseEndsAt = phaseEndsAt
        self.mode = mode ?? (phase == .rest ? .plannedRest : .focus)
        self.windowEndsAt = windowEndsAt
    }

    static func countdownLabel(endsAt: Date, staleAt: Date,
                               phase: FlintGlanceInput.Session.Phase? = nil,
                               phaseEndsAt: Date? = nil,
                               mode: Mode? = nil,
                               windowEndsAt: Date? = nil) -> String {
        let resolvedMode = mode ?? (phase == .rest ? .plannedRest : .focus)
        switch resolvedMode {
        case .ordinaryBreak:
            let target = windowEndsAt ?? endsAt
            return staleAt < target ? "Check in" : "Break time left"
        case .emergencyRecovery:
            let target = windowEndsAt ?? endsAt
            return staleAt < target ? "Check in" : "Recovery left"
        case .plannedRest:
            guard let phaseEndsAt else { return "Check in" }
            return staleAt < phaseEndsAt ? "Check in" : "Planned rest left"
        case .focus:
            return staleAt < endsAt ? "Check in" : "Planned time left"
        }
    }

    var countdownLabel: String {
        Self.countdownLabel(endsAt: endsAt, staleAt: staleAt, phase: phase,
                            phaseEndsAt: phaseEndsAt, mode: mode, windowEndsAt: windowEndsAt)
    }

    func mayRequest(lastRequestedSession: String?) -> Bool { lastRequestedSession != sessionID }

    static func make(_ input: FlintGlanceInput, optedIn: Bool, systemEnabled: Bool,
                     at date: Date) -> Self? {
        guard optedIn, systemEnabled,
              let checked = input.checkedAt, checked <= date,
              let valid = input.validUntil, valid > date, valid > checked else { return nil }

        // Priority 1: Emergency Pass recovery (global 60-minute window).
        if input.protection == .pass,
           let recovery = input.passRecovery,
           !recovery.id.isEmpty,
           recovery.startedAt <= date, recovery.endsAt > date,
           recovery.endsAt > recovery.startedAt {
            let staleAt = min(valid, recovery.endsAt)
            return .init(sessionID: "recovery:\(recovery.id)",
                         cause: "Emergency Pass",
                         tier: "Recovery",
                         startedAt: recovery.startedAt,
                         endsAt: recovery.endsAt,
                         staleAt: staleAt,
                         mode: .emergencyRecovery,
                         windowEndsAt: recovery.endsAt)
        }

        // Priority 2: Active 5-minute ordinary break (Easy/Harder only; never Hardcore/cooldowns).
        if [.armed, .enforcing, .idle].contains(input.protection),
           let ordinaryBreak = input.ordinaryBreak,
           !ordinaryBreak.id.isEmpty,
           ["Easy", "Harder"].contains(ordinaryBreak.tier),
           ordinaryBreak.startedAt <= date, ordinaryBreak.endsAt > date,
           ordinaryBreak.endsAt > ordinaryBreak.startedAt {
            if let session = input.session {
                if session.cause != .other, session.isArmed, !session.id.isEmpty,
                   ["Easy", "Harder"].contains(session.tier),
                   session.startedAt <= date, session.endsAt > date,
                   session.endsAt > session.startedAt {
                    let breakEnd = min(ordinaryBreak.endsAt, session.endsAt)
                    let staleAt = min(valid, breakEnd)
                    return .init(sessionID: session.id,
                                 cause: "5-min break",
                                 tier: ordinaryBreak.tier,
                                 startedAt: ordinaryBreak.startedAt,
                                 endsAt: session.endsAt,
                                 staleAt: staleAt,
                                 mode: .ordinaryBreak,
                                 windowEndsAt: breakEnd)
                }
            } else {
                let staleAt = min(valid, ordinaryBreak.endsAt)
                return .init(sessionID: "break:\(ordinaryBreak.id)",
                             cause: "5-min break",
                             tier: ordinaryBreak.tier,
                             startedAt: ordinaryBreak.startedAt,
                             endsAt: ordinaryBreak.endsAt,
                             staleAt: staleAt,
                             mode: .ordinaryBreak,
                             windowEndsAt: ordinaryBreak.endsAt)
            }
        }

        // Priority 3 & 4: Pomodoro planned rest and active focus session.
        // A planned rest is not enforcing, but the chain is still the active commitment: keep
        // showing it while its own phase boundary is ahead (design §8).
        let resting = input.protection == .idle
            && input.session?.phase == .rest
            && (input.session?.phaseEndsAt.map { $0 > date } ?? false)
        guard [.armed, .enforcing].contains(input.protection) || resting,
              let session = input.session, session.cause != .other,
              session.isArmed, !session.id.isEmpty,
              ["Easy", "Harder", "Hardcore"].contains(session.tier),
              session.startedAt <= date, session.endsAt > date,
              session.endsAt > session.startedAt else { return nil }
        let activePhase: FlintGlanceInput.Session.Phase?
        let activePhaseEndsAt: Date?
        if let phase = session.phase, let phaseEnd = session.phaseEndsAt, phaseEnd > date {
            activePhase = phase
            activePhaseEndsAt = min(phaseEnd, session.endsAt)
        } else {
            activePhase = nil
            activePhaseEndsAt = nil
        }
        var staleAt = min(valid, session.endsAt)
        if activePhase == .rest, let phaseEnd = activePhaseEndsAt {
            staleAt = min(staleAt, phaseEnd)
        }
        return .init(sessionID: session.id,
                     cause: FlintGlancePresentation.sanitizedName(session.name ?? session.cause.rawValue.capitalized),
                     tier: session.tier, startedAt: session.startedAt,
                     endsAt: session.endsAt, staleAt: staleAt,
                     phase: activePhase, phaseEndsAt: activePhaseEndsAt,
                     mode: activePhase == .rest ? .plannedRest : .focus,
                     windowEndsAt: nil)
    }
}

/// Coalesce lifecycle/Darwin/preferences while an ActivityKit operation is suspended.
/// Only one mutation pass runs at a time; each pass re-reads authority and consent.
@MainActor
final class FlintGlanceRefreshQueue {
    private var refreshing = false
    private var pendingOptIn: Bool?
    var hasPending: Bool { pendingOptIn != nil }

    func refresh(optedIn: Bool, apply: (Bool) async -> Void) async {
        pendingOptIn = optedIn
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        while let requested = pendingOptIn {
            pendingOptIn = nil
            await apply(requested)
        }
    }
}
