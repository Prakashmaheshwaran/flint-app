import SwiftUI
import FlintCore

/// Pure, local-only explanation of every Flint rule, timer, limit, or fault state that could
/// explain why an app or site is blocked right now. Never claims Apple Screen Time confirmed an
/// individual app shield, and never describes potential limits, unavailable data, or recovery as quiet.
struct BlockedStatusPresentation: Equatable {
    struct Input: Equatable {
        var snapshot: FlintProtectionStatusSnapshot?
        var selectionHints: [String: FlintProtectionStatus.CoverageInputs.SelectionHint] = [:]
        var unavailableSources: [FlintProtectionStatus.CoverageInputs.Source] = []
        var ordinaryBreakEnd: Date? = nil
        var now: Date
    }

    enum SummaryState: Equatable {
        case unauthorized
        case recovery(until: Date?)
        case unavailable
        case degraded
        case overlapping(count: Int)
        case allowListActive(name: String, until: Date?)
        case singleActive(name: String, until: Date?)
        case potentialLimit(name: String)
        case clear
    }

    struct Row: Equatable, Identifiable {
        let id: String
        let causeID: String
        let kind: FlintProtectionStatusSnapshot.Kind
        let isCooldown: Bool
        let isDelayedBlock: Bool
        let isAllowList: Bool
        let includesCategories: Bool
        let enforcing: Bool
        let name: String
        let kindLabel: String
        let tierLabel: String
        let timingDetail: String
        let scopeSummary: String?
        let noEarlyStopNote: String?

        var accessibilitySummary: String {
            var parts = [name, kindLabel, tierLabel, timingDetail]
            if let scopeSummary { parts.append(scopeSummary) }
            if let noEarlyStopNote { parts.append(noEarlyStopNote) }
            return parts.joined(separator: ", ")
        }
    }

    static let honestySentence =
        "Flint checks your saved rules and timers on this iPhone. Apple Screen Time doesn’t confirm to Flint whether a specific app is shielded right now."

    static let overlapCallout =
        "Several rules may apply. Each keeps its own end time. An app stays blocked if any active rule still covers it."

    static let allowListCallout =
        "An allow list blocks every app not on its list, even if your other rules don’t include that app."

    static let categoryCallout =
        "Categories are managed by Apple. Flint can’t tell which individual apps are inside a category."

    static let emergencyPassSubtitle =
        "Review your 60-minute recovery option. One pass every 7 days."

    let isApplyingRecovery: Bool
    let state: SummaryState
    let headline: String
    let bodyCopy: String
    let honestyNote: String
    let rows: [Row]
    let missingDomains: [String]
    let ordinaryBreakEnd: Date?
    let showsOverlapCallout: Bool
    let showsAllowListCallout: Bool
    let showsCategoryCallout: Bool
    let showsCheckAgain: Bool
    let showsEmergencyPass: Bool

    /// True only when Flint is authorized, all records were readable and verified healthy,
    /// recovery is not active, and no active or potential rules/limits/presets exist.
    var allowsQuietIdle: Bool {
        state == .clear && rows.isEmpty && missingDomains.isEmpty
    }

    /// Daily time limits, open limits, and the Instagram preset surfaced for Today overlap rows.
    var secondaryLimitAndPresetRows: [Row] {
        rows.filter { row in
            (row.kind == .timeLimit && !row.isCooldown)
                || row.kind == .openLimit
                || (row.isCooldown && !FlintUsageCooldownRule.isCooldownCommitment(row.causeID))
        }
    }

    var entrySubtitle: String {
        switch state {
        case .unauthorized:
            return "Screen Time access is off"
        case .recovery:
            return "Paused for Emergency Pass"
        case .unavailable:
            return headline
        case .degraded:
            return "Some rules need a check"
        case let .overlapping(count):
            return "\(count) rules may apply · see overlaps and end times"
        case .allowListActive:
            return "An allow list is active · see what it covers"
        case .singleActive:
            return "1 rule is active · see end time and scope"
        case .potentialLimit:
            return "A limit or preset may be blocking"
        case .clear:
            return "Check active rules, limits and overlaps"
        }
    }

