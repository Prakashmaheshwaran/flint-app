import SwiftUI
import FlintCore

/// Announce from the tap handler, never from a view update or a background refresh.
struct RetryFeedback: Equatable {
    private(set) var attempt = 0
    private(set) var message: String?

    #if DEBUG
    var storageDetails: String?

    @ViewBuilder var diagnosticText: some View {
        if let storageDetails {
            Text("Storage check: \(storageDetails)")
                .font(.callout)
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
        }
    }
    #endif

    mutating func clear() {
        message = nil
        #if DEBUG
        storageDetails = nil
        #endif
    }

    @MainActor mutating func report(_ outcome: String, announce: @MainActor (String) -> Void = { text in
        UIAccessibility.post(notification: .announcement, argument: NSAttributedString(
            string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }) {
        attempt += 1
        let text = "Retry \(attempt): \(outcome)"
        message = text
        announce(text)
    }

    @ViewBuilder var label: some View {
        if let message {
            Text(message).font(.callout).foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
        }
    }
}

/// Pure visual and VoiceOver copy for immediate Hardcore activation confirmations in `RuleMutationSheet`.
enum RuleImmediateHardcorePresentation {
    static let headline = "Start this Hardcore schedule now?"
    static let confirmButtonTitle = "Save and start Hardcore"

    static func bodyText(
        end: Date,
        relativeTo now: Date,
        timeZone: TimeZone,
        locale: Locale = .current
    ) -> String {
        let endText = FlintEndTimeFormatting.atDisplay(end, relativeTo: now, timeZone: timeZone, locale: locale)
        return "Saving these hours will start blocking right away and stay locked \(endText). You can’t end a Hardcore schedule early. An available Emergency Pass is a separate recovery option."
    }

    static func spokenBodyText(
        end: Date,
        relativeTo now: Date,
        timeZone: TimeZone,
        locale: Locale = .current
    ) -> String {
        let endText = FlintEndTimeFormatting.atSpoken(end, relativeTo: now, timeZone: timeZone, locale: locale)
        return "Saving these hours will start blocking right away and stay locked \(endText). You can’t end a Hardcore schedule early. An available Emergency Pass is a separate recovery option."
    }

    static func confirmedAnnouncement(
        end: Date,
        relativeTo now: Date,
        timeZone: TimeZone,
        locale: Locale = .current
    ) -> String {
        let endText = FlintEndTimeFormatting.atSpoken(end, relativeTo: now, timeZone: timeZone, locale: locale)
        return "Saved. Hardcore schedule started and ends \(endText)."
    }
}

/// All rule editors render the arbiter's result. Display time never authorizes a mutation;
/// even a matured wait returns to the persisted gate for a final explicit confirmation.
@MainActor
final class RuleMutationFlow: ObservableObject {
    private let reportsSavedRetry: Bool
    init(reportsSavedRetry: Bool = true) { self.reportsSavedRetry = reportsSavedRetry }
    @Published var isPresented = false
    @Published private(set) var result: FlintRuleMutationResult = .unavailable
    private(set) var scope = "Rule"
    private(set) var checkedAt = Date()
    private var operation: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)?
    private var cancellation: (FlintRuleConfirmation?) -> Void = { _ in }
    private var ticket: FlintRuleConfirmation?
    private var saved: () -> Void = {}
    private(set) var canRetrySave = false
    @Published private(set) var retry = RetryFeedback()

    @discardableResult
    func run(scope: String, canRetrySave: Bool = false,
             operation: @escaping (FlintRuleConfirmation?) -> FlintRuleMutationResult,
             cancel: @escaping (FlintRuleConfirmation?) -> Void = { _ in }, onSaved: @escaping () -> Void = {}) -> Bool {
        self.scope = scope; self.operation = operation; cancellation = cancel; saved = onSaved
        self.canRetrySave = canRetrySave
        retry = RetryFeedback()
        ticket = nil
        accept(operation(nil))
        return result.didSave
    }
    func confirm(_ ticket: FlintRuleConfirmation) {
        guard let operation else { return }
        let retrying: Bool
        if case .authorizedButNotSaved = result { retrying = true } else { retrying = false }
        if !retrying { retry = RetryFeedback() }
        accept(operation(ticket))
        if retrying { reportRetry() }
    }
    func checkAgain() {
        if case .deletionBlocked = result {
            // Re-check live protection without ever auto-executing a deletion when protection ends.
            Task {
                let evaluated = await Task.detached(priority: .userInitiated) {
                    FlintRuleDeletionGuard.evaluate()
                }.value
                switch evaluated {
                case .allowed:
                    cancel()
                    UIAccessibility.post(notification: .announcement,
                                         argument: "Protection ended. You can try deleting again.")
                case .unavailable:
                    self.result = .unavailable
                case let .blocked(blockers, nextOpportunity, hasOpenEnded):
                    self.result = .deletionBlocked(blockers: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded)
                }
            }
            return
        }
        guard let operation else { return }
        let retrying = canRetrySave && result == .unavailable
        accept(operation(nil))
        if retrying { reportRetry() }
    }
    private func reportRetry() {
        if result.didSave && !reportsSavedRetry {
            retry.clear()
            return
        }
        switch result {
        case .deletionBlocked: retry.report("Rules can’t be deleted while protection is active.")
        case .invalid(FlintSleepRulesController.unconfirmedSave): retry.report(FlintSleepRulesController.unconfirmedSave)
        case .applied: retry.report("Changes saved.")
        case .queued: retry.report("Changes queued.")
        case .unavailable, .authorizedButNotSaved: retry.report("Still unable to save. Your draft was kept.")
        case .confirmationRequired, .deferRequired, .editDelayRequired, .nextOccurrenceRequired: retry.report("Review and confirm your changes.")
        default: retry.report("Changes weren’t saved. Review the details.")
        }
    }
    func cancel() { cancellation(ticket); operation = nil; cancellation = { _ in }; ticket = nil; isPresented = false }
    private func accept(_ result: FlintRuleMutationResult) {
        self.result = result; checkedAt = Date()
        switch result {
        case let .confirmationRequired(ticket, _), let .deferRequired(ticket, _),
             let .editDelayRequired(ticket, _, _),
             let .nextOccurrenceRequired(ticket, _), let .authorizedButNotSaved(ticket, _),
             let .waiting(ticket, _, _): self.ticket = ticket
        case let .invalid(reason):
            UIAccessibility.post(notification: .announcement, argument: reason)
        default: break
        }
        if result.didSave {
            operation = nil; cancellation = { _ in }; ticket = nil; isPresented = false; saved()
        } else { isPresented = true }
    }
}

extension View {
    func ruleMutationFlow(_ flow: RuleMutationFlow) -> some View {
        modifier(RuleMutationPresenter(flow: flow))
    }
}

/// Persisted future changes remain cancellable after their original sheet/ticket is gone.
struct QueuedRuleChangeView: View {
    let protection: FlintRuleProtection
    var ruleName: String = "Rule"
    var onCommitDelete: (() -> Void)? = nil
    let cancel: () -> Bool

