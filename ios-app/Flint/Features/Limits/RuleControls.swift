import SwiftUI
import FlintCore

enum RuleResetDescription {
    static func message(timeZoneID: String?, current: TimeZone = .current) -> String {
        let id = timeZoneID ?? current.identifier
        guard let zone = TimeZone(identifier: id) else { return "Check this rule’s time zone before relying on its reset." }
        let name = (zone.identifier.split(separator: "/").last.map(String.init) ?? zone.identifier)
            .replacingOccurrences(of: "_", with: " ")
        return "Resets at midnight in \(name) time. Other blocks can still apply."
    }
}

struct DailyBudgetPreview: View {
    let minutes: Int
    let timeZoneID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if minutes == 0 {
                Text("Blocked all day").flintSection()
            } else {
                Text("\(TodayView.duration(minutes: minutes)) a day across this list")
                    .flintSection()
                    .accessibilityLabel("\(minutes) \(minutes == 1 ? "minute" : "minutes") a day across this list")
            }
            Text(RuleResetDescription.message(timeZoneID: timeZoneID)).flintSecondary(14)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// Give the heading the full available width when its add button needs a separate row.
struct RuleListHeader: View {
    let title: String
    let addLabel: String
    let isAvailable: Bool
    let add: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 12) {
                    heading.fixedSize()
                    Spacer(minLength: 0)
                    if isAvailable {
                        Button(action: add) {
                            Image(systemName: "plus").font(.system(size: 18, weight: .bold))
                        }
                        .buttonStyle(CircleIconButtonStyle(size: 44, ember: true))
                        .accessibilityLabel(addLabel)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                if isAvailable {
                    Button(action: add) { Label("Add", systemImage: "plus") }
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText))
                        .accessibilityLabel(addLabel)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 4)
    }

    private var heading: some View {
        Text(title)
            .flintTitle(30)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Keep the native adjustable action and give the value and control room at larger text sizes.
struct RuleCountControl: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit: Unit = .minutes
    var step = 1
    var disabledHint: String = "Locked while this rule can’t be edited."
    enum Unit { case minutes, opens }
    @State private var editing: RuleNumberDraft?
    @Environment(\.isEnabled) private var isEnabled

    static func disabledAccessibilityHint(isEnabled: Bool, disabledHint: String) -> String {
        isEnabled ? "" : disabledHint
    }

    private var draft: RuleNumberDraft { .init(original: value, range: range, step: step) }

    var display: String {
        switch unit {
        case .minutes: return "\(value) min"
        case .opens: return value == 1 ? "1 open" : "\(value) opens"
        }
    }

    var spoken: String {
        unit == .minutes ? (value == 1 ? "1 minute" : "\(value) minutes") : display
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                label.fixedSize()
                Spacer(minLength: 0)
                count.fixedSize()
                stepper
            }
            VStack(alignment: .leading, spacing: 6) {
                label
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { count.fixedSize(); Spacer(minLength: 0); stepper }
                    VStack(alignment: .leading, spacing: 6) { count; stepper }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $editing) { snapshot in
            RuleNumberEntry(draft: snapshot, title: title, unit: unit, editable: isEnabled, value: $value)
        }
    }

    private var label: some View {
        Text(title)
            .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
            .foregroundStyle(isEnabled ? FlintBrand.bone : FlintBrand.mist)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var count: some View {
        if isEnabled {
            RuleValueButton(title: title, display: display, spoken: spoken) { editing = draft }
        } else {
            Text(display)
                .font(FlintFont.display(18, relativeTo: .headline))
                .monospacedDigit()
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(minWidth: 44, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(FlintBrand.bone(0.06)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(spoken)
                .accessibilityHint(Self.disabledAccessibilityHint(isEnabled: isEnabled, disabledHint: disabledHint))
        }
    }

    @ViewBuilder private var stepper: some View {
        // Older rules can have values outside the current editor's range. Show their
        // exact value until the owner explicitly picks a replacement.
        if draft.accepts(value) {
            Stepper(title, value: $value, in: range, step: step)
                .labelsHidden()
                .fixedSize()
                .frame(minHeight: 44)
                .accessibilityLabel(title)
                .accessibilityValue(spoken)
                .accessibilityHidden(!isEnabled)
        }
    }
}