    static func from(coverage: FlintProtectionStatus.CoverageInputs?, now: Date = Date()) -> Self {
        guard let coverage else {
            return Self(Input(snapshot: nil, now: now))
        }
        let snapshot = FlintProtectionStatusBuilder.make(coverage.protection)
        var hints: [String: FlintProtectionStatus.CoverageInputs.SelectionHint] = [:]
        for cause in snapshot.causes {
            if hints[cause.id] == nil {
                hints[cause.id] = coverage.selectionHint(for: cause)
            } else {
                hints[cause.id] = .unknown
            }
        }
        return Self(Input(
            snapshot: snapshot,
            selectionHints: hints,
            unavailableSources: coverage.unavailableSources,
            ordinaryBreakEnd: coverage.ordinaryBreakEnd,
            now: coverage.protection.now
        ))
    }

    init(_ input: Input) {
        isApplyingRecovery = input.snapshot?.degradedReasons.contains("recovery_applying") == true
        honestyNote = Self.honestySentence
        let domains = Self.domainNames(for: input.unavailableSources)
        missingDomains = domains

        guard let snapshot = input.snapshot else {
            state = .unavailable
            headline = "Can’t check blocks"
            bodyCopy = Self.unavailableBody(domains: domains)
            rows = []
            ordinaryBreakEnd = nil
            showsOverlapCallout = false
            showsAllowListCallout = false
            showsCategoryCallout = false
            showsCheckAgain = true
            showsEmergencyPass = true
            return
        }

        let orderedCauses = AppDetailPresentation.ordered(snapshot.causes)
        let mappedRows: [Row] = snapshot.state == .unavailable
            ? []
            : orderedCauses.enumerated().map { offset, cause in
                Self.makeRow(
                    offset: offset,
                    cause: cause,
                    snapshotState: snapshot.degradedReasons.contains("recovery_applying") ? .degraded : snapshot.state,
                    hint: input.selectionHints[cause.id] ?? .unknown,
                    now: input.now
                )
            }
        rows = mappedRows
        showsOverlapCallout = mappedRows.count >= 2
        showsAllowListCallout = mappedRows.contains(where: \.isAllowList)
        showsCategoryCallout = mappedRows.contains(where: \.includesCategories)

        let reasons = Set(snapshot.degradedReasons)
        let isUnauthorized = reasons.contains("not_authorized")
        let recoveryUntil = snapshot.pass.recoveryUntil.flatMap { $0 > input.now ? $0 : nil }
        let isRecovery = snapshot.state == .suspended || recoveryUntil != nil
        let isUnavailable = snapshot.state == .unavailable
            || !domains.isEmpty
            || reasons.contains("record_unreadable")
            || reasons.contains("state_unavailable")
        let isDegraded = snapshot.state == .degraded || !reasons.isEmpty

        if isUnauthorized {
            state = .unauthorized
            headline = "Screen Time access is off"
            bodyCopy = "Flint can’t apply or clear blocks while Screen Time access is off. If an app is still blocked, check Apple Screen Time in Settings."
            ordinaryBreakEnd = nil
            showsCheckAgain = true
            showsEmergencyPass = false
        } else if reasons.contains("recovery_applying") {
            state = .degraded
            headline = "Recovery needs to finish"
            bodyCopy = "Flint hasn’t confirmed all changes yet. Open Emergency Pass to check the saved recovery."
            ordinaryBreakEnd = nil
            showsCheckAgain = true
            showsEmergencyPass = true
        } else if isRecovery {
            state = .recovery(until: recoveryUntil)
            headline = "Paused for Emergency Pass"
            if let recoveryUntil {
                let untilText = AppDetailPresentation.endText(recoveryUntil, now: input.now)
                bodyCopy = "Flint paused protection until \(untilText). If an app still shows a shield, tap Check again or check Apple Screen Time in Settings."
            } else {
                bodyCopy = "Flint paused protection for Emergency Pass recovery. If an app still shows a shield, tap Check again or check Apple Screen Time in Settings."
            }
            ordinaryBreakEnd = nil
            showsCheckAgain = true
            showsEmergencyPass = true
        } else if isUnavailable {
            state = .unavailable
            headline = domains.isEmpty ? "Can’t check blocks" : "Some rules can’t be read"
            bodyCopy = Self.unavailableBody(domains: domains)
            ordinaryBreakEnd = nil
            showsCheckAgain = true
            showsEmergencyPass = true
        } else if isDegraded {
            state = .degraded
            headline = "Some rules need a check"
            bodyCopy = "Flint couldn’t confirm every rule’s status. Active blocks may still apply until you check again."
            ordinaryBreakEnd = nil
            showsCheckAgain = true
            showsEmergencyPass = true
        } else if mappedRows.count >= 2 {
            state = .overlapping(count: mappedRows.count)
            let allEnforcing = mappedRows.allSatisfy(\.enforcing)
            headline = allEnforcing
                ? "\(mappedRows.count) rules are active in Flint"
                : "\(mappedRows.count) rules may be active in Flint"
            bodyCopy = "Each rule keeps its own end time. When one ends, an app stays blocked if another rule still covers it."
            ordinaryBreakEnd = input.ordinaryBreakEnd
            showsCheckAgain = false
            showsEmergencyPass = true
        } else if let only = mappedRows.first, let onlyCause = orderedCauses.first {
            ordinaryBreakEnd = input.ordinaryBreakEnd
            showsCheckAgain = false
            showsEmergencyPass = true
            if only.isAllowList && only.enforcing {
                state = .allowListActive(name: only.name, until: onlyCause.end)
                headline = "An allow list is active"
                let untilText = onlyCause.end.map { " until \(AppDetailPresentation.endText($0, now: input.now))" } ?? ""
                bodyCopy = "Everything not on \(only.name) can be blocked\(untilText), even if another rule ended."
            } else if only.enforcing {
                state = .singleActive(name: only.name, until: onlyCause.end)
                headline = "1 rule is active in Flint"
                let untilText = onlyCause.end.map { "Ends at \(AppDetailPresentation.endText($0, now: input.now)). " } ?? ""
                bodyCopy = "\(untilText)Screen Time doesn’t confirm whether an individual app is blocked."
            } else {
                state = .potentialLimit(name: only.name)
                if only.kind == .openLimit {
                    headline = "An open limit may be blocking"
                    bodyCopy = "\(only.name) blocks between allowed opens. Flint can’t confirm from here whether an app is currently shielded."
                } else if only.isCooldown {
                    headline = "A cooldown rule is active"
                    bodyCopy = "\(only.name) blocks once its usage window is reached. Flint can’t confirm from here whether an app is currently shielded."
                } else {
                    headline = "A daily limit may be blocking"
                    bodyCopy = "\(only.name) blocks once today’s allowance is used. Flint can’t confirm from here whether today’s limit was reached."
                }
            }
        } else {
            state = .clear
            headline = "No Flint rules are active"
            bodyCopy = "Flint has no active sessions, schedules, limits, or cooldowns right now. If an app is still blocked, check Apple Screen Time Downtime or App Limits in Settings."
            ordinaryBreakEnd = input.ordinaryBreakEnd
            showsCheckAgain = true
            showsEmergencyPass = false
        }
    }