    static func displaySummary(
        for queued: FlintQueuedRuleChange,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let endText = FlintEndTimeFormatting.display(
            queued.window.end,
            relativeTo: referenceDate,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
        return "\(queued.summary) · after \(endText)"
    }

    static func spokenSummary(
        for queued: FlintQueuedRuleChange,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let spokenAction = queued.summary
            .replacingOccurrences(of: " · ", with: ", ")
            .replacingOccurrences(of: "·", with: ", ")
        let endText = FlintEndTimeFormatting.spoken(
            queued.window.end,
            relativeTo: referenceDate,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
        return "\(spokenAction), after \(endText)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let queued = protection.queuedChange {
                let referenceDate = Date()
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.displaySummary(for: queued, referenceDate: referenceDate))
                        .font(.caption).foregroundStyle(FlintBrand.emberText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Self.spokenSummary(for: queued, referenceDate: referenceDate))
                    if let reason = queued.failureReason { Text(reason).font(.caption) }
                    Button("Cancel queued change") { _ = cancel() }.font(.caption).frame(minHeight: 44)
                }
            }
            if let pending = protection.pendingEditDelay {
                PendingEditDelayCard(
                    ruleName: ruleName,
                    pending: pending,
                    activeOccurrenceEnd: protection.occurrence?.end,
                    onCommitDelete: onCommitDelete,
                    onCancel: cancel
                )
            }
        }
    }
}

