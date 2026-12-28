import SwiftUI
import FlintCore

/// Editing a number is separate from updating the parent draft or saving a rule.
struct RuleNumberDraft: Identifiable, Equatable {
    let id = UUID()
    let original: Int
    let range: ClosedRange<Int>
    let step: Int

    func accepts(_ value: Int) -> Bool {
        step > 0 && range.lowerBound >= 0 && range.contains(value) && (value - range.lowerBound).isMultiple(of: step)
    }

    /// The number pad may use local decimal digits. Never strip signs or separators
    /// out of pasted text as that could silently turn “-5” into 5 or “1.5” into 15.
    func parse(_ text: String) -> Int? {
        guard text.utf8.prefix(81).count <= 80 else { return nil }
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty else { return nil }
        var number = 0
        for character in digits {
            guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first,
                  CharacterSet.decimalDigits.contains(scalar), let digit = character.wholeNumberValue,
                  number <= (Int.max - digit) / 10 else { return nil }
            number = number * 10 + digit
        }
        return accepts(number) ? number : nil
    }

    func applying(_ text: String, current: Int, enabled: Bool) -> Int? {
        guard enabled, original == current else { return nil }
        return parse(text)
    }
}

enum RuleNumberEntryCopy {
    static func unitLabel(for unit: RuleCountControl.Unit) -> String {
        unit == .minutes ? "minutes" : "opens"
    }

    static func instructions(for draft: RuleNumberDraft, unit: RuleCountControl.Unit, canEdit: Bool) -> String {
        if !canEdit { return "This rule changed or can’t be edited. Close this screen to review it." }
        let limits = "\(draft.range.lowerBound) to \(draft.range.upperBound)"
        let unitWord = unitLabel(for: unit)
        if draft.step > 1 { return "Enter \(limits) \(unitWord) in steps of \(draft.step)." }
        return "Enter \(limits) \(unitWord)."
    }

    static func invalidMessage(for draft: RuleNumberDraft, unit: RuleCountControl.Unit) -> String {
        let limits = "\(draft.range.lowerBound) to \(draft.range.upperBound)"
        if draft.step > 1 {
            return "Use a whole number from \(limits) in steps of \(draft.step)."
        }
        return "Use a whole number from \(limits)."
    }

    static func invalidAnnouncement(
        for draft: RuleNumberDraft,
        unit: RuleCountControl.Unit,
        text: String,
        current: Int,
        enabled: Bool
    ) -> String? {
        let canEdit = enabled && current == draft.original
        guard canEdit, !text.isEmpty, draft.applying(text, current: current, enabled: enabled) == nil else {
            return nil
        }
        return invalidMessage(for: draft, unit: unit)
    }
}

struct RuleNumberEntry: View {
    let draft: RuleNumberDraft
    let title: String
    let unit: RuleCountControl.Unit
    let editable: Bool
    @Binding var value: Int
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var canEdit: Bool { editable && value == draft.original }
    private var result: Int? { draft.applying(text, current: value, enabled: editable) }
    private var invalidAnnouncement: String? {
        RuleNumberEntryCopy.invalidAnnouncement(
            for: draft,
            unit: unit,
            text: text,
            current: value,
            enabled: editable
        )
    }
    private var instructions: String {
        RuleNumberEntryCopy.instructions(for: draft, unit: unit, canEdit: canEdit)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(title).flintTitle(26).accessibilityAddTraits(.isHeader)
                    TextField(String(draft.original), text: $text)
                        .font(FlintFont.display(32, relativeTo: .largeTitle))
                        .monospacedDigit()
                        .foregroundStyle(FlintBrand.bone)
                        .keyboardType(.numberPad)
                        .focused($focused)
                        .disabled(!canEdit)
                        .submitLabel(.done)
                        .onSubmit(apply)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 62)
                        .background(RoundedRectangle(cornerRadius: 16).fill(FlintBrand.card))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(FlintBrand.controlBorder))
                        .accessibilityLabel(unit == .minutes ? "Minutes" : "Opens per day")
                        .accessibilityHint(instructions)
                    Text(instructions)
                        .font(FlintFont.text(16, relativeTo: .body))
                        .foregroundStyle(!canEdit || invalidAnnouncement != nil ? FlintBrand.danger : FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                    if let invalidAnnouncement {
                        Label(invalidAnnouncement, systemImage: "exclamationmark.circle")
                            .flintSection(FlintBrand.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
            }
            .background(FlintBrand.ground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply", action: apply).disabled(result == nil) }
            }
        }
        .tint(FlintBrand.emberText)
        .onAppear { focused = canEdit }
        .onChange(of: invalidAnnouncement) { message in
            if let message {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
    }

    private func apply() {
        guard let result else { return }
        value = result
        dismiss()
    }
}

struct RuleValueButton: View {
    let title: String
    let display: String
    let spoken: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(display)
                    .font(FlintFont.display(18, relativeTo: .headline))
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "pencil")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(FlintBrand.emberText)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minWidth: 44, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 13).fill(FlintBrand.ember.opacity(0.12)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Edit \(title.lowercased())")
        .accessibilityValue(spoken)
        .accessibilityHint("Type a number.")
    }
}
