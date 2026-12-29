import SwiftUI
import FlintCore

/// "How Flint works": what each strictness level does, the Emergency Pass, and what Flint cannot
/// prevent on iPhone. Every sentence must stay true of the shipped code and of ADR-012
/// (docs/architecture/protection-contract.md); when session, pass, Focus or removal behavior
/// changes, update the matching section here in the same PR.
struct HelpView: View {
    static let initialPassStatus: HelpPassStatus = .loading
    static let appLockRecoveryCopy = "On the PIN screen, tap Emergency Pass & recovery. It shows whether a block is running and when it ends, lets you use an available Emergency Pass, and explains how to turn off Flint’s access in Settings — none of it needs your PIN."
    static let websitesDisclosureCopy = "Website blocks use Screen Time. Coverage in browsers other than Safari depends on iOS and the browser. Blocking an app on iOS can also block its matching website in Safari even with no websites added in Web & Safari, and Flint can’t change Apple’s coupling."

    @Environment(\.scenePhase) private var scenePhase
    @State private var pass = HelpView.initialPassStatus
    @State private var refreshToken = UUID()
    @State private var showHardeningChecklist: Bool
    @State private var showTroubleshootingChecklist: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        initialShowHardeningChecklist: Bool = false,
        initialShowTroubleshootingChecklist: Bool = false
    ) {
        _showHardeningChecklist = State(initialValue: initialShowHardeningChecklist)
        _showTroubleshootingChecklist = State(initialValue: initialShowTroubleshootingChecklist)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("How Flint works").flintTitle(28)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                Text("What Flint does on this iPhone, and what it can’t do.")
                    .flintSecondary(15)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)

                HelpSection(title: "Strictness") {
                    HelpParagraph("You choose a strictness level for each focus session. It decides how you can end that session early.")
                    HelpItem(title: "Easy", text: "End the session any time after confirming.")
                    HelpItem(title: "Harder", text: "Ending early starts a wait of 1 minute. Each exception you’ve already taken in this session — a break, a replacement — makes the next wait longer: 5, then 15 minutes. Cancelling a wait doesn’t count. After the wait you confirm in Flint. A Shortcut or turning a Focus off can start the wait but never finishes it.")
                    HelpItem(title: "Hardcore", text: "Can’t be ended early — not in Flint, not by a Shortcut and not by turning a Focus off. It ends at its time or with an Emergency Pass. Starting one asks you to confirm.")
                    HelpParagraph("Harder and Hardcore sessions need a set length; an Easy session can run until you stop it. One session runs at a time: a Focus turning on while another session runs starts nothing, and replacing a Hardcore session needs one at least as strong — the same apps or more, ending no earlier.")
                }

                HelpSection(title: "Emergency Pass") {
                    HelpParagraph("A free Emergency Pass ends active focus sessions of any strictness and pauses personal rules, Sleep and limits for 60 minutes. Counters stay spent. Only rules still naturally active resume. You can resume protection sooner; new sessions require you to resume first. The next pass becomes eligible after seven days of observed elapsed time. A restart ends recovery and can delay that estimate.")
                    HelpStatusLine(pass: pass)
                }

                HelpSection(title: "What Flint can’t prevent") {
                    HelpItem(title: "Turning off Screen Time access",
                             text: "Flint’s Screen Time access can be turned off in Settings. Flint’s blocking stops while it’s off.")
                    HelpItem(title: "Emergency calls",
                             text: "Emergency SOS and emergency calls from the Lock Screen are part of iOS and are expected to stay available. This hasn’t been verified on a device yet. Apps you use for calls can be blocked like any other app, so make sure the ones you rely on stay allowed.")
                    HelpItem(title: "Deleting apps",
                             text: "In You, you can ask Screen Time to restrict deletion of all apps during Hardcore or any timed block. Both options start off. Results vary by iOS version.")
                    HelpItem(title: "Changing the clock",
                             text: "Flint can’t stop the date or time being changed, and may not notice every change while it isn’t running.")
                    HelpItem(title: "Timing",
                             text: "Flint applies a session’s block when it starts. iOS ends it, and starts and ends scheduled rules, even when Flint is closed. That can take a moment.")
                    HelpItem(title: "Websites",
                             text: LocalizedStringKey(Self.websitesDisclosureCopy))
                }

                HelpSection(title: "App lock") {
                    HelpItem(title: "Can’t unlock?",
                             text: LocalizedStringKey(Self.appLockRecoveryCopy))
                }

                HelpSection(title: "Screen Time passcode") {
                    HelpParagraph("iOS has its own Screen Time passcode and Content & Privacy Restrictions in Settings → Screen Time. They’re separate from Flint: Flint can’t set, see or enforce them. Some people ask someone they trust to set the passcode.")

                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                            showHardeningChecklist.toggle()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(HelpHardeningChecklist.toggleTitle)
                                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                                .foregroundStyle(FlintBrand.emberText)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(FlintBrand.emberText)
                                .rotationEffect(.degrees(showHardeningChecklist ? 180 : 0))
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showHardeningChecklist ? "Expanded" : "Collapsed")
                    .accessibilityHint(
                        showHardeningChecklist
                            ? "Hides the iOS Settings checklist."
                            : "Shows optional iOS Screen Time settings you can configure yourself."
                    )
                    .accessibilityIdentifier("help.hardening.toggle")

                    if showHardeningChecklist {
                        FlintHairline()
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(HelpHardeningChecklist.items) { item in
                                HelpItem(
                                    title: LocalizedStringKey(item.title),
                                    text: LocalizedStringKey(item.detail)
                                )
                            }
                        }
                        .accessibilityIdentifier("help.hardening.list")
                    }
                }

                HelpSection(title: "Troubleshooting Screen Time") {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                            showTroubleshootingChecklist.toggle()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(HelpTroubleshootingChecklist.toggleTitle)
                                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                                .foregroundStyle(FlintBrand.emberText)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(FlintBrand.emberText)
                                .rotationEffect(.degrees(showTroubleshootingChecklist ? 180 : 0))
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showTroubleshootingChecklist ? "Expanded" : "Collapsed")
                    .accessibilityHint(
                        showTroubleshootingChecklist
                            ? "Hides Screen Time troubleshooting steps."
                            : "Shows common fixes if Screen Time access or blocking isn’t working."
                    )
                    .accessibilityIdentifier("help.troubleshooting.toggle")

                    if showTroubleshootingChecklist {
                        FlintHairline()
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(HelpTroubleshootingChecklist.items) { item in
                                HelpItem(
                                    title: LocalizedStringKey(item.title),
                                    text: LocalizedStringKey(item.detail)
                                )
                            }
                        }
                        .accessibilityIdentifier("help.troubleshooting.list")
                    }
                }

                FlintPrivacyNote(text: String(localized: "No account. No analytics. Your lists, rules and history stay on this iPhone."),
                                 color: FlintBrand.stone)
                    .padding(.top, 28)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(FlintGroundBackground())
        .flintTabBarInset()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: refreshToken) {
            let request = refreshToken
            await HelpPassStatus.refresh(
                request: request,
                currentRequest: { refreshToken },
                apply: { pass = $0 }
            )
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { refreshToken = UUID() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in
            refreshToken = UUID()
        }
    }
}

