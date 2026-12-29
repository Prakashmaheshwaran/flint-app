import SwiftUI
import FlintCore

/// Pure copy and identifiers for Apple `FamilyActivityPicker` search-freeze guidance (Wave 6 #3).
enum FlintPickerGuidance {
    static let freezeTipText =
        "If Apple’s picker freezes while searching, close and reopen it or browse categories."
    static let freezeTipIdentifier = "picker.freezeTip"
}

/// Pure copy, identifiers, and non-blocking visibility predicate for Allow-List essentials guidance
/// (Wave 6 #3). Inspects only `applicationTokens.count`, never app names or bundle IDs.
enum FlintAllowListGuidance {
    static let essentialsGuardrailText =
        "Double-check that essentials like Phone or Messages are selected — everything else is blocked."
    static let essentialsGuardrailIdentifier = "allowList.essentialsGuardrail"

    /// Shown strictly for 1–2 allowed apps so empty drafts (`0`) rely on existing validation errors
    /// and larger allow lists (`3+`) stay uncluttered.
    static func showsEssentialsGuardrail(allowListMode: Bool, allowedAppCount: Int) -> Bool {
        allowListMode && (1...2).contains(allowedAppCount)
    }
}

/// Calm inline caption placed outside `FamilyActivityPicker` trigger buttons so VoiceOver reads
/// the button concisely and reads the freeze tip as the next element.
struct PickerFreezeTip: View {
    var body: some View {
        Text(FlintPickerGuidance.freezeTipText)
            .flintSecondary(12)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(FlintPickerGuidance.freezeTipIdentifier)
    }
}

/// Non-blocking inline reminder shown when an Allow List selects only 1–2 apps.
/// Uses `FlintBrand.emberText` (zero raw `FlintBrand.ember` foregrounds) and never blocks Start/Save.
struct AllowListEssentialsGuardrail: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .font(FlintFont.text(13, weight: .medium, relativeTo: .footnote))
                .foregroundStyle(FlintBrand.emberText)
                .accessibilityHidden(true)
            Text(FlintAllowListGuidance.essentialsGuardrailText)
                .font(FlintFont.text(12, weight: .medium, relativeTo: .footnote))
                .foregroundStyle(FlintBrand.bone)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(FlintBrand.card))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(FlintBrand.emberText.opacity(0.35))
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(FlintAllowListGuidance.essentialsGuardrailIdentifier)
    }
}
