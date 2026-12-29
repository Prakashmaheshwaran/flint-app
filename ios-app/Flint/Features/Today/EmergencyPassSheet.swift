import SwiftUI
import UIKit
import FlintCore

enum EmergencyPassSheetLayout {
    static func maxSheetHeight(forViewportHeight viewportHeight: CGFloat) -> CGFloat {
        min(680, max(0, viewportHeight * 0.88))
    }

    static func holdButtonCornerRadius(accessibilitySize: Bool) -> CGFloat {
        accessibilitySize ? 18 : 26
    }

    static func passTileValueLineLimit(accessibilitySize: Bool) -> Int {
        accessibilitySize ? 2 : 1
    }

    static func passTileValueMinimumScaleFactor(accessibilitySize: Bool) -> CGFloat {
        accessibilitySize ? 1.0 : 0.6
    }

    static func doneButtonAccessibilityLabel(isRecovering: Bool, redacted: Bool) -> String {
        (isRecovering || redacted) ? "Done" : "Keep focusing"
    }

    static func holdButtonTitle(holding: Bool, reduceMotion: Bool) -> String {
        (holding && reduceMotion) ? "Keep holding for 2 seconds…" : "Hold for 2 seconds to use pass"
    }

    static func holdFillProgress(pressing: Bool, reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 0 : (pressing ? 1 : 0)
    }

    static func holdSteadyTintOpacity(holding: Bool, reduceMotion: Bool) -> Double {
        (holding && reduceMotion) ? 0.14 : 0
    }

    static func successAnnouncement(isRecovering: Bool, needsApplication: Bool = false) -> String {
        if isRecovering {
            return needsApplication
                ? "Emergency Pass saved. Flint still needs to finish applying recovery; some restrictions may remain."
                : "Emergency Pass active. Protection paused for recovery."
        }
        return needsApplication
            ? "Emergency Pass saved. Finish its remaining work before starting new protection."
            : "Protection updated."
    }
}