private struct RuleMutationPresenter: ViewModifier {
    @ObservedObject var flow: RuleMutationFlow
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top) {
            if !flow.isPresented, flow.result.didSave, flow.retry.message != nil {
                flow.retry.label.padding(.horizontal).background(FlintBrand.card)
            }
        }.sheet(isPresented: Binding(get: { flow.isPresented }, set: { if !$0 { flow.cancel() } })) {
            RuleMutationSheet(flow: flow)
        }
    }
}

private struct RuleMutationSheet: View {
    @ObservedObject var flow: RuleMutationFlow
    @State private var emergencyPassStatus: FlintEmergencyPassStatus?

    var body: some View {
        NavigationStack {
            if case let .deletionBlocked(blockers, nextOpportunity, hasOpenEnded) = flow.result {
                let isSleep = flow.scope == "Sleep and Morning Assist"
                RuleDeletionGuardContent(
                    presentation: RuleDeletionGuardPresentation(
                        itemName: flow.scope,
                        itemType: isSleep ? "sleep" : "rule",
                        stableID: flow.scope,
                        status: .blocked(from: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded),
                        customHeading: isSleep ? "Can’t turn off Sleep" : nil,
                        customLead: isSleep ? "Turning this off would remove an active Sleep or Morning Assist window." : nil
                    ),
                    passSummary: RuleDeletionGuardPresentation.passSummary(from: emergencyPassStatus),
                    onCheckAgain: {
                        refreshPass()
                        flow.checkAgain()
                    },
                    onEmergencyPass: {
                        flow.cancel()
                        NotificationCenter.default.post(name: .flintOpenEmergencyPass, object: nil)
                    },
                    onBack: { flow.cancel() }
                )
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Back") { flow.cancel() }
                    }
                }
                .onAppear { refreshPass() }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(flow.scope).font(.title2).bold()
                        flow.retry.label
                        content
                        if case .editDelayRequired = flow.result {} else {
                            Button("Go back", role: .cancel) { flow.cancel() }.frame(minHeight: 44)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                }
                .navigationTitle("Rule change")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func refreshPass() {
        Task {
            emergencyPassStatus = await Task.detached(priority: .userInitiated) {
                try? FlintEmergencyPassController().status().get()
            }.value
        }
    }

    @ViewBuilder private var content: some View {
        switch flow.result {
        case .deletionBlocked:
            EmptyView()
        case let .confirmationRequired(ticket, raisesTier):
            if !raisesTier,
               let immediateRule = ticket.preview.first(where: { $0.immediateHardcoreActivation && $0.window != nil }),
               let immediateWindow = immediateRule.window {
                let targetZone = TimeZone(identifier: immediateRule.timeZoneID) ?? .current
                let referenceDate = flow.checkedAt
                VStack(alignment: .leading, spacing: 14) {
                    Text(RuleImmediateHardcorePresentation.headline)
                        .flintTitle(24)
                        .foregroundStyle(FlintBrand.bone)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(
                        RuleImmediateHardcorePresentation.bodyText(
                            end: immediateWindow.end,
                            relativeTo: referenceDate,
                            timeZone: targetZone
                        )
                    )
                    .flintSecondary(15)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(
                        RuleImmediateHardcorePresentation.spokenBodyText(
                            end: immediateWindow.end,
                            relativeTo: referenceDate,
                            timeZone: targetZone
                        )
                    )
                    preview(ticket)
                    Button(RuleImmediateHardcorePresentation.confirmButtonTitle) {
                        flow.confirm(ticket)
                        if flow.result.didSave {
                            UIAccessibility.post(
                                notification: .announcement,
                                argument: RuleImmediateHardcorePresentation.confirmedAnnouncement(
                                    end: immediateWindow.end,
                                    relativeTo: referenceDate,
                                    timeZone: targetZone
                                )
                            )
                        }
                    }
                    .buttonStyle(BoneButtonStyle())
                    .frame(minHeight: 44)
                }
            } else {
                preview(ticket)
                Text(raisesTier
                     ? "Confirm the new tier. Harder requires a wait before weakening an active rule. Hardcore keeps its protection until the occurrence ends; an available Emergency Pass is a separate recovery option."
                     : "Confirm this change to the named rule. Its saved revision will be checked again before anything changes.")
                if !raisesTier, ticket.preview.contains(where: { $0.action == .edit && $0.tier == .hardcore }) {
                    Text("Hardcore keeps its protection until the occurrence ends. An available Emergency Pass is a separate recovery option.")
                }
                Button(raisesTier ? "Confirm tier and save" : "Confirm change") { flow.confirm(ticket) }.buttonStyle(.borderedProminent)
            }
        case let .waiting(ticket, remaining, required):
            preview(ticket)
            Text("Available in \(Int(required / 60)) \(required == 60 ? "minute" : "minutes")")
            Text("The wait belongs to this rule and this exact change. Coming back to this screen does not reset committed waits.")
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let display = max(0, remaining - context.date.timeIntervalSince(flow.checkedAt))
                Text(display > 0 ? "About \(Int(ceil(display))) seconds remaining" : "Check the saved wait, then confirm your change.")
                    .monospacedDigit()
            }
            if remaining == 0 {
                Button("Confirm change") { flow.confirm(ticket) }.buttonStyle(.borderedProminent)
            } else {
                Button("Check saved wait") { flow.checkAgain() }.buttonStyle(.borderedProminent)
            }
        case let .deferRequired(ticket, end):
            Text("Protected until \(end.formatted(date: .abbreviated, time: .shortened)). Save for after this occurrence.")
            preview(ticket)
            Text(ticket.preview.contains(where: { $0.deferredUntil == nil })
                 ? "The rows marked for confirmation apply now. Each protected occurrence keeps its current snapshot until its own end; queued changes appear separately."
                 : "The current rule stays effective. Your queued change will appear separately.")
            if ticket.confirmsTierIncrease { tierDisclosure }
            Button("Save for after this occurrence") { flow.confirm(ticket) }.buttonStyle(.borderedProminent)
        case let .editDelayRequired(ticket, duration, action):
            let durationLabel = FlintEditDelayDuration.label(for: duration)
            let adjective = FlintEditDelayDuration.adjectiveLabel(for: duration)
            let verb: String = {
                switch action {
                case .edit: return "update"
                case .turnOff: return "turn off"
                case .delete: return "delete"
                }
            }()
            let targetName = ticket.preview.first?.name ?? flow.scope
            VStack(alignment: .leading, spacing: 14) {
                Text("Wait \(durationLabel) to \(verb) “\(targetName)”?")
                    .flintTitle(24)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("editDelay.ruleConfirm.title")
                Text("Your rule stays intact until the \(adjective) delay finishes. If you change your mind, you can cancel anytime.")
                    .flintSecondary(15)
                    .fixedSize(horizontal: false, vertical: true)
                preview(ticket)
                if ticket.confirmsTierIncrease { tierDisclosure }
                Button("Start \(adjective) delay") {
                    flow.confirm(ticket)
                    if flow.result.didSave {
                        UIAccessibility.post(
                            notification: .announcement,
                            argument: "Edit Delay started for \(targetName). Ready in \(FlintEditDelayFormatting.spokenRemaining(duration))."
                        )
                    }
                }
                .buttonStyle(BoneButtonStyle())
                .accessibilityIdentifier("editDelay.ruleConfirm.start")

                Button("Keep rule as is") {
                    flow.cancel()
                }
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("editDelay.ruleConfirm.cancel")
            }
        case let .nextOccurrenceRequired(ticket, end):
            Text("This change is unavailable for today's exhausted Time Limit. Today's rule stays effective until \(end.formatted(date: .abbreviated, time: .shortened)).")
            preview(ticket)
            Text("Save this change for the next daily occurrence. Your queued change will appear separately.")
            if ticket.confirmsTierIncrease { tierDisclosure }
            Button("Save for the next occurrence") { flow.confirm(ticket) }.buttonStyle(.borderedProminent)
        case let .authorizedButNotSaved(ticket, end):
            preview(ticket)
            Text("Change authorized but not saved — try again. Existing protection stays until \(end.formatted(date: .abbreviated, time: .shortened)).")
            Text("Confirm to retry this exact change. Its committed wait will not be spent again.")
            Button("Confirm and retry saving") { flow.confirm(ticket) }.buttonStyle(.borderedProminent)
        case let .denied(_, cause, tier, end):
            Text("\(cause) · \(tier.rawValue.capitalized)")
            if let end { Text("Protected until \(end.formatted(date: .abbreviated, time: .shortened)).") }
            Text(passStatus)
        case .staleRevision:
            Text("This rule changed while you were editing. Go back and reopen its latest version before confirming.")
        case let .invalid(reason):
            Text(reason)
                .foregroundStyle(FlintBrand.danger)
                .fixedSize(horizontal: false, vertical: true)
        case .unavailable:
            if flow.canRetrySave {
                Text("Sleep changes couldn’t be saved. Your draft and existing protection were kept.")
                Button("Try again") { flow.checkAgain() }.buttonStyle(.borderedProminent)
            } else {
                Text("Rule changes are unavailable. Your draft and existing protection were kept. Go back and try again.")
            }
        case .applied, .queued: EmptyView()
        }
    }