    private static func makeRow(
        offset: Int,
        cause: FlintProtectionStatusSnapshot.Cause,
        snapshotState: FlintProtectionStatusSnapshot.State,
        hint: FlintProtectionStatus.CoverageInputs.SelectionHint,
        now: Date
    ) -> Row {
        let isCooldown = cause.isCooldown
        let isDelayedBlock = cause.kind == .oneShotSchedule && cause.id == FlintDelayedBlock.commitmentID
        let kindLabel = isCooldown && !FlintUsageCooldownRule.isCooldownCommitment(cause.id) ? "Instagram preset" : isCooldown
            ? "Usage cooldown"
            : (isDelayedBlock ? "Delayed block" : AppDetailPresentation.kindName(cause.kind))
        let tierLabel = isCooldown && cause.tier == .hardcore ? "Pro" : AppDetailPresentation.tierName(cause.tier)
        let name = FlintDisplayText.trimmedName(cause.displayName, fallback: kindLabel)
        let end = cause.end.map { AppDetailPresentation.endText($0, now: now) }

        let timingDetail: String
        switch (cause.enforcing, end) {
        case _ where snapshotState == .suspended:
            timingDetail = "Paused by Emergency Pass"
        case _ where snapshotState == .degraded:
            timingDetail = "Flint can’t confirm this rule right now"
        case (true, let end?):
            timingDetail = "Until \(end)"
        case (true, nil):
            timingDetail = "Until stopped"
        case (false, let end?) where isCooldown:
            timingDetail = "Starts blocking when usage limit is reached · resets \(end)"
        case (false, nil) where isCooldown:
            timingDetail = "Starts blocking when usage limit is reached"
        case (false, _) where isDelayedBlock:
            timingDetail = "Timer waiting to start blocking"
        case (false, let end?) where cause.kind == .timeLimit:
            timingDetail = "Blocks if today’s limit was reached · resets \(end)"
        case (false, nil) where cause.kind == .timeLimit:
            timingDetail = "Blocks if today’s limit was reached"
        case (false, let end?) where cause.kind == .openLimit:
            timingDetail = "Blocks between allowed opens · resets \(end)"
        case (false, nil) where cause.kind == .openLimit:
            timingDetail = "Blocks between allowed opens"
        case (false, let end?):
            timingDetail = "Ends \(end)"
        case (false, nil):
            timingDetail = "End time unavailable"
        }

        let isAllowList: Bool
        let includesCategories: Bool
        let scopeSummary: String?
        switch hint {
        case let .chosen(items, hasCategories):
            isAllowList = false
            includesCategories = hasCategories
            scopeSummary = hasCategories
                ? "\(FlintDisplayText.itemCount(items)) · includes a category"
                : FlintDisplayText.itemCount(items)
        case let .allowList(exceptions):
            isAllowList = true
            includesCategories = false
            scopeSummary = "Allow list · \(FlintDisplayText.appCount(exceptions)) allowed, blocks everything else"
        case .unknown:
            isAllowList = false
            includesCategories = false
            scopeSummary = nil
        }

        let noEarlyStopNote: String? = (cause.tier == .hardcore || isCooldown || isDelayedBlock)
            ? "No breaks or early stop."
            : nil

        return Row(
            id: String(offset),
            causeID: cause.id,
            kind: cause.kind,
            isCooldown: isCooldown,
            isDelayedBlock: isDelayedBlock,
            isAllowList: isAllowList,
            includesCategories: includesCategories,
            enforcing: cause.enforcing,
            name: name,
            kindLabel: kindLabel,
            tierLabel: tierLabel,
            timingDetail: timingDetail,
            scopeSummary: scopeSummary,
            noEarlyStopNote: noEarlyStopNote
        )
    }