/// One explicit confirmation surface for Sessions, Settings and PIN-independent recovery.
/// States scope, availability, and consequence before confirmation while preserving cancel and dismissal.
struct EmergencyPassSheet: View {
    let onKeep: () -> Void
    let onApplied: () -> Void
    var redacted = false
    @State private var status: FlintEmergencyPassStatus?
    @State private var passPreview: FlintPassPreview?
    @State private var scope: FlintPassScope?
    @State private var resumingScope: FlintPassScope?
    @State private var error: String?
    @State private var operationID = UUID().uuidString
    @State private var fill: CGFloat = 0
    @State private var accessibleConfirmation = false
    @State private var disableConfirmation = false
    @State private var applying = false
    @State private var holding = false
    @State private var heldPreview: FlintPassPreview?
    @State private var accessiblePreview: FlintPassPreview?
    @State private var disablingScope: FlintPassScope?
    @State private var refreshID = UUID()
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let controller = FlintEmergencyPassController()

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.5).ignoresSafeArea().onTapGesture(perform: onKeep)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        FlintSheetGrabber()
                        HStack {
                            Spacer()
                            let doneLabel = EmergencyPassSheetLayout.doneButtonAccessibilityLabel(
                                isRecovering: status?.pass.isRecovering == true,
                                redacted: redacted
                            )
                            Button("Done", action: onKeep).buttonStyle(GhostButtonStyle(height: 44))
                                .accessibilityLabel(doneLabel)
                                .accessibilityInputLabels(
                                    doneLabel == "Done" ? [Text("Done")] : [Text("Done"), Text("Keep focusing")]
                                )
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(FlintBrand.ember.opacity(0.14))
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(FlintBrand.emberText.opacity(0.5))
                                Image(systemName: "key.viewfinder")
                                    .font(.system(size: 24, weight: .medium))
                                    .foregroundStyle(FlintBrand.emberText)
                            }
                            .frame(width: 56, height: 56)
                            .accessibilityHidden(true)
                            Text(status?.pass.isRecovering == true ? "Recovery" : "Use your Emergency Pass?")
                                .flintTitle(26)
                                .padding(.top, 16)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            Text("One pass per rolling 7 days after use. Global recovery pauses active protection for up to 60 minutes; you can resume sooner.")
                                .flintSecondary(15)
                                .lineSpacing(3)
                                .padding(.top, 8)
                                .fixedSize(horizontal: false, vertical: true)
                            passTiles
                                .padding(.top, 16)
                        }
                        if status?.timeUncertain == true {
                            Text("Times are estimates adjusted after a restart or clock change. The pass stays spent.")
                                .flintSecondary(13)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if status?.pass.isRecovering == true {
                            recovery
                        } else if let passPreview {
                            confirmation(passPreview)
                        } else if let error {
                            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                                Text(error).flintSecondary(14).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if let error, passPreview != nil || status?.pass.isRecovering == true {
                            Text(error).font(FlintFont.text(14)).foregroundStyle(FlintBrand.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if status?.needsApplication == true, status?.pass.isRecovering != true {
                            Text("The pass was saved. Finish its remaining work before starting new protection.")
                                .flintSecondary(14)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Finish saved recovery") { apply(controller.reconcile()) }.buttonStyle(QuietButtonStyle())
                        }
                        Button("Refresh status", action: refresh).buttonStyle(QuietButtonStyle())
                        FlintPrivacyNote(text: "Your rules and counters stay on this iPhone.", color: FlintBrand.stone)
                    }
                    .padding(20)
                }
                .frame(maxHeight: EmergencyPassSheetLayout.maxSheetHeight(forViewportHeight: geo.size.height))
                .background(UnevenTop(radius: 28).fill(FlintBrand.sheet).ignoresSafeArea(edges: .bottom))
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
        }
        .onAppear(perform: refresh)
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in refresh() }
        .confirmationDialog("Use this Emergency Pass?", isPresented: $accessibleConfirmation, titleVisibility: .visible) {
            Button("Use pass for 60-minute recovery") {
                if let accepted = accessiblePreview { redeem(accepted) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(confirmationText) }
        .confirmationDialog("End/disable these commitments?", isPresented: $disableConfirmation, titleVisibility: .visible) {
            Button("Disable listed commitments", role: .destructive, action: disable)
            Button("Keep commitments", role: .cancel) {}
        } message: {
            Text(EmergencyPassDisclosure.disableConfirmationMessage(scope: disablingScope, redacted: redacted))
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { onKeep() }
    }

    private var passTiles: some View {
        let tiles = EmergencyPassSheetTiles(status: status)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            passTile(value: tiles.countValue, label: tiles.countLabel, ember: tiles.isHighlighted)
            passTile(value: tiles.nextPassValue, label: "next pass", ember: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tiles.accessibilitySummary)
    }

    private func passTile(value: String, label: String, ember: Bool) -> some View {
        EmergencyPassTileView(value: value, label: label, ember: ember)
    }

    private func confirmation(_ preview: FlintPassPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                Text("End these sessions now").flintEyebrow()
                if preview.scope.sessions.isEmpty {
                    Text("No transient session")
                        .flintSecondary(14)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(preview.scope.sessions) { session in
                    Text(EmergencyPassDisclosure.session(session, redacted: redacted))
                        .flintSecondary(15)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(EmergencyPassDisclosure.spokenSession(session, redacted: redacted))
                }

                FlintHairline().padding(.vertical, 6)

                Text("Suspend these active commitments").flintEyebrow()
                commitmentList(preview.scope.rules)

                FlintHairline().padding(.vertical, 6)

                Text("All personal protection pauses, including rules starting during recovery. Safari child restrictions and eligible removal guards release. Pending waits and access grants cancel; counters stay spent.")
                    .flintSecondary(13)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Resume estimate: \(FlintEmergencyPassStatus.dateText(preview.resumeAt))")
                    .font(FlintFont.text(13, weight: .semibold))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                Text("Next pass estimate: \(FlintEmergencyPassStatus.dateText(preview.nextPassAt))")
                    .flintSecondary(13)
                    .fixedSize(horizontal: false, vertical: true)
            }
            holdButton(preview)
            Button("Use pass with confirmation…") {
                accessiblePreview = preview
                accessibleConfirmation = true
            }
                .buttonStyle(QuietButtonStyle())
                .accessibilityHint("Reviews the affected commitments, resume time and next eligibility before the final confirmation.")
            Button("Keep protection", action: onKeep).buttonStyle(BoneButtonStyle())
        }
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 14) {
            if status?.needsApplication == true {
                Text("Recovery is saved. Flint still needs to finish applying it; some restrictions may remain until that succeeds.")
                    .flintSecondary(14)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let ended = status?.recovery?.scope.sessions, !ended.isEmpty {
                Text("Ended: \(ended.map { EmergencyPassDisclosure.session($0, redacted: redacted) }.joined(separator: ", "))")
                    .flintSecondary(14)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Ended: \(ended.map { EmergencyPassDisclosure.spokenSession($0, redacted: redacted) }.joined(separator: ", "))")
            }
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                Text("Active commitments suspended now").flintEyebrow()
                if let scope { commitmentList(scope.rules) }
                else {
                    Text("The current commitment list is unavailable. Refresh status.")
                        .flintSecondary(14)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FlintHairline().padding(.vertical, 6)
                Text("Expected at the recovery end").flintEyebrow()
                if let resumingScope { commitmentList(resumingScope.rules) }
                else {
                    Text("Flint couldn't read the complete resume list. Refresh status.")
                        .flintSecondary(14)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Rules keep their original ends. An occurrence ending during recovery will not replay. New sessions require you to resume first.")
                    .flintSecondary(13)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            Button("Resume protection now") { apply(controller.resumeNow()) }
                .buttonStyle(BoneButtonStyle())
            if !(scope?.rules.isEmpty ?? true) {
                Button("End/disable these commitments") {
                    disablingScope = scope
                    disableConfirmation = true
                }
                    .buttonStyle(QuietButtonStyle(color: FlintBrand.danger))
            }
            Button("Retry recovery application") { apply(controller.reconcile()) }
                .buttonStyle(QuietButtonStyle())
        }
    }

    private func commitmentList(_ rules: [FlintPassCommitment]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if rules.isEmpty {
                Text("No active rule occurrence")
                    .flintSecondary(14)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rules) { rule in
                Text(EmergencyPassDisclosure.rule(rule, redacted: redacted))
                    .flintSecondary(14)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(EmergencyPassDisclosure.spokenRule(rule, redacted: redacted))
            }
        }
    }

    private func holdButton(_ preview: FlintPassPreview) -> some View {
        let shape = RoundedRectangle(
            cornerRadius: EmergencyPassSheetLayout.holdButtonCornerRadius(accessibilitySize: typeSize.isAccessibilitySize),
            style: .continuous
        )
        return Text(EmergencyPassSheetLayout.holdButtonTitle(holding: holding, reduceMotion: reduceMotion))
            .font(FlintFont.text(15, weight: .semibold))
            .foregroundStyle(FlintBrand.bone)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(alignment: .leading) {
                GeometryReader { geometry in
                    if reduceMotion {
                        Rectangle()
                            .fill(FlintBrand.ember.opacity(
                                EmergencyPassSheetLayout.holdSteadyTintOpacity(holding: holding, reduceMotion: true)
                            ))
                    } else {
                        Rectangle()
                            .fill(FlintBrand.ember.opacity(0.24))
                            .frame(width: geometry.size.width * fill)
                    }
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(FlintBrand.emberText.opacity(0.75)))
            .contentShape(shape)
            .onLongPressGesture(minimumDuration: 2, pressing: { pressing in
                holding = pressing
                if pressing { heldPreview = preview }
                if reduceMotion {
                    fill = EmergencyPassSheetLayout.holdFillProgress(pressing: pressing, reduceMotion: true)
                } else {
                    withAnimation(pressing ? .linear(duration: 2) : .easeOut(duration: 0.2)) {
                        fill = EmergencyPassSheetLayout.holdFillProgress(pressing: pressing, reduceMotion: false)
                    }
                }
            }, perform: {
                if let accepted = heldPreview { redeem(accepted) }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Use Emergency Pass")
            .accessibilityHint("Hold for two seconds, or activate to review and confirm.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                accessiblePreview = preview
                accessibleConfirmation = true
            }
            .disabled(applying)
    }

    private var confirmationText: String {
        EmergencyPassDisclosure.accessibleConfirmationMessage(preview: accessiblePreview, redacted: redacted)
    }

    private func redeem(_ preview: FlintPassPreview) {
        guard !applying else { return }
        holding = false
        accessibleConfirmation = false
        fill = 0
        applying = true
        apply(controller.use(previewRevision: preview.revision, operationID: operationID))
        applying = false
    }

    private func disable() {
        guard let scope = disablingScope else { return }
        disableConfirmation = false
        apply(controller.disableCommitments(previewRevision: scope.revision, ruleIDs: Set(scope.rules.map(\.id))))
    }

    private func apply(_ result: Result<FlintEmergencyPassStatus, FlintEmergencyPassError>) {
        switch result {
        case let .success(value):
            status = value; error = nil
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
            UIAccessibility.post(
                notification: .announcement,
                argument: EmergencyPassSheetLayout.successAnnouncement(
                    isRecovering: value.pass.isRecovering,
                    needsApplication: value.needsApplication
                )
            )
            refresh()
            onApplied()
        case let .failure(failure):
            refresh()
            error = failure.localizedDescription
            UIAccessibility.post(notification: .announcement, argument: failure.localizedDescription)
        }
    }

    private func refresh() {
        guard !accessibleConfirmation, !disableConfirmation, !holding else { return }
        let request = UUID(); refreshID = request
        Task {
            let update = await Task.detached(priority: .utility) {
                let reader = FlintEmergencyPassController()
                return (reader.status(), reader.currentScope(), reader.resumingScope(), reader.preview())
            }.value
            guard refreshID == request, !accessibleConfirmation, !disableConfirmation, !holding else { return }
            status = try? update.0.get()
            if status?.recovery?.operationID == operationID { operationID = UUID().uuidString }
            scope = try? update.1.get()
            resumingScope = try? update.2.get()
            switch update.3 {
            case let .success(value): passPreview = value; error = nil
            case let .failure(failure):
                passPreview = nil
                if status?.pass.isRecovering != true { error = failure.localizedDescription }
            }
        }
    }
}

/// Individual summary tile in `EmergencyPassSheet`. Wraps up to 2 lines at accessibility sizes
/// instead of shrinking toward 60% on 375pt AX5 layouts.
struct EmergencyPassTileView: View {
    let value: String
    let label: String
    let ember: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isAccessibility = typeSize.isAccessibilitySize
        VStack(spacing: 3) {
            Text(value)
                .font(FlintFont.display(22, relativeTo: .title2))
                .foregroundStyle(ember ? FlintBrand.emberText : FlintBrand.bone)
                .multilineTextAlignment(.center)
                .lineLimit(EmergencyPassSheetLayout.passTileValueLineLimit(accessibilitySize: isAccessibility))
                .minimumScaleFactor(EmergencyPassSheetLayout.passTileValueMinimumScaleFactor(accessibilitySize: isAccessibility))
                .fixedSize(horizontal: false, vertical: isAccessibility)
            Text(label)
                .font(FlintFont.text(12))
                .foregroundStyle(FlintBrand.mist)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(ember ? FlintBrand.ember.opacity(0.10) : FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(ember ? FlintBrand.emberText.opacity(0.45) : FlintBrand.border))
    }
}

/// Pure summary tiles for `EmergencyPassSheet`. Uses `hasAvailablePass` so an unspent pass
/// with no active rules (`.nothingToRecover`) still reports 1 pass left / Ready instead of 0 / —.
struct EmergencyPassSheetTiles: Equatable {
    let countValue: String
    let countLabel: String
    let isHighlighted: Bool
    let nextPassValue: String

    init(status: FlintEmergencyPassStatus?) {
        let ready = status?.hasAvailablePass == true
        countValue = ready ? "1" : "0"
        countLabel = ready ? "pass left this week" : "passes left this week"
        isHighlighted = ready
        if let date = status?.nextAvailableAt {
            nextPassValue = date.formatted(.dateTime.month(.abbreviated).day())
        } else {
            nextPassValue = ready ? "Ready" : "—"
        }
    }

    var accessibilitySummary: String {
        let spokenNext = nextPassValue == "—" ? "unavailable" : nextPassValue
        return "\(countValue) \(countLabel). Next pass \(spokenNext)."
    }
}

/// Shared by visible rows and accessible/disable confirmations so the PIN route cannot leak
/// a name through a secondary dialog or VoiceOver label.
enum EmergencyPassDisclosure {
    private static let clockShiftTolerance: TimeInterval = 5

    static func session(_ session: FlintActiveSession, redacted: Bool, clock: FlintClock = .system) -> String {
        formatSession(session, redacted: redacted, clock: clock, separator: " · ")
    }

    static func spokenSession(_ session: FlintActiveSession, redacted: Bool, clock: FlintClock = .system) -> String {
        formatSession(session, redacted: redacted, clock: clock, separator: ", ")
    }

    static func rule(_ rule: FlintPassCommitment, redacted: Bool, clock: FlintClock = .system) -> String {
        let parts = ruleParts(rule, redacted: redacted, clock: clock)
        return "\(parts.label) · \(parts.detail)"
    }

    static func spokenRule(_ rule: FlintPassCommitment, redacted: Bool, clock: FlintClock = .system) -> String {
        let parts = ruleParts(rule, redacted: redacted, clock: clock)
        return "\(parts.label), \(parts.detail)"
    }

    static func accessibleConfirmationMessage(
        preview: FlintPassPreview?,
        redacted: Bool,
        clock: FlintClock = .system
    ) -> String {
        guard let preview else { return "Refresh the recovery scope first." }
        let lines = preview.scope.sessions.map { spokenSession($0, redacted: redacted, clock: clock) }
            + preview.scope.rules.map { spokenRule($0, redacted: redacted, clock: clock) }
        return lines.joined(separator: "\n")
            + "\nResume estimate: \(FlintEmergencyPassStatus.dateText(preview.resumeAt))"
            + "\nNext pass estimate: \(FlintEmergencyPassStatus.dateText(preview.nextPassAt))"
    }

    static func disableConfirmationMessage(
        scope: FlintPassScope?,
        redacted: Bool,
        clock: FlintClock = .system
    ) -> String {
        let lines = scope?.rules.map { spokenRule($0, redacted: redacted, clock: clock) }.joined(separator: "\n") ?? ""
        return lines + "\nThese templates will be disabled. Usage counters are kept."
    }

    private static func formatSession(
        _ session: FlintActiveSession,
        redacted: Bool,
        clock: FlintClock,
        separator: String
    ) -> String {
        guard redacted else { return session.name }
        let end = session.stableLogicalEnd(clock: clock).map { FlintEmergencyPassStatus.dateText($0) } ?? "until ended"
        return "\(session.breakLevel.rawValue.capitalized)\(separator)\(end)"
    }

    private static func ruleParts(
        _ rule: FlintPassCommitment,
        redacted: Bool,
        clock: FlintClock
    ) -> (label: String, detail: String) {
        let label = redacted ? (rule.tier?.rawValue.capitalized ?? "Protection") : rule.name
        guard let checkpoint = rule.trustedRuleTime,
              checkpoint.wall.timeIntervalSinceReferenceDate.isFinite,
              checkpoint.monotonic.isFinite, checkpoint.monotonic >= 0,
              let boot = checkpoint.bootID, !boot.isEmpty,
              rule.naturalStart <= checkpoint.wall, checkpoint.wall < rule.naturalEnd,
              let currentBoot = clock.bootSessionID(), currentBoot == boot else {
            return (label, "ends \(FlintEmergencyPassStatus.dateText(rule.naturalEnd))")
        }
        let nowWall = clock.now()
        let nowMono = clock.monotonic()
        guard nowWall.timeIntervalSinceReferenceDate.isFinite,
              nowMono.isFinite, nowMono >= checkpoint.monotonic else {
            return (label, "ends \(FlintEmergencyPassStatus.dateText(rule.naturalEnd))")
        }
        let ruleNow = checkpoint.wall.addingTimeInterval(nowMono - checkpoint.monotonic)
        let wallSkew = abs(nowWall.timeIntervalSince(ruleNow))
        guard wallSkew > clockShiftTolerance else {
            return (label, "ends \(FlintEmergencyPassStatus.dateText(rule.naturalEnd))")
        }
        let remaining = rule.naturalEnd.timeIntervalSince(ruleNow)
        guard remaining > 0 else {
            return (label, "end time passed (refresh to confirm)")
        }
        let adjustedEnd = nowWall.addingTimeInterval(remaining)
        return (label, "ends about \(FlintEmergencyPassStatus.dateText(adjustedEnd))")
    }
}
