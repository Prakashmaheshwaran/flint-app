import SwiftUI
import UIKit
import FlintCore

/// `UITextView` subclass that disables clipboard paste actions and drag-and-drop insertion while
/// keeping VoiceOver, Switch Control, external Bluetooth keyboards, and iOS Dictation fully usable.
final class NoPasteUITextView: UITextView, UITextDropDelegate {
    static let blockedActionNames: Set<String> = [
        "paste:",
        "pasteAndMatchStyle:",
        "pasteAndGo:",
        "pasteAndSearch:",
        "newFromPasteboard:",
    ]

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        pasteConfiguration = nil
        textDropDelegate = self
        autocorrectionType = .no
        smartQuotesType = .no
        smartDashesType = .no
        spellCheckingType = .no
        autocapitalizationType = .sentences
        returnKeyType = .done
        isScrollEnabled = false
        backgroundColor = .clear
        textColor = FlintBrand.boneUI
        tintColor = FlintBrand.emberTextUI
        adjustsFontForContentSizeCategory = true
        font = Self.scaledBodyFont()
        textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        textContainer.lineFragmentPadding = 2
        accessibilityLabel = "Typing check input"
        accessibilityHint = "Type or dictate the shown phrase. Paste is disabled."
        accessibilityIdentifier = "harderTyping.input"
    }

    private static func scaledBodyFont() -> UIFont {
        let base = UIFont(name: "HankenGrotesk-Regular", size: 16) ?? UIFont.systemFont(ofSize: 16)
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if Self.blockedActionNames.contains(NSStringFromSelector(action)) {
            return false
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        // Intentionally blocked so clipboard paste cannot bypass typing.
    }

    override func pasteAndMatchStyle(_ sender: Any?) {
        // Intentionally blocked so styled paste cannot bypass typing.
    }

    override func paste(itemProviders: [NSItemProvider]) {
        // Intentionally blocked so item-provider paste cannot bypass typing.
    }

    func textDroppableView(
        _ textDroppableView: UIView & UITextDroppable,
        proposalForDrop drop: UITextDropRequest
    ) -> UITextDropProposal {
        UITextDropProposal(operation: .cancel)
    }
}

/// SwiftUI wrapper around `NoPasteUITextView` that expands cleanly for Dynamic Type (up to AX5)
/// and keeps typed text strictly in ephemeral SwiftUI state.
struct NoPasteTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> NoPasteUITextView {
        let view = NoPasteUITextView(frame: .zero, textContainer: nil)
        view.delegate = context.coordinator
        view.text = text
        return view
    }

    func updateUIView(_ uiView: NoPasteUITextView, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
        }
        uiView.textColor = FlintBrand.boneUI
        uiView.tintColor = FlintBrand.emberTextUI
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: NoPasteUITextView,
        context: Context
    ) -> CGSize? {
        let proposedWidth = proposal.width ?? 335
        let targetWidth = max(120, proposedWidth.isFinite ? proposedWidth : 335)
        let measured = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: targetWidth, height: max(88, ceil(measured.height)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NoPasteTextView

        init(parent: NoPasteTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            DispatchQueue.main.async { [weak self] in
                self?.parent.isFocused = true
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            DispatchQueue.main.async { [weak self] in
                self?.parent.isFocused = false
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            let latest = textView.text ?? ""
            if parent.text != latest {
                parent.text = latest
            }
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            if text == "\n" {
                textView.resignFirstResponder()
                return false
            }
            return true
        }
    }
}

/// Calm typing-check step presented strictly after the Harder countdown reaches `0` when the
/// session froze `typingChallenge == true`. Typed input is strictly ephemeral and never persisted.
struct HarderTypingChallengeView: View {
    let phrase: String
    let onBack: () -> Void
    let onConfirmStop: () -> Void

    @State private var input: String
    @State private var isFocused = false
    @State private var announcementGate = FlintTypingChallengeAnnouncementGate()
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        phrase: String = FlintTypingChallenge.nextPhrase(),
        initialInput: String = "",
        onBack: @escaping () -> Void,
        onConfirmStop: @escaping () -> Void
    ) {
        self.phrase = phrase
        self.onBack = onBack
        self.onConfirmStop = onConfirmStop
        _input = State(initialValue: initialInput)
    }

    private var matchStatus: FlintTypingChallenge.MatchStatus {
        FlintTypingChallenge.status(input: input, target: phrase)
    }

    private var isMatched: Bool {
        matchStatus.isMatched
    }

    private var statusColor: Color {
        switch matchStatus {
        case .empty, .inProgress:
            return FlintBrand.mist
        case .mismatch, .matched:
            return FlintBrand.emberText
        }
    }

    private func clearInput() {
        input = ""
        announcementGate.reset()
    }

    var body: some View {
        ZStack {
            FlintBrand.ground.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("HARDER · FINAL CHECK")
                            .flintEyebrow(FlintBrand.emberText)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("harderTyping.eyebrow")

                        Text("Type to end early")
                            .flintTitle(28)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("harderTyping.title")

                        Text("Type the phrase below to end this session early. Going back keeps your focus running.")
                            .flintSecondary(14)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("harderTyping.subtitle")
                    }

                    FlintCard(radius: 16, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                        Text(phrase)
                            .font(FlintFont.text(17, weight: .semibold, relativeTo: .body))
                            .foregroundStyle(FlintBrand.bone)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Phrase to type: \(phrase)")
                            .accessibilityIdentifier("harderTyping.phrase")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        let inputShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                        ZStack(alignment: .topLeading) {
                            NoPasteTextView(text: $input, isFocused: $isFocused)
                                .frame(minHeight: 88)
                            if input.isEmpty {
                                Text("Type the phrase here")
                                    .font(FlintFont.text(16, relativeTo: .body))
                                    .foregroundStyle(FlintBrand.mist)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
                        .background(inputShape.fill(FlintBrand.card))
                        .overlay(
                            inputShape.strokeBorder(
                                isFocused ? FlintBrand.emberText : FlintBrand.border,
                                lineWidth: isFocused ? 1.5 : 1
                            )
                        )

                        Text(matchStatus.message)
                            .font(FlintFont.text(13, weight: isMatched ? .semibold : .regular, relativeTo: .footnote))
                            .monospacedDigit()
                            .foregroundStyle(statusColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("harderTyping.status")
                    }

                    VStack(spacing: 10) {
                        Button("I’m good, go back") {
                            clearInput()
                            onBack()
                        }
                        .buttonStyle(BoneButtonStyle())
                        .accessibilityIdentifier("harderTyping.back")

                        let confirmShape = RoundedRectangle(
                            cornerRadius: typeSize.isAccessibilitySize ? 18 : 24,
                            style: .continuous
                        )
                        Button {
                            guard isMatched else { return }
                            clearInput()
                            onConfirmStop()
                        } label: {
                            Text("End session early")
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(QuietButtonStyle(color: FlintBrand.bone))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .overlay(
                            confirmShape.strokeBorder(
                                isMatched ? FlintBrand.emberText : FlintBrand.controlBorder,
                                lineWidth: isMatched ? 1.5 : 1
                            )
                        )
                        .disabled(!isMatched)
                        .accessibilityIdentifier("harderTyping.confirmStop")
                        .accessibilityHint(
                            isMatched
                                ? "Ends this focus session early."
                                : "Type the full phrase above to enable."
                        )
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: isMatched) { matched in
            if let message = announcementGate.update(isMatched: matched) {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
        .onDisappear {
            clearInput()
        }
    }
}