    private static func domainNames(for sources: [FlintProtectionStatus.CoverageInputs.Source]) -> [String] {
        var result: [String] = []
        for source in sources {
            let label: String
            switch source {
            case .session: label = "Focus session"
            case .schedules: label = "Schedules"
            case .timeLimits: label = "Daily limits"
            case .openLimits: label = "Open limits"
            case .cooldowns: label = "Usage cooldowns"
            case .delayedBlock: label = "Delayed block"
            case .protection: label = "Protection state"
            }
            if !result.contains(label) {
                result.append(label)
            }
        }
        return result
    }

    private static func unavailableBody(domains: [String]) -> String {
        guard !domains.isEmpty else {
            return "Flint can’t read every protection record right now. Active blocks may still apply, so Flint won’t say you’re clear."
        }
        let joined = domains.joined(separator: ", ")
        return "Flint can’t read \(joined) right now. Blocks from those rules may still be active, so Flint won’t say you’re clear."
    }
}

/// Sheet presented from Today explaining every local Flint rule or fault that may be blocking an app.
struct BlockedStatusSheet: View {
    var onOpenRules: () -> Void = {}
    var onChanged: () -> Void = {}
    var loadCoverage: () -> FlintProtectionStatus.CoverageInputs? = { AppDetailLoader.coverage() }

    @Environment(\.dismiss) private var dismiss
    @State private var presentation: BlockedStatusPresentation?
    @State private var refreshAt: Date?
    @State private var showEmergencyPass = false