/// Projection of the shared ledger authority; this screen never interprets legacy timestamps.
enum HelpPassStatus: Equatable, Sendable {
    case loading
    case available
    case next(Date)
    case adjustedNext(Date)
    case recovery(Date)
    case unknown

    static let loadingMessage = "Checking Emergency Pass status…"

    static func shouldApply(request: UUID, current: UUID, isCancelled: Bool) -> Bool {
        !isCancelled && request == current
    }

    @MainActor
    static func refresh(
        request: UUID,
        currentRequest: @MainActor () -> UUID,
        fetch: @MainActor () async -> HelpPassStatus = { await current() },
        apply: @MainActor (HelpPassStatus) -> Void
    ) async {
        let status = await fetch()
        guard shouldApply(request: request, current: currentRequest(), isCancelled: Task.isCancelled) else {
            return
        }
        apply(status)
    }

    static func current() async -> HelpPassStatus {
        guard let status = try? await FlintEmergencyPassController.displayStatus().get() else { return .unknown }
        if let until = status.recoveryUntil { return .recovery(until) }
        if let next = status.nextAvailableAt { return status.timeUncertain ? .adjustedNext(next) : .next(next) }
        return status.pass.eligibility == .unavailable ? .unknown : .available
    }

    static func status(pass: FlintLedgerState.Pass?, at now: FlintLedgerInstant) -> HelpPassStatus {
        guard let pass else { return .unknown }
        let status = pass.status(at: now, hasActiveCommitment: true)
        if status.isRecovering { return .recovery(now.wall.addingTimeInterval(status.recoveryRemaining)) }
        switch status.eligibility {
        case .available, .nothingToRecover: return .available
        case let .coolingDown(remaining): return .next(now.wall.addingTimeInterval(remaining))
        case .unavailable: return .unknown
        }
    }
}

struct HelpStatusLine: View {
    let pass: HelpPassStatus

    static func dotColor(for pass: HelpPassStatus) -> Color {
        pass == .available ? FlintBrand.emberText : FlintBrand.stone
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(Self.dotColor(for: pass))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            label
                .font(FlintFont.text(14, weight: .medium))
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
    }

