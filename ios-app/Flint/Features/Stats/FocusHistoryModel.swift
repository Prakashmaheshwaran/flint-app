import Foundation
import Combine
import FlintCore

@MainActor
final class FocusHistoryModel: ObservableObject {
    static let shared: FocusHistoryModel = {
        #if DEBUG
        if let preview = FocusHistoryPreview.make() { return preview }
        #endif
        return FocusHistoryModel(project: FlintProtectionHistoryProjection.projectLive)
    }()

    @Published private(set) var summary: FlintHistorySummary?
    @Published private(set) var shieldCounterSummary: FlintShieldCounterSummary
    @Published private(set) var refreshRevision: Int = 0
    let isPreview: Bool
    let presentsCompletions: Bool
    let acknowledgementKey: String
    private let sink: FlintHistorySink
    private let shieldCounter: FlintShieldCounterStore
    private let clock: () -> Date
    private let sessionClock: FlintClock
    private let calendar: Calendar
    var configuredCalendar: Calendar { calendar }
    private let activeSession: () -> FlintActiveSession?
    /// Projects break/pass intents committed by any process (host or extension) before reading.
    private let project: ((FlintHistoryStore, FlintHistorySnapshot) -> Void)?

    init(sink: FlintHistorySink = .shared,
         shieldCounter: FlintShieldCounterStore = .shared,
         clock: @escaping () -> Date = Date.init,
         sessionClock: FlintClock = .system,
         calendar: Calendar = .autoupdatingCurrent,
         activeSession: @escaping () -> FlintActiveSession? = { FlintGroupStore()?.loadActiveSession() },
         isPreview: Bool = false, presentsCompletions: Bool = true,
         acknowledgementKey: String = "flint.history.lastAcknowledgedCompletion",
         project: ((FlintHistoryStore, FlintHistorySnapshot) -> Void)? = nil) {
        self.sink = sink; self.shieldCounter = shieldCounter
        self.clock = clock; self.calendar = calendar; self.activeSession = activeSession
        self.sessionClock = sessionClock
        self.isPreview = isPreview; self.presentsCompletions = presentsCompletions
        self.acknowledgementKey = acknowledgementKey
        self.project = project
        self.shieldCounterSummary = shieldCounter.summary(now: clock(), calendar: calendar)
    }

    func refresh(completion: ((FlintHistorySummary) -> Void)? = nil) {
        let now = clock(), calendar = calendar, active = activeSession(), project = project
        let shieldCounter = self.shieldCounter
        sink.perform { [weak self] store in
            let snapshot = FlintHistoryReconciler.reconcile(store: store, activeSession: active, now: now,
                                                            calendar: calendar, project: project)
            let summary = FlintHistoryAggregator.summarize(snapshot, activeSessionID: active?.id, now: now, calendar: calendar)
            let shieldSummary = shieldCounter.summary(now: now, calendar: calendar)
            DispatchQueue.main.async {
                guard let self else { return }
                self.summary = summary
                self.shieldCounterSummary = shieldSummary
                self.refreshRevision &+= 1
                completion?(summary)
            }
        }
    }

    func clear(completion: @escaping (Bool, Bool) -> Void) {
        let active = activeSession()
        let keep = active.flatMap { $0.isLogicallyExpired(clock: sessionClock) ? nil : $0.id }
        let now = clock(), calendar = calendar, shieldCounter = self.shieldCounter
        sink.perform { [weak self] store in
            let success = store.clear(keepingRunningSession: keep)
            if success {
                shieldCounter.clear()
            }
            let shieldSummary = shieldCounter.summary(now: now, calendar: calendar)
            DispatchQueue.main.async {
                self?.shieldCounterSummary = shieldSummary
                self?.refresh()
                completion(success, success && keep != nil)
            }
        }
    }

