import SwiftUI
import FlintCore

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
    enum Unit { case minutes, opens }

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
    }

    private var label: some View {
        Text(title)
            .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
            .foregroundStyle(FlintBrand.bone)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }

    private var count: some View {
        Text(display)
            .font(FlintFont.display(18, relativeTo: .headline))
            .foregroundStyle(FlintBrand.emberText)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }

    private var stepper: some View {
        Stepper(title, value: $value, in: range)
            .labelsHidden()
            .fixedSize()
            .frame(minHeight: 44)
            .accessibilityLabel(title)
            .accessibilityValue(spoken)
    }
}