    private var tierDisclosure: some View {
        Text("Confirm the saved tier. Harder requires a wait before weakening an active rule. Hardcore keeps its protection until the occurrence ends; an available Emergency Pass is a separate recovery option.")
    }

    @ViewBuilder private func preview(_ ticket: FlintRuleConfirmation) -> some View {
        ForEach(ticket.preview) { rule in
            VStack(alignment: .leading, spacing: 4) {
                Text("\(rule.name) · \(rule.tier.rawValue.capitalized)").font(.headline)
                if rule.action == .delete { Text("Delete this rule.") }
                else if rule.action == .turnOff { Text("Turn off this rule.") }
                else {
                    Text("\(rule.allowList ? "Allow" : "Block"): \(rule.applicationCount) apps, \(rule.categoryCount) categories, \(rule.webDomainCount) websites")
                    if let budget = rule.budget { Text(rule.isTimeLimit ? "\(budget) minutes per day" : "\(budget) credits per day") }
                }
                if let window = rule.window {
                    Text(selectedWindow(window, zoneID: rule.timeZoneID))
                }
                if let end = rule.deferredUntil {
                    Text("Applies when this occurrence ends at \(end.formatted(date: .abbreviated, time: .shortened)).")
                    if rule.offersEarlierHarderEdit {
                        Text("To change it sooner, edit this rule on its own and complete its wait.")
                    }
                } else if ticket.preview.contains(where: { $0.deferredUntil != nil }) {
                    Text("Applies when you confirm this batch.")
                }
            }
            .font(.subheadline)
        }
    }

    private func selectedWindow(_ window: FlintRuleWindow, zoneID: String) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = TimeZone(identifier: zoneID) ?? .current
        return "Selected window: \(window.start.formatted(style)) – \(window.end.formatted(style)) (\(zoneID))"
    }

    private var passStatus: String {
        guard let state = try? FlintProtectionLedger.appGroup()?.read().get() else { return "Emergency Pass status unavailable." }
        let status = state.pass.status(at: .init(clock: .system), hasActiveCommitment: true)
        switch status.eligibility {
        case .available: return "Emergency Pass available in recovery."
        case let .coolingDown(remaining): return "Emergency Pass available in about \(Int(ceil(remaining / 3600))) hours."
        case .nothingToRecover: return "No active commitment to recover."
        case .unavailable: return "Emergency Pass status unavailable."
        }
    }
}