    var body: some View {
        NavigationStack {
            Group {
                if let presentation {
                    ScrollView {
                        BlockedStatusContent(
                            presentation: presentation,
                            onCheckAgain: load,
                            onOpenRules: {
                                dismiss()
                                onOpenRules()
                            },
                            onEmergencyPass: { showEmergencyPass = true }
                        )
                    }
                    .background(FlintGroundBackground(fadeHeight: 200, glow: 0.10))
                } else {
                    ScrollView {
                        ProgressView()
                            .accessibilityLabel("Loading")
                            .padding(.top, 32)
                            .frame(maxWidth: .infinity)
                    }
                    .background(FlintGroundBackground(fadeHeight: 200, glow: 0.10))
                }
            }
            .navigationTitle("Why an app may be blocked")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(FlintBrand.emberText)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            .refreshable { load() }
            .modifier(AppProtectionRefresh(deadline: refreshAt, reload: load))
            .sheet(isPresented: $showEmergencyPass) {
                EmergencyPassSheet(
                    onKeep: { showEmergencyPass = false },
                    onApplied: {
                        showEmergencyPass = false
                        load()
                        onChanged()
                    }
                )
            }
        }
    }

    private func load() {
        let coverage = loadCoverage()
        presentation = BlockedStatusPresentation.from(coverage: coverage)
        refreshAt = coverage.flatMap(AppDetailLoader.refreshDate)
    }
}

/// Pure renderable body for `BlockedStatusSheet` so unit tests can inspect synthetic layouts offscreen.
struct BlockedStatusContent: View {
    static let outerHorizontalMargin: CGFloat = 20
    static let sectionHeadingInset: CGFloat = 4
    static let summaryCardHorizontalPadding: CGFloat = 16

    static var summaryHeadlineFont: Font {
        FlintFont.text(17, weight: .bold, relativeTo: .headline)
    }

    static var accessibleSectionHeadingFont: Font {
        FlintFont.text(13, weight: .semibold, relativeTo: .subheadline)
    }

    let presentation: BlockedStatusPresentation
    let onCheckAgain: () -> Void
    let onOpenRules: () -> Void
    let onEmergencyPass: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            summaryCard

