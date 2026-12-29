import Foundation

/// Fail-closed result of projecting a local `FlintHistorySnapshot` into RFC 4180 CSV.
public enum FlintHistoryCSVExportResult: Equatable, Sendable {
    /// Storage could not be read reliably. Never emits a header-only CSV masquerading as zero history.
    case unavailable
    /// Storage is readable, but there are no focus sessions to export.
    case empty
    /// UTF-8 CSV payload ready for user-initiated local export.
    case ready(csv: String, isDegraded: Bool)
}

/// Pure, local-only CSV exporter for focus sessions and breaks.
///
/// Privacy & safety invariants:
/// - Never exports custom session or rule names (`started.name` is strictly excluded).
/// - Never exports raw internal UUIDs, grant IDs, Screen Time tokens, app/website names, or device IDs.
/// - Maps categorical columns (`record_type`, `strictness_tier`, `session_category`, `outcome`,
///   `time_confidence`) through closed allow-lists.
/// - Neutralizes spreadsheet formula injection (CWE-1236) and applies RFC 4180 quoting on every field.
public enum FlintHistoryCSVExporter {
    public static let headerColumns: [String] = [
        "record_type",
        "session_index",
        "start_utc",
        "end_utc",
        "start_local",
        "end_local",
        "timezone",
        "duration_seconds",
        "strictness_tier",
        "session_category",
        "outcome",
        "break_count",
        "time_confidence",
    ]

    public static let headerLine: String = headerColumns.joined(separator: ",")

    private static let allowedTiers: Set<String> = ["easy", "harder", "hardcore"]
    private static let allowedCategories: Set<String> = [
        "manual", "preset", "shortcut", "pomodoro", "focus_filter", "legacy", "unknown",
    ]
    private static let allowedBreakOutcomes: Set<String> = [
        "expired", "resumed", "superseded", "recovery", "reboot", "carrier_failed", "planned", "unknown",
    ]

    /// Local-date default export filename with zero PII (`flint-focus-history-YYYY-MM-DD.csv`).
    public static func defaultFilename(for date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = max(0, components.year ?? 1970)
        let month = max(1, components.month ?? 1)
        let day = max(1, components.day ?? 1)
        return String(format: "flint-focus-history-%04d-%02d-%02d.csv", year, month, day)
    }

    /// Applies CWE-1236 formula-injection neutralization followed by RFC 4180 CSV quoting.
    public static func escapeField(_ raw: String) -> String {
        let neutralized: String
        if needsFormulaNeutralization(raw) {
            neutralized = "'" + raw
        } else {
            neutralized = raw
        }
        let needsQuotes = neutralized.unicodeScalars.contains { scalar in
            scalar == "," || scalar == "\"" || scalar == "\r" || scalar == "\n"
        }
        guard needsQuotes else { return neutralized }
        let escaped = neutralized.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }

    /// Projects a reconciled `FlintHistorySnapshot` into a 13-column unified session + break CSV.
    public static func export(
        _ snapshot: FlintHistorySnapshot,
        activeSessionID: String? = nil,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> FlintHistoryCSVExportResult {
        guard snapshot.availability != .unavailable else { return .unavailable }
        guard snapshot.availability != .empty else { return .empty }

        let sessions = FlintHistoryAggregator.sessionSummaries(
            snapshot.events,
            activeSessionID: activeSessionID,
            now: now
        )
        guard !sessions.isEmpty else { return .empty }

        let supported = snapshot.events.enumerated().filter { $0.element.isSupported }
        let grouped = Dictionary(grouping: supported, by: { $0.element.session })
        let passes = supported.map(\.element).filter { $0.type == .passUsed && $0.sessions != nil }

        let utcFormatter = makeFormatter(format: "yyyy-MM-dd'T'HH:mm:ss'Z'", timeZone: TimeZone(secondsFromGMT: 0)!)
        let localFormatter = makeFormatter(format: "yyyy-MM-dd HH:mm:ss", timeZone: timeZone)
        let tzIdentifier = timeZone.identifier

        var lines: [String] = [headerLine]
        lines.reserveCapacity(1 + sessions.count * 2)

        for (index, session) in sessions.enumerated() {
            let sessionIndex = max(1, index + 1)
            let indexedEvents = grouped[session.id] ?? []
            let originalEvents = indexedEvents.map(\.element)
            let chronologicalEvents = indexedEvents.sorted {
                $0.element.at == $1.element.at ? $0.offset < $1.offset : $0.element.at < $1.element.at
            }.map(\.element)

            let startEvent = originalEvents.first(where: { $0.type == .started })
            let strictnessTier = allowListedTier(startEvent?.tier)
            let sessionCategory = allowListedCategory(startEvent?.source)
            let outcomeString = sessionOutcomeString(session.outcome)

            let terminalIndex = chronologicalEvents.firstIndex(where: { $0.type.isTerminal })
            let terminalEvent = terminalIndex.map { chronologicalEvents[$0] }
            let hasValidTerminal = session.outcome == .completed
                || session.outcome == .endedEarly
                || session.outcome == .superseded

            let scopedEvents = sessionScopedEvents(
                chronological: chronologicalEvents,
                original: originalEvents,
                terminalIndex: terminalIndex,
                hasValidTerminal: hasValidTerminal
            )

            let relatedPasses = passes.filter { pass in
                pass.sessions?.contains(session.id) == true &&
                    (pass.isUncertainTime || !hasValidTerminal || (terminalEvent.map { pass.at <= $0.at } ?? true))
            }

            let hasCorruptPlan = session.outcome == .unconfirmed && hasInvalidPlan(
                chronological: chronologicalEvents,
                original: originalEvents,
                startEvent: startEvent,
                terminalIndex: terminalIndex,
                terminalEvent: terminalEvent
            )
            let sessionStart: Date? = (startEvent?.isUncertainTime == true) ? nil : session.startedAt
            let sessionEnd: Date? = resolvedSessionEnd(
                session: session,
                startEvent: startEvent,
                terminalEvent: terminalEvent,
                now: now
            )
            let clipEnd: Date? = hasCorruptPlan ? nil : (sessionEnd ?? (session.outcome == .unconfirmed ? nil : min(session.endedAt, now)))

            let breakRows = extractBreakRows(
                scopedEvents: scopedEvents,
                sessionStart: session.startedAt,
                sessionClipEnd: clipEnd,
                fallbackUpperBound: now,
                forceUncertain: hasCorruptPlan,
                strictnessTier: strictnessTier,
                sessionCategory: sessionCategory
            )

            let hasUncertainEvidence = scopedEvents.contains(where: \.isUncertainTime)
                || (terminalEvent?.isUncertainTime == true)
                || relatedPasses.contains(where: \.isUncertainTime)
                || breakRows.contains(where: { $0.timeConfidence == "uncertain" })
            let hasRejectedPlanOrTerminal = session.outcome == .unconfirmed && (
                terminalEvent != nil || hasCorruptPlan
            )
            let sessionTimeConfidence = (!session.uncertainGaps.isEmpty
                || hasRejectedPlanOrTerminal
                || (session.outcome == .unconfirmed && hasUncertainEvidence)
                || breakRows.contains(where: { $0.timeConfidence == "uncertain" }))
                ? "uncertain"
                : "certain"

            let sessionDuration = max(0, Int(session.focusedSeconds.rounded(.towardZero)))

            lines.append(formatRow([
                "session",
                "\(sessionIndex)",
                sessionStart.map { utcFormatter.string(from: $0) } ?? "",
                sessionEnd.map { utcFormatter.string(from: $0) } ?? "",
                sessionStart.map { localFormatter.string(from: $0) } ?? "",
                sessionEnd.map { localFormatter.string(from: $0) } ?? "",
                tzIdentifier,
                "\(sessionDuration)",
                strictnessTier,
                sessionCategory,
                outcomeString,
                "\(max(0, breakRows.count))",
                sessionTimeConfidence,
            ]))

            for breakRow in breakRows {
                lines.append(formatRow([
                    breakRow.recordType,
                    "\(sessionIndex)",
                    breakRow.start.map { utcFormatter.string(from: $0) } ?? "",
                    breakRow.end.map { utcFormatter.string(from: $0) } ?? "",
                    breakRow.start.map { localFormatter.string(from: $0) } ?? "",
                    breakRow.end.map { localFormatter.string(from: $0) } ?? "",
                    tzIdentifier,
                    breakRow.durationSeconds.map { "\(max(0, $0))" } ?? "",
                    breakRow.strictnessTier,
                    breakRow.sessionCategory,
                    breakRow.outcome,
                    "",
                    breakRow.timeConfidence,
                ]))
            }
        }

        let csv = lines.joined(separator: "\r\n") + "\r\n"
        return .ready(csv: csv, isDegraded: snapshot.availability == .degraded)
    }

    // MARK: - Helpers

    private struct BreakRow {
        let recordType: String
        let start: Date?
        let end: Date?
        let durationSeconds: Int?
        let strictnessTier: String
        let sessionCategory: String
        let outcome: String
        let timeConfidence: String
    }

    private static func needsFormulaNeutralization(_ raw: String) -> Bool {
        guard let first = raw.unicodeScalars.first else { return false }
        if first == "=" || first == "+" || first == "-" || first == "@" || first == "|"
            || first == "\t" || first == "\r" || first == "\n" {
            return true
        }
        // Also guard leading ASCII or Unicode whitespace before a formula trigger character.
        let trimmed = raw.unicodeScalars.drop { CharacterSet.whitespacesAndNewlines.contains($0) }
        guard let firstNonSpace = trimmed.first else { return false }
        return firstNonSpace == "=" || firstNonSpace == "+" || firstNonSpace == "-"
            || firstNonSpace == "@" || firstNonSpace == "|"
    }

    private static func formatRow(_ fields: [String]) -> String {
        fields.map(escapeField).joined(separator: ",")
    }

    private static func makeFormatter(format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    private static func allowListedTier(_ raw: String?) -> String {
        guard let raw, allowedTiers.contains(raw) else { return "unknown" }
        return raw
    }

    private static func allowListedCategory(_ raw: String?) -> String {
        guard let raw, allowedCategories.contains(raw) else { return "unknown" }
        return raw
    }

    private static func allowListedBreakOutcome(reason: String?, isPlanned: Bool) -> String {
        if let reason, allowedBreakOutcomes.contains(reason) {
            return reason
        }
        if isPlanned && reason == nil {
            return "planned"
        }
        return "unknown"
    }

    private static func sessionOutcomeString(_ outcome: FlintHistoryOutcome) -> String {
        switch outcome {
        case .completed: return "completed"
        case .endedEarly: return "ended_early"
        case .superseded: return "superseded"
        case .running: return "running"
        case .unconfirmed: return "unconfirmed"
        }
    }

    private static func sessionScopedEvents(
        chronological: [FlintHistoryEvent],
        original: [FlintHistoryEvent],
        terminalIndex: Int?,
        hasValidTerminal: Bool
    ) -> [FlintHistoryEvent] {
        var scoped: [FlintHistoryEvent]
        if hasValidTerminal, let terminalIndex {
            let terminal = chronological[terminalIndex]
            scoped = Array(chronological.prefix(terminalIndex))
            // Retain certain break_ended events with at <= terminal.at regardless of append offset
            // relative to terminalIndex (e.g. outbox-projected recovery/expired closes at the exact
            // same millisecond as ended_early or completed).
            for event in chronological.dropFirst(terminalIndex + 1)
            where event.type == .breakEnded && !event.isUncertainTime && event.at <= terminal.at {
                let matchesScopedStart: Bool
                if let grant = event.grant {
                    matchesScopedStart = scoped.contains { $0.type == .breakStarted && $0.grant == grant }
                } else {
                    matchesScopedStart = scoped.contains { $0.type == .breakStarted && $0.grant == nil }
                }
                if matchesScopedStart && !scoped.contains(where: { $0.id == event.id }) {
                    scoped.append(event)
                }
            }
        } else if let terminalIndex {
            let terminalID = chronological[terminalIndex].id
            scoped = chronological.filter { $0.id != terminalID }
        } else {
            scoped = chronological
        }
        // Retain uncertain break boundaries even if raw timestamps drifted past the terminal.
        for event in original where event.isUncertainTime && (
            event.type == .breakStarted ||
            (event.type == .breakEnded && scoped.contains { $0.type == .breakStarted && $0.grant != nil && $0.grant == event.grant })
        ) {
            if !scoped.contains(where: { $0.id == event.id }) {
                scoped.append(event)
            }
        }
        return scoped
    }

    private static func hasInvalidPlan(
        chronological: [FlintHistoryEvent],
        original: [FlintHistoryEvent],
        startEvent: FlintHistoryEvent?,
        terminalIndex: Int?,
        terminalEvent: FlintHistoryEvent?
    ) -> Bool {
        guard let start = startEvent else { return true }
        func isPlausible(_ event: FlintHistoryEvent) -> Bool {
            !event.isUncertainTime && event.at >= start.at &&
                (event.plannedEnd.map { $0 > start.at && $0 >= event.at } ?? true)
        }
        guard isPlausible(start) else { return true }
        let planIDs = Set(chronological.prefix(terminalIndex ?? chronological.count)
            .filter { $0.type == .started || $0.type == .rescheduled }.map(\.id))
        let planEvents = original.filter { planIDs.contains($0.id) }
        func isOwnerFinalPlan(_ revision: FlintHistoryEvent) -> Bool {
            guard let terminal = terminalEvent else { return false }
            return revision.type == .rescheduled && revision.reason == "owner_final_plan" &&
                revision.originRoute == "editor_terminal" && revision.timeConfidence == .certain &&
                terminal.type == .completed && terminal.originRoute == "editor_terminal" &&
                terminal.timeConfidence == .certain && !terminal.isUncertainTime &&
                revision.at == terminal.at && revision.plannedEnd == terminal.at
        }
        let revisions = planEvents.enumerated().sorted {
            let a = $0.element.observedAt ?? $0.element.at
            let b = $0.element.observedAt ?? $0.element.at
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
        var precedingPlan = start
        for revision in revisions where revision.id != start.id {
            let withinPreceding = precedingPlan.plannedEnd.map { revision.at <= $0 } ?? true
            if isPlausible(revision) && (isOwnerFinalPlan(revision) || withinPreceding) {
                precedingPlan = revision
            } else {
                return true
            }
        }
        return false
    }

    private static func resolvedSessionEnd(
        session: FlintHistorySessionSummary,
        startEvent: FlintHistoryEvent?,
        terminalEvent: FlintHistoryEvent?,
        now: Date
    ) -> Date? {
        guard startEvent?.isUncertainTime != true else { return nil }
        switch session.outcome {
        case .completed, .endedEarly, .superseded:
            return session.endedAt
        case .running:
            return min(session.endedAt, now)
        case .unconfirmed:
            guard terminalEvent?.isUncertainTime != true else { return nil }
            return session.intervals.last?.end
        }
    }

    private static func extractBreakRows(
        scopedEvents: [FlintHistoryEvent],
        sessionStart: Date,
        sessionClipEnd: Date?,
        fallbackUpperBound: Date,
        forceUncertain: Bool,
        strictnessTier: String,
        sessionCategory: String
    ) -> [BreakRow] {
        let upperBound = sessionClipEnd ?? fallbackUpperBound
        var rows: [BreakRow] = []
        var matchedEndIDs = Set<String>()

        for (index, event) in scopedEvents.enumerated() where event.type == .breakStarted {
            let isPlanned = event.kind == "planned"
            let recordType = isPlanned ? "break_planned" : "break_ordinary"
            let matchedEnd: FlintHistoryEvent?
            if let grant = event.grant {
                matchedEnd = scopedEvents.first {
                    $0.type == .breakEnded && $0.grant == grant && !matchedEndIDs.contains($0.id) && $0.at >= event.at
                } ?? scopedEvents.first {
                    $0.type == .breakEnded && $0.grant == grant && !matchedEndIDs.contains($0.id)
                }
            } else {
                let nextBoundary = scopedEvents.dropFirst(index + 1).first {
                    $0.type == .breakStarted || ($0.type == .breakEnded && $0.grant == nil && !matchedEndIDs.contains($0.id))
                }
                matchedEnd = nextBoundary?.type == .breakEnded ? nextBoundary : nil
            }
            if let matchedEnd {
                matchedEndIDs.insert(matchedEnd.id)
            }

            let outcome = allowListedBreakOutcome(reason: matchedEnd?.reason, isPlanned: isPlanned)
            let invertedBreak = event.breakEnd.map { $0 < event.at } == true
            let startOutOfSessionWindow = event.date < sessionStart || event.date > upperBound
            let startUncertain = forceUncertain || event.isUncertainTime || invertedBreak || startOutOfSessionWindow
            let endUncertain = forceUncertain || matchedEnd?.isUncertainTime == true

            if startUncertain || endUncertain {
                let certainStart: Date? = startUncertain ? nil : event.date
                let certainEnd: Date? = (matchedEnd != nil && !endUncertain && matchedEnd!.date >= sessionStart)
                    ? min(matchedEnd!.date, upperBound)
                    : nil
                rows.append(BreakRow(
                    recordType: recordType,
                    start: certainStart,
                    end: certainEnd,
                    durationSeconds: nil,
                    strictnessTier: strictnessTier,
                    sessionCategory: sessionCategory,
                    outcome: outcome,
                    timeConfidence: "uncertain"
                ))
            } else {
                let clampedStart = max(event.date, sessionStart)
                let rawEnd = matchedEnd?.date
                    ?? event.breakEnd.map(FlintHistoryEvent.date)
                    ?? sessionClipEnd
                if let rawEnd {
                    let clampedEnd = min(rawEnd, upperBound)
                    if clampedEnd >= clampedStart {
                        let duration = max(0, Int(clampedEnd.timeIntervalSince(clampedStart).rounded(.towardZero)))
                        rows.append(BreakRow(
                            recordType: recordType,
                            start: clampedStart,
                            end: clampedEnd,
                            durationSeconds: duration,
                            strictnessTier: strictnessTier,
                            sessionCategory: sessionCategory,
                            outcome: outcome,
                            timeConfidence: "certain"
                        ))
                    } else {
                        rows.append(BreakRow(
                            recordType: recordType,
                            start: nil,
                            end: nil,
                            durationSeconds: nil,
                            strictnessTier: strictnessTier,
                            sessionCategory: sessionCategory,
                            outcome: outcome,
                            timeConfidence: "uncertain"
                        ))
                    }
                } else {
                    rows.append(BreakRow(
                        recordType: recordType,
                        start: clampedStart,
                        end: nil,
                        durationSeconds: nil,
                        strictnessTier: strictnessTier,
                        sessionCategory: sessionCategory,
                        outcome: outcome,
                        timeConfidence: "uncertain"
                    ))
                }
            }
        }

        // Preserve any unmatched break_ended rows as uncertain without fabricating start/duration.
        for event in scopedEvents where event.type == .breakEnded && !matchedEndIDs.contains(event.id) {
            let isPlanned = event.kind == "planned"
            let recordType = isPlanned ? "break_planned" : "break_ordinary"
            let certainEnd: Date? = (!forceUncertain && !event.isUncertainTime && event.date >= sessionStart)
                ? min(event.date, upperBound)
                : nil
            rows.append(BreakRow(
                recordType: recordType,
                start: nil,
                end: certainEnd,
                durationSeconds: nil,
                strictnessTier: strictnessTier,
                sessionCategory: sessionCategory,
                outcome: allowListedBreakOutcome(reason: event.reason, isPlanned: isPlanned),
                timeConfidence: "uncertain"
            ))
        }

        return rows
    }
}

private extension FlintHistoryEvent {
    var isUncertainTime: Bool {
        timeConfidence?.isUncertain == true || reason == "time_uncertain"
    }
}
