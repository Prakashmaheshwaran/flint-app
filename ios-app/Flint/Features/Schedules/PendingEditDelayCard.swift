import SwiftUI
import UIKit
import FlintCore

/// Inline status card shown on rules (Schedules, Sleep, disabled Limits, Usage Cooldowns)
/// while a Voluntary Edit Delay is counting down, deferred to an active occurrence, ready for
/// host delete, or delete-vetoed. Strictly read-only inside view body (no writes on render).
struct PendingEditDelayCard: View {
    let ruleName: String
    let pending: FlintPendingEditDelay
    var activeOccurrenceEnd: Date? = nil
    var onCommitDelete: (() -> Void)? = nil
    let onCancel: () -> Bool

    @State private var now = Date()
    @State private var cancelError: String?

    private var remainingSeconds: TimeInterval {
        let _ = now
        return pending.anchor.remaining(at: FlintLedgerInstant(clock: .system))
    }

    private var headlineText: String {
        switch pending.status {
        case .readyForHostDelete:
            return "Ready to delete “\(ruleName)”"
        case .deleteVetoed:
            return "Deletion paused"
        case .deferredToActiveOccurrence:
            return "Waiting for active block"
        case .countingDown:
            if pending.isCorrupt || !pending.isValid {
                return "\(pending.actionNoun) waiting for verification"
            }
            return "\(pending.actionNoun) ready in \(FlintEditDelayFormatting.displayRemaining(remainingSeconds))"
        }
    }

    static func overlapText(
        activeOccurrenceEnd: Date?,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        guard let end = activeOccurrenceEnd else {
            return "Waiting for active block to end."
        }
        let formatted = FlintEndTimeFormatting.atDisplay(
            end,
            relativeTo: referenceDate,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
        return "Waiting for active block to end \(formatted)."
    }

    static func accessibilitySummary(
        ruleName: String,
        pending: FlintPendingEditDelay,
        remainingSeconds: TimeInterval,
        activeOccurrenceEnd: Date? = nil,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        var parts = ["Edit Delay active."]
        switch pending.status {
        case .readyForHostDelete:
            parts.append("Ready to delete \(ruleName).")
        case .deleteVetoed:
            parts.append("Deletion is paused while another active block is running.")
        case .deferredToActiveOccurrence:
            if let end = activeOccurrenceEnd {
                let spokenEnd = FlintEndTimeFormatting.atSpoken(
                    end,
                    relativeTo: referenceDate,
                    calendar: calendar,
                    timeZone: timeZone,
                    locale: locale
                )
                parts.append("Waiting for active block to end \(spokenEnd).")
            } else {
                parts.append("Waiting for active block to end.")
            }
        case .countingDown:
            if pending.isCorrupt || !pending.isValid {
                parts.append("\(pending.actionNoun) waiting for verification.")
            } else {
                let spoken = FlintEditDelayFormatting.spokenRemaining(remainingSeconds)
                parts.append("\(pending.actionNoun) ready in \(spoken).")
            }
        }
        if pending.anchor.reanchoredAfterReboot {
            parts.append("Your phone restarted, so the timer resumed from the last verified check.")
        }
        return parts.joined(separator: " ")
    }

    private var accessibilitySummary: String {
        Self.accessibilitySummary(
            ruleName: ruleName,
            pending: pending,
            remainingSeconds: remainingSeconds,
            activeOccurrenceEnd: activeOccurrenceEnd,
            referenceDate: now
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("EDIT DELAY ACTIVE")
                    .flintEyebrow(pending.action == .delete ? FlintBrand.danger : FlintBrand.emberText)
                    .fixedSize(horizontal: false, vertical: true)

                Text(headlineText)
                    .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                    .monospacedDigit()
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("editDelay.pending.headline")

                if pending.status == .deferredToActiveOccurrence {
                    Text(Self.overlapText(activeOccurrenceEnd: activeOccurrenceEnd, referenceDate: now))
                        .flintSecondary(12)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("editDelay.pending.overlap")
                }

                if pending.status == .deleteVetoed {
                    Text("Deletion is paused while another active block is running.")
                        .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("editDelay.pending.vetoed")
                }

                if pending.anchor.reanchoredAfterReboot {
                    Text("Your phone restarted, so the timer resumed from the last verified check.")
                        .flintSecondary(12)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("editDelay.pending.reboot")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary)
            .accessibilityIdentifier("editDelay.pending.summary")

            let cancelButton = Button("Cancel pending change") {
                cancelError = nil
                if onCancel() {
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: "Pending change for \(ruleName) cancelled."
                    )
                } else {
                    let message = "Couldn’t cancel the pending change right now. Try again."
                    cancelError = message
                    UIAccessibility.post(notification: .announcement, argument: message)
                }
            }
            .buttonStyle(GhostButtonStyle(height: 44))
            .accessibilityIdentifier("editDelay.pending.cancel")

            if pending.status == .readyForHostDelete, let onCommitDelete {
                let deleteButton = Button("Delete now") {
                    onCommitDelete()
                }
                .buttonStyle(GhostButtonStyle(tint: FlintBrand.danger, height: 44))
                .accessibilityIdentifier("editDelay.pending.deleteNow")
                .accessibilityHint("Permanently deletes \(ruleName) now that Edit Delay has finished.")

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        deleteButton
                        cancelButton
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        deleteButton
                        cancelButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                cancelButton
            }

            if let cancelError {
                Text(cancelError)
                    .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("editDelay.pending.cancelError")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(FlintBrand.bone(0.04)))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(pending.action == .delete ? FlintBrand.danger.opacity(0.45) : FlintBrand.border)
        )
        .accessibilityIdentifier("editDelay.pending.card")
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { tick in
            now = tick
        }
    }
}