            if presentation.showsEmergencyPass {
                FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                    Text(BlockedStatusPresentation.emergencyPassSubtitle)
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Emergency Pass", action: onEmergencyPass)
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                        .padding(.top, 8)
                        .accessibilityIdentifier("today.blockedStatus.emergencyPass")
                }
            }

            if !presentation.missingDomains.isEmpty || presentation.state == .unavailable || presentation.state == .degraded {
                attentionSection
            }

            if !presentation.rows.isEmpty { activeRulesSection }

            actionsSection
        }
        .padding(.horizontal, Self.outerHorizontalMargin)
        .padding(.top, 12)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summaryCard: some View {
        FlintCard(
            radius: 20,
            padding: EdgeInsets(
                top: 16,
                leading: Self.summaryCardHorizontalPadding,
                bottom: 16,
                trailing: Self.summaryCardHorizontalPadding
            )
        ) {
            BlockedStatusSummaryHeading(
                headline: presentation.headline,
                symbol: summarySymbol,
                isIssue: isIssueState
            )

            Text(presentation.bodyCopy)
                .flintSecondary(14)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

            if let breakEnd = presentation.ordinaryBreakEnd {
                Text("A break is running in Flint. It may cover only some apps. The next break ends at \(AppDetailPresentation.endText(breakEnd)).")
                    .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.emberText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }

            FlintHairline()
                .padding(.vertical, 6)

            Text(presentation.honestyNote)
                .font(FlintFont.text(12, relativeTo: .caption))
                .foregroundStyle(FlintBrand.stone)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("today.blockedStatus.summary")
    }

    private var activeRulesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            BlockedStatusSectionHeading(title: "Rules that may apply")

            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(presentation.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            FlintHairline()
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.name)
                                .flintRowTitle()
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(row.kindLabel) · \(row.tierLabel)")
                                .flintSecondary(13)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(row.timingDetail)
                                .flintSecondary(13)
                                .fixedSize(horizontal: false, vertical: true)
                            if let scope = row.scopeSummary {
                                Text(scope)
                                    .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                                    .foregroundStyle(FlintBrand.stone)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let strictNote = row.noEarlyStopNote {
                                Text(strictNote)
                                    .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                                    .foregroundStyle(FlintBrand.emberText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.accessibilitySummary)
                    }
                }
            }

            if presentation.showsOverlapCallout && !presentation.missingDomains.isEmpty {
                calloutNote(BlockedStatusPresentation.overlapCallout)
            }
            if presentation.showsAllowListCallout {
                calloutNote(BlockedStatusPresentation.allowListCallout)
            }
            if presentation.showsCategoryCallout {
                calloutNote(BlockedStatusPresentation.categoryCallout)
            }
        }
    }

    private var attentionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            BlockedStatusSectionHeading(title: "Needs attention")

            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                if !presentation.missingDomains.isEmpty {
                    ForEach(Array(presentation.missingDomains.enumerated()), id: \.offset) { _, domain in
                        Text("\(domain) unavailable")
                            .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.emberText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button("Check again", action: onCheckAgain)
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                    .padding(.top, 8)
            }
        }
    }

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            BlockedStatusSectionHeading(title: "What you can do next")

            VStack(spacing: 0) {
                NavigationLink {
                    AppsListView()
                } label: {
                    FlintRow(
                        title: "Check a specific app",
                        subtitle: "See which saved rules cover an app or site",
                        chevron: true,
                        minHeight: 54
                    )
                }
                .buttonStyle(.plain)

                Button(action: onOpenRules) {
                    FlintRow(
                        title: "Open Rules",
                        subtitle: "Review schedules, limits and cooldowns",
                        chevron: true,
                        minHeight: 54,
                        showsDivider: presentation.showsCheckAgain && presentation.state != .unavailable && presentation.state != .degraded
                    )
                }
                .buttonStyle(.plain)

                if presentation.showsCheckAgain && presentation.state != .unavailable && presentation.state != .degraded {
                    Button(action: onCheckAgain) {
                        FlintRow(
                            title: "Check again",
                            subtitle: "Reload local Flint rules and status",
                            chevron: false,
                            minHeight: 54,
                            showsDivider: false
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        }
    }

    private func calloutNote(_ text: String) -> some View {
        Text(text)
            .font(FlintFont.text(13, relativeTo: .subheadline))
            .foregroundStyle(FlintBrand.mist)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    private var summarySymbol: String {
        switch presentation.state {
        case .unauthorized, .unavailable, .degraded:
            return "exclamationmark.triangle"
        case .recovery:
            return "shield.slash"
        case .overlapping, .allowListActive, .singleActive, .potentialLimit:
            return "lock.fill"
        case .clear:
            return "checkmark.circle"
        }
    }

    private var isIssueState: Bool {
        switch presentation.state {
        case .unauthorized, .unavailable, .degraded:
            return true
        default:
            return false
        }
    }
}

/// Summary card heading for `BlockedStatusContent`. Keeps a standard `Label` at normal sizes and
/// moves the decorative symbol above a full-width leading headline at accessibility sizes.
struct BlockedStatusSummaryHeading: View {
    static let accessibilitySymbolSpacing: CGFloat = 8

    let headline: String
    let symbol: String
    let isIssue: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var color: Color {
        isIssue ? FlintBrand.emberText : FlintBrand.bone
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Self.accessibilitySymbolSpacing) {
                Image(systemName: symbol)
                    .font(BlockedStatusContent.summaryHeadlineFont)
                    .foregroundStyle(color)
                    .accessibilityHidden(true)

                Text(headline)
                    .font(BlockedStatusContent.summaryHeadlineFont)
                    .foregroundStyle(color)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Label(headline, systemImage: symbol)
                .font(BlockedStatusContent.summaryHeadlineFont)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// Section heading for `BlockedStatusContent`. Keeps the quiet uppercase eyebrow at normal sizes
/// and switches to sentence-case semibold without tracking, leading-aligned and wrapping, at
/// accessibility sizes.
struct BlockedStatusSectionHeading: View {
    let title: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                Text(title)
                    .font(BlockedStatusContent.accessibleSectionHeadingFont)
                    .foregroundStyle(FlintBrand.mist)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Text(title)
                    .flintEyebrow(FlintBrand.mist)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .padding(.horizontal, BlockedStatusContent.sectionHeadingInset)
    }
}