    /// Reads a fresh non-mutating snapshot on the history worker queue and projects it
    /// into an in-memory RFC 4180 CSV payload. Never mutates `FlintHistoryStore` on disk.
    func exportCSV(completion: @escaping (FlintHistoryCSVExportResult) -> Void) {
        let now = clock(), timeZone = calendar.timeZone, active = activeSession()
        sink.perform { store in
            let snapshot = store.readOnlySnapshot()
            let result = FlintHistoryCSVExporter.export(
                snapshot,
                activeSessionID: active?.id,
                now: now,
                timeZone: timeZone
            )
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func exportDefaultFilename() -> String {
        FlintHistoryCSVExporter.defaultFilename(for: clock(), timeZone: calendar.timeZone)
    }

    func completionToPresent(in summary: FlintHistorySummary, defaults: UserDefaults = .standard) -> FlintHistorySessionSummary? {
        guard presentsCompletions, let latest = Self.latestCompletion(in: summary,
            acknowledgedID: defaults.string(forKey: acknowledgementKey)) else { return nil }
        let now = clock()
        guard calendar.isDate(latest.endedAt, inSameDayAs: now) ||
                (latest.endedAt <= now && now.timeIntervalSince(latest.endedAt) <= 12 * 3600) else {
            defaults.set(latest.id, forKey: acknowledgementKey)
            return nil
        }
        return latest
    }

    static func latestCompletion(in summary: FlintHistorySummary, acknowledgedID: String?) -> FlintHistorySessionSummary? {
        guard summary.availability != .unavailable,
              let latest = summary.sessions.filter({ $0.outcome == .completed })
                .max(by: { $0.endedAt == $1.endedAt ? $0.id < $1.id : $0.endedAt < $1.endedAt }),
              latest.id != acknowledgedID else { return nil }
        return latest
    }
}

enum FocusHistoryText {
    static let definition = "Counts focus sessions you start. Schedules and limits aren’t counted."
    static let degraded = "Some history couldn’t be read."
    static let activeFocusDaysTitle = "Active focus days (last 7 days)"
    static let exportButtonTitle = "Export focus history (CSV)"
    static let exportCaption = "Durations and breaks only. No app names or custom titles. Stays on this phone."
    static let exportUnavailableMessage = "Focus history is unavailable right now. Nothing was exported."
    static let exportUnavailableNote = "Focus history is unavailable right now."
    static let exportEmptyMessage = "No focus sessions to export yet."
    static let exportDegradedNote = "Some history couldn’t be read. Only readable sessions are exported."
    static let exportSuccessMessage = "Focus history exported."
    static let exportFailureMessage = "Couldn’t export focus history. Try again."

    static func unconfirmed(count: Int) -> String? {
        guard count > 0 else { return nil }
        if count == 1 { return NSLocalizedString("1 session couldn’t be confirmed.", comment: "Unconfirmed focus history") }
        return String.localizedStringWithFormat(NSLocalizedString("%ld sessions couldn’t be confirmed.",
            comment: "Unconfirmed focus history count"), count)
    }

    static func unconfirmed(_ days: [FlintHistoryDay]) -> String? {
        unconfirmed(count: days.reduce(0) { $0 + $1.unconfirmed })
    }

    static func activeFocusDaysValue(_ consistency: FlintFocusConsistency) -> String {
        let denominator = consistency.isPartialWindow ? consistency.observedDays : consistency.windowDays
        return "\(consistency.activeDays) of \(denominator)"
    }

    static func activeFocusDaysCaption(_ consistency: FlintFocusConsistency) -> String? {
        if consistency.isPartialWindow, let first = consistency.firstObservedDay {
            return "Tracked since \(first.formatted(.dateTime.month(.abbreviated).day()))"
        }
        if consistency.activeDays == 0 && consistency.observedDays == consistency.windowDays && consistency.windowDays > 0 {
            return "No focus sessions in the last 7 days."
        }
        return nil
    }

    static func canExport(_ summary: FlintHistorySummary?) -> Bool {
        guard let summary else { return false }
        return (summary.availability == .value || summary.availability == .degraded) && !summary.sessions.isEmpty
    }

    static func exportAccessibilityHint(summary: FlintHistorySummary?) -> String {
        guard let summary else { return "Available once focus history finishes loading." }
        if summary.availability == .unavailable { return exportUnavailableNote }
        if summary.availability == .empty || summary.sessions.isEmpty {
            return "Start a focus session before exporting."
        }
        return "Saves a local CSV of focus durations and breaks without app names or custom titles."
    }

    static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite else { return "No data" }
        if seconds > 0 && seconds < 60 { return "<1m" }
        let minutes = Int(max(0, seconds) / 60)
        let hours = minutes / 60, rest = minutes % 60
        return hours == 0 ? "\(minutes)m" : rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    static func spokenDuration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite else { return "No data" }
        if seconds > 0 && seconds < 60 { return "under 1 minute" }
        let minutes = Int(max(0, seconds) / 60)
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 {
            return "\(minutes) \(minutes == 1 ? "minute" : "minutes")"
        }
        let hourPart = "\(hours) \(hours == 1 ? "hour" : "hours")"
        if rest == 0 { return hourPart }
        return "\(hourPart) \(rest) \(rest == 1 ? "minute" : "minutes")"
    }

    static func today(_ summary: FlintHistorySummary?) -> String {
        guard let summary else { return "Loading focus history…" }
        if summary.availability == .unavailable { return "Focus history unavailable" }
        if summary.availability == .empty { return "No focus sessions yet" }
        return duration(summary.days.last?.focusedSeconds)
    }

    static func total(_ days: [FlintHistoryDay]) -> TimeInterval? {
        let values = days.compactMap(\.focusedSeconds)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    static func weekLabel(_ days: [FlintHistoryDay]) -> String {
        guard let first = days.first(where: { $0.focusedSeconds != nil }) else { return "No data for this range" }
        if days.first?.start == first.start { return "Focused in the last 7 days" }
        return "Focused since \(first.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))"
    }

    static func clearFeedback(success: Bool, keptRunningSession: Bool) -> String {
        guard success else { return "Focus history couldn’t be cleared. Try again." }
        return "Focus history cleared." + (keptRunningSession ? " Your running session was kept." : "")
    }
}

#if DEBUG
/// Simulator fixtures use a separate directory and the production append API. They never
/// grant Screen Time, affect enforcement, or read/write the real App Group history log.
@MainActor
private enum FocusHistoryPreview {
    static func make() -> FocusHistoryModel? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-FlintUIPreviewHistory") else { return nil }
        let mode = args.indices.contains(i + 1) ? args[i + 1] : "sample"
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let now = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: today)!
        let first = calendar.date(byAdding: .day, value: -4, to: today)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintHistoryPreview-\(UUID().uuidString)")
        let initial = FlintHistoryStore(directory: mode == "unavailable" ? nil : directory, clock: { first }, calendar: calendar)
        _ = initial.read()
        var active: FlintActiveSession?
        if mode != "empty" && mode != "unavailable" {
            for (offset, minutes) in [(-4, 30), (-3, 0), (-2, 50), (-1, 60), (0, 45)] where minutes > 0 {
                let day = calendar.date(byAdding: .day, value: offset, to: today)!
                let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
                let end = start.addingTimeInterval(Double(minutes * 60))
                let id = "preview-\(offset)"
                initial.append(.init(type: .started, session: id, at: start, plannedEnd: end,
                                     tier: "easy", source: "manual", name: "Preview · Deep study"))
                initial.append(.init(type: offset == -4 ? .endedEarly : .completed, session: id, at: end,
                                     route: offset == -4 ? "manual_stop" : nil))
            }
            if mode == "running" {
                active = FlintActiveSession(id: "preview-running", name: "Preview · Reading",
                    startedAt: now.addingTimeInterval(-600), endsAt: now.addingTimeInterval(1200),
                    breakLevel: .easy, monitorName: "preview-only")
                initial.append(FlintHistoryEvent(.started(active!, source: .manual, at: active!.startedAt)))
            }
        }
        let store = FlintHistoryStore(directory: mode == "unavailable" ? nil : directory, clock: { now }, calendar: calendar)
        let previewShieldCounter: FlintShieldCounterStore
        if mode == "unavailable" {
            previewShieldCounter = FlintShieldCounterStore(
                defaults: { nil },
                calendar: { calendar },
                now: { now }
            )
        } else {
            let suiteName = "flint.preview.shieldCounter.\(UUID().uuidString)"
            let previewDefaults = UserDefaults(suiteName: suiteName)
            previewDefaults?.removePersistentDomain(forName: suiteName)
            let counterStore = FlintShieldCounterStore(
                defaults: { previewDefaults },
                debounce: FlintShieldCounterDebounce(minimumInterval: 0),
                calendar: { calendar },
                now: { now }
            )
            if mode != "empty" {
                for (offset, count) in [(-4, 2), (-2, 2), (-1, 1), (0, 2)] {
                    if let day = calendar.date(byAdding: .day, value: offset, to: now) {
                        for step in 0..<count {
                            counterStore.recordBestEffort(now: day, uptime: TimeInterval(step * 10 + 10))
                        }
                    }
                }
            }
            previewShieldCounter = counterStore
        }
        return FocusHistoryModel(sink: FlintHistorySink(store: store),
            shieldCounter: previewShieldCounter,
            clock: { now },
            sessionClock: .init(now: { now }, monotonic: { 0 }, bootSessionID: { nil }, calendar: { calendar }),
            calendar: calendar,
            activeSession: { active }, isPreview: true, presentsCompletions: mode == "complete",
            acknowledgementKey: "flint.history.previewAcknowledged.\(UUID().uuidString)")
    }
}
#endif
