import SwiftUI
import FlintCore

struct CooldownCycle: Hashable {
    var usage: Int
    var block: Int

    static let quickChoices = [Self(usage: 5, block: 25), Self(usage: 10, block: 15)]
    static let usageRange = FlintUsageCooldownRule.minUsageMinutes...FlintUsageCooldownRule.maxUsageMinutes
    static let blockRange = FlintUsageCooldownRule.minCooldownMinutes...FlintUsageCooldownRule.maxCooldownMinutes
    var valid: Bool { Self.usageRange.contains(usage) && Self.blockRange.contains(block) }

    var spoken: String {
        let first = usage == 1 ? "1 minute" : "\(usage) minutes"
        let second = block == 1 ? "1 minute" : "\(block) minutes"
        return "Use for \(first), then block for \(second)"
    }
}

struct CooldownChoices: View {
    @Binding var cycle: CooldownCycle
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var isEnabled

    static func accessibilityHint(isEnabled: Bool) -> String {
        isEnabled ? "Sets both values in this draft." : "Locked while this rule can’t be edited."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick choices")
                .flintSection()
                .accessibilityAddTraits(.isHeader)
            let layout = typeSize >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach(CooldownCycle.quickChoices, id: \.self) { option in
                    choice(option)
                }
            }
        }
    }

    private func choice(_ option: CooldownCycle) -> some View {
        let selected = cycle == option
        return Button {
            cycle = option
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(option.usage) min use")
                        .font(FlintFont.text(16, weight: .bold, relativeTo: .headline))
                        .foregroundStyle(isEnabled ? FlintBrand.bone : FlintBrand.mist)
                    Text("\(option.block) min block")
                        .font(FlintFont.text(14, weight: .medium, relativeTo: .subheadline))
                        .foregroundStyle(isEnabled ? (selected ? FlintBrand.emberText : FlintBrand.mist) : FlintBrand.stone)
                }
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isEnabled ? (selected ? FlintBrand.emberText : FlintBrand.mist) : FlintBrand.stone)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(selected ? FlintBrand.ember.opacity(0.10) : FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(isEnabled && selected ? FlintBrand.emberText : FlintBrand.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.spoken)
        .accessibilityHint(Self.accessibilityHint(isEnabled: isEnabled))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