    /// Date, time and zone: eligibility is an elapsed-time estimate, so the zone is shown.
    private static let nextPassFormat = Date.FormatStyle.dateTime
        .weekday(.abbreviated).month(.abbreviated).day().hour().minute().timeZone()

    static func adjustedNextAccessibilityLabel(for date: Date) -> String {
        "Next Emergency Pass estimate: \(date.formatted(Self.nextPassFormat)), adjusted after restart or clock change"
    }

    @ViewBuilder private var label: some View {
        switch pass {
        case .loading:
            Text(HelpPassStatus.loadingMessage)
        case .available:
            Text("Emergency Pass available now")
        case .next(let date):
            Text("Next Emergency Pass: \(date, format: Self.nextPassFormat)")
        case .adjustedNext(let date):
            Text("Next Emergency Pass estimate: \(date, format: Self.nextPassFormat) · adjusted after restart or clock change")
                .accessibilityLabel(Self.adjustedNextAccessibilityLabel(for: date))
        case .recovery(let date):
            Text("Recovery until \(date, format: Self.nextPassFormat)")
        case .unknown:
            Text("Emergency Pass status is unavailable right now.")
        }
    }
}

private struct HelpSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).flintEyebrow()
                .accessibilityAddTraits(.isHeader)
            FlintCard(padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                VStack(alignment: .leading, spacing: 14) { content }
            }
        }
        .padding(.top, 28)
    }
}

private struct HelpParagraph: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(FlintFont.text(15))
            .foregroundStyle(FlintBrand.mist)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A titled fact. The title is a heading, so VoiceOver's headings rotor can jump between facts.
private struct HelpItem: View {
    let title: LocalizedStringKey
    let text: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).flintRowTitle()
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(FlintFont.text(14))
                .foregroundStyle(FlintBrand.mist)
                .lineSpacing(2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Optional, strictly factual checklist of iOS-level Screen Time settings that users can
/// configure themselves. Never claims Flint controls, reads, or verifies iOS passcodes.
enum HelpHardeningChecklist {
    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let path: String
        let detail: String
    }

    static let toggleTitle = "Harden iOS Settings (optional)"

    static let items: [Item] = [
        Item(
            id: "screen-time-passcode",
            title: "Trusted Screen Time passcode",
            path: "Settings → Screen Time → Lock Screen Time Settings",
            detail: "In Settings → Screen Time → Lock Screen Time Settings, you can ask someone you trust to set the iOS Screen Time passcode so Screen Time access can’t be turned off casually. Flint never sets, reads, or verifies iOS Screen Time passcodes."
        ),
        Item(
            id: "deleting-apps",
            title: "Deleting Apps",
            path: "Settings → Screen Time → Content & Privacy Restrictions → iTunes & App Store Purchases → Deleting Apps",
            detail: "In Settings → Screen Time → Content & Privacy Restrictions → iTunes & App Store Purchases → Deleting Apps, choosing Don’t Allow restricts deleting any app on your iPhone even outside Flint’s App deletion setting. Results depend on iOS."
        ),
        Item(
            id: "date-time-lock",
            title: "Date & Time lock",
            path: "Settings → Screen Time → Content & Privacy Restrictions → Location Services → System Services → Setting Time Zone",
            detail: "In Settings → Screen Time → Content & Privacy Restrictions → Location Services → System Services → Setting Time Zone, choosing Don’t Allow helps prevent manual clock changes. Travel note: locking Date & Time can freeze automatic time-zone updates while traveling, so you may need to unlock it or expect schedules to stay on your previous time zone."
        ),
    ]
}

/// Deduplicated, plain-language troubleshooting steps for Screen Time permission conflicts,
/// Always Allowed exceptions, and stalled system sheets.
enum HelpTroubleshootingChecklist {
    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let detail: String
    }

    static let toggleTitle = "Troubleshooting Screen Time"

    static let items: [Item] = [
        Item(
            id: "another-screen-time-app",
            title: "Another Screen Time app is active",
            detail: "iOS limits how many apps can control Screen Time at once. Open Settings → Screen Time → Apps with Screen Time Access, turn off any blocker you no longer use, then try again in Flint."
        ),
        Item(
            id: "always-allowed-list",
            title: "iOS “Always Allowed” list",
            detail: "Apps listed in Settings → Screen Time → Always Allowed can stay reachable even when a rule is active. Check that list if an app isn’t being shielded as expected."
        ),
        Item(
            id: "ios-update-or-stalled-prompt",
            title: "After an iOS update or stalled prompt",
            detail: "If Apple’s permission sheet stalls or shields stop responding after an iOS update, restart your iPhone and reopen Flint so it can reconnect to Screen Time."
        ),
    ]
}
