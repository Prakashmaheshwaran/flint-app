import SwiftUI
import UIKit
import FlintCore

/// Transition-only VoiceOver announcement tracker for the blocked-screen reminder editor.
/// Prevents per-keystroke chatter while surfacing limit crossings, paste clipping, and commits.
struct ShieldReminderNoteAnnouncementTracker: Equatable {
    private var previousCount: Int

    init(initialCount: Int = 0) {
        self.previousCount = initialCount
    }

    mutating func sync(count: Int) {
        previousCount = count
    }

    mutating func onDraftChanged(newCount: Int, wasClipped: Bool) -> String? {
        defer { previousCount = newCount }
        if wasClipped {
            return "Shortened to 70 characters."
        }
        let tenRemainingThreshold = FlintShieldReminderNote.maxCharacters - 10
        if newCount >= FlintShieldReminderNote.maxCharacters && previousCount < FlintShieldReminderNote.maxCharacters {
            return "70-character limit reached."
        }
        if newCount >= tenRemainingThreshold && previousCount < tenRemainingThreshold {
            return "10 characters remaining."
        }
        return nil
    }

    static func saveAnnouncement(savedCustom: Bool) -> String {
        savedCustom ? "Blocked screen note saved." : "Blocked screen note reset to default."
    }

    static let resetAnnouncement = "Blocked screen note reset to default."
}

#if DEBUG
/// Isolated in-process preview store for DEBUG UI fixture tests (`SHN-S01`, `SHN-S02`).
/// Never writes to the real App Group container.
enum ShieldReminderNotePreviewFixture {
    private final class State {
        var readState: FlintShieldReminderNoteReadState
        var writable: Bool

        init(readState: FlintShieldReminderNoteReadState, writable: Bool) {
            self.readState = readState
            self.writable = writable
        }
    }

    private static var activeState: State?
    private static var parsedProcessArguments = false

    static func load(arguments: [String] = ProcessInfo.processInfo.arguments) -> (readState: FlintShieldReminderNoteReadState, writable: Bool)? {
        if arguments == ProcessInfo.processInfo.arguments {
            if !parsedProcessArguments {
                parsedProcessArguments = true
                activeState = parse(arguments: arguments)
            }
            guard let activeState else { return nil }
            return (activeState.readState, activeState.writable)
        }
        guard let parsed = parse(arguments: arguments) else { return nil }
        return (parsed.readState, parsed.writable)
    }

    static func save(_ raw: String) -> FlintShieldReminderNoteSaveResult {
        guard let state = activeState, state.writable else { return .unavailable }
        if let sanitized = FlintShieldReminderNote.sanitize(raw) {
            state.readState = .custom(sanitized)
            return .saved(sanitized)
        }
        state.readState = .defaultNote
        return .clearedToDefault
    }

    static func clear() -> Bool {
        guard let state = activeState, state.writable else { return false }
        state.readState = .defaultNote
        return true
    }

    private static func parse(arguments: [String]) -> State? {
        guard let index = arguments.firstIndex(of: "-FlintUIPreviewShieldNote"),
              arguments.indices.contains(index + 1) else {
            return nil
        }
        switch arguments[index + 1] {
        case "default":
            return State(readState: .defaultNote, writable: true)
        case "nearLimit":
            let sample = "Take a slow breath, close this app, and get back to chapter 4 right."
            return State(readState: .custom(sample), writable: true)
        case "unavailable":
            return State(readState: .unavailable, writable: false)
        case "corruptWritable":
            return State(readState: .unavailable, writable: true)
        default:
            return nil
        }
    }
}
#endif

/// Settings -> Controls row for "Blocked screen note".
/// Never displays the personal note text on the top-level Settings list (shoulder-surfing privacy & AX5).
struct ShieldReminderNoteSettingsRow: View {
    let readState: FlintShieldReminderNoteReadState
    let onDidChange: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    static func rowValue(for readState: FlintShieldReminderNoteReadState) -> String {
        switch readState {
        case .defaultNote: return "Default"
        case .custom: return "Custom"
        case .unavailable: return "Unavailable"
        }
    }

    var body: some View {
        let value = Self.rowValue(for: readState)
        let valueColor = readState == .unavailable ? FlintBrand.danger : FlintBrand.mist
        NavigationLink {
            ShieldReminderNoteSettingsView(onDidChange: onDidChange)
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Blocked screen note")
                        .flintRowTitle()
                    Text("Optional reminder shown when an app is blocked")
                        .flintSecondary()
                    if typeSize.isAccessibilitySize {
                        Text(value)
                            .font(FlintFont.text(14, weight: readState == .unavailable ? .semibold : .regular))
                            .foregroundStyle(valueColor)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !typeSize.isAccessibilitySize {
                    Text(value)
                        .font(FlintFont.text(14, weight: readState == .unavailable ? .semibold : .regular))
                        .foregroundStyle(valueColor)
                }
                FlintChevron()
            }
            .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 0)
            .frame(minHeight: 58)
            .overlay(alignment: .bottom) { FlintHairline(opacity: 0.07) }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("settings.shieldReminderNote.row")
    }
}

/// Settings -> Controls -> Blocked screen note editor.
/// Uses zero raw `FlintBrand.ember` foregrounds on Light or Dark ground, keeps all interactive
/// targets >= 44pt (>= 48pt for primary/secondary buttons), wraps cleanly at 375pt AX5, and posts
/// transition-only VoiceOver announcements.
struct ShieldReminderNoteSettingsView: View {
    private enum Feedback: Equatable {
        case saved
        case reset
        case pasteClipped
        case unavailable

        var text: String {
            switch self {
            case .saved:
                return "Saved. Your note will appear on blocked screens."
            case .reset:
                return "Reset to the default reminder."
            case .pasteClipped:
                return "Shortened to 70 characters to fit the blocked screen."
            case .unavailable:
                return "Flint couldn’t read your saved note right now. The default reminder is shown on blocked screens."
            }
        }

        var color: Color {
            switch self {
            case .saved, .reset:
                return FlintBrand.mist
            case .pasteClipped:
                return FlintBrand.emberText
            case .unavailable:
                return FlintBrand.danger
            }
        }
    }

    private let store: FlintShieldReminderNoteStore
    private let onDidChange: () -> Void
    private let previewMode: Bool

    @State private var readState: FlintShieldReminderNoteReadState
    @State private var storageWritable: Bool
    @State private var draft: String
    @State private var feedback: Feedback?
    @State private var pasteClipped = false
    @State private var announcements: ShieldReminderNoteAnnouncementTracker
    @FocusState private var fieldFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    init(
        store: FlintShieldReminderNoteStore = .shared,
        initialState: FlintShieldReminderNoteReadState? = nil,
        storageWritable: Bool? = nil,
        onDidChange: @escaping () -> Void = {}
    ) {
        self.store = store
        self.onDidChange = onDidChange

        #if DEBUG
        if initialState == nil, let fixture = ShieldReminderNotePreviewFixture.load() {
            self.previewMode = true
            let initialDraft = fixture.readState.customNote ?? ""
            _readState = State(initialValue: fixture.readState)
            _storageWritable = State(initialValue: storageWritable ?? fixture.writable)
            _draft = State(initialValue: initialDraft)
            _feedback = State(initialValue: fixture.readState == .unavailable ? .unavailable : nil)
            _announcements = State(initialValue: ShieldReminderNoteAnnouncementTracker(initialCount: initialDraft.count))
            return
        }
        #endif

        self.previewMode = false
        let loaded = initialState ?? store.readState()
        let writable = storageWritable ?? store.isStorageReachable
        let initialDraft = loaded.customNote ?? ""
        _readState = State(initialValue: loaded)
        _storageWritable = State(initialValue: writable)
        _draft = State(initialValue: initialDraft)
        _feedback = State(initialValue: loaded == .unavailable ? .unavailable : nil)
        _announcements = State(initialValue: ShieldReminderNoteAnnouncementTracker(initialCount: initialDraft.count))
    }

    private var draftCount: Int { draft.count }

    private var sanitizedDraft: String? {
        FlintShieldReminderNote.sanitize(draft)
    }

    private var livePreviewSubtitle: String {
        sanitizedDraft ?? FlintShieldReminderNote.defaultReminderText
    }

    private var canSave: Bool {
        guard storageWritable else { return false }
        switch readState {
        case .unavailable:
            return false
        case .defaultNote:
            return sanitizedDraft != nil
        case let .custom(saved):
            return sanitizedDraft != saved
        }
    }

    private var canReset: Bool {
        guard storageWritable else { return false }
        switch readState {
        case .custom:
            return true
        case .unavailable:
            return true
        case .defaultNote:
            return !draft.isEmpty
        }
    }

    private var counterColor: Color {
        if pasteClipped { return FlintBrand.danger }
        if draftCount >= FlintShieldReminderNote.maxCharacters - 10 { return FlintBrand.emberText }
        return FlintBrand.mist
    }

    var body: some View {
        GeometryReader { geometry in
            let gutter: CGFloat = geometry.size.width <= 380 ? 16 : 20
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Add a short line in your own words. It appears on Flint’s blocked screen instead of the default reminder.")
                        .font(FlintFont.text(14, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.mist)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)

                    previewSection

                    editorCard

                    actionButtons
                }
                .padding(.horizontal, gutter)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(FlintGroundBackground(fadeHeight: 160, glow: 0.08))
            .flintTabBarInset()
        }
        .navigationTitle("Blocked screen note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { fieldFocused = false }
            }
        }
        .onAppear(perform: reloadFromStoreIfNeeded)
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                reloadFromStoreIfNeeded()
            }
        }
    }

    // MARK: - Live Ember & Mist Shield Preview

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 12) {
                miniEmberOrb
                    .accessibilityHidden(true)

                Text("Example app is resting.")
                    .font(FlintFont.text(17, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(livePreviewSubtitle)
                    .font(FlintFont.text(14, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.shieldReminderNote.previewSubtitle")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.night))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Blocked screen preview. Example app is resting. \(livePreviewSubtitle)")
            .accessibilityIdentifier("settings.shieldReminderNote.preview")

            Text("With an active rule, Flint shows the rule and end time first. Long rule names omit the note so the deadline is never cut off.")
                .font(FlintFont.text(12, relativeTo: .caption))
                .foregroundStyle(FlintBrand.mist)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private var miniEmberOrb: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            FlintBrand.emberTop.opacity(0.42),
                            FlintBrand.emberTop.opacity(0.10),
                            FlintBrand.emberTop.opacity(0)
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: 24
                    )
                )
                .frame(width: 48, height: 48)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            FlintBrand.glow,
                            FlintBrand.sparkHighlight,
                            FlintBrand.emberTop
                        ],
                        center: UnitPoint(x: 0.5, y: 0.44),
                        startRadius: 0,
                        endRadius: 18
                    )
                )
                .frame(width: 36, height: 36)
        }
    }

    // MARK: - Editor Card

    private var editorCard: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        editorHeaderTitle
                        Spacer(minLength: 8)
                        editorCounter
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        editorHeaderTitle
                        editorCounter
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                TextField(
                    FlintShieldReminderNote.defaultReminderText,
                    text: $draft,
                    axis: .vertical
                )
                .lineLimit(1...3)
                .font(FlintFont.text(15, relativeTo: .body))
                .foregroundStyle(FlintBrand.bone)
                .textInputAutocapitalization(.sentences)
                .submitLabel(.done)
                .focused($fieldFocused)
                .disabled(!storageWritable || readState == .unavailable)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 44, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(FlintBrand.ground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(FlintBrand.controlBorder, lineWidth: 1)
                )
                .accessibilityLabel("Blocked screen reminder note")
                .accessibilityHint("Optional, up to 70 characters. Leave blank to use the default reminder.")
                .accessibilityIdentifier("settings.shieldReminderNote.field")
                .onChange(of: draft) { newValue in
                    handleDraftChange(newValue)
                }

                if let feedback {
                    Text(feedback.text)
                        .font(FlintFont.text(13, weight: feedback == .unavailable ? .semibold : .regular, relativeTo: .footnote))
                        .foregroundStyle(feedback.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.shieldReminderNote.feedback")
                }
            }
        }
    }

    private var editorHeaderTitle: some View {
        Text("Your reminder")
            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
            .foregroundStyle(FlintBrand.bone)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var editorCounter: some View {
        Text("\(draftCount) of \(FlintShieldReminderNote.maxCharacters)")
            .font(FlintFont.text(13, weight: .semibold, relativeTo: .footnote).monospacedDigit())
            .foregroundStyle(counterColor)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.shieldReminderNote.counter")
    }

    // MARK: - Actions

    private var actionButtons: some View {
        VStack(spacing: 12) {
            Button(action: saveNote) {
                Text("Save note")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(BoneButtonStyle(height: 50))
            .disabled(!canSave)
            .accessibilityIdentifier("settings.shieldReminderNote.save")

            Button(action: resetToDefault) {
                Text("Reset to default")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 48))
            .disabled(!canReset)
            .accessibilityIdentifier("settings.shieldReminderNote.reset")
        }
    }

    // MARK: - State Transitions

    private func handleDraftChange(_ raw: String) {
        let normalized = FlintShieldReminderNote.normalizeLiveDraft(raw)
        if normalized.text != raw {
            pasteClipped = normalized.wasClipped
            if normalized.wasClipped {
                feedback = .pasteClipped
            } else if feedback == .saved || feedback == .reset {
                feedback = nil
            }
            if let announcement = announcements.onDraftChanged(
                newCount: normalized.text.count,
                wasClipped: normalized.wasClipped
            ) {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
            draft = normalized.text
            return
        }
        if !pasteClipped && (feedback == .saved || feedback == .reset) {
            feedback = nil
        } else if pasteClipped && normalized.text.count < FlintShieldReminderNote.maxCharacters {
            pasteClipped = false
            if feedback == .pasteClipped {
                feedback = nil
            }
        }
        if let announcement = announcements.onDraftChanged(
            newCount: normalized.text.count,
            wasClipped: false
        ) {
            UIAccessibility.post(notification: .announcement, argument: announcement)
        }
    }

    private func saveNote() {
        fieldFocused = false
        let result: FlintShieldReminderNoteSaveResult
        #if DEBUG
        if previewMode {
            result = ShieldReminderNotePreviewFixture.save(draft)
        } else {
            result = store.save(draft)
        }
        #else
        result = store.save(draft)
        #endif

        switch result {
        case let .saved(saved):
            readState = .custom(saved)
            draft = saved
            pasteClipped = false
            feedback = .saved
            announcements.sync(count: saved.count)
            UIAccessibility.post(
                notification: .announcement,
                argument: ShieldReminderNoteAnnouncementTracker.saveAnnouncement(savedCustom: true)
            )
            onDidChange()
        case .clearedToDefault:
            readState = .defaultNote
            draft = ""
            pasteClipped = false
            feedback = .reset
            announcements.sync(count: 0)
            UIAccessibility.post(
                notification: .announcement,
                argument: ShieldReminderNoteAnnouncementTracker.saveAnnouncement(savedCustom: false)
            )
            onDidChange()
        case .unavailable:
            readState = .unavailable
            storageWritable = false
            pasteClipped = false
            feedback = .unavailable
        }
    }

    private func resetToDefault() {
        fieldFocused = false
        let cleared: Bool
        #if DEBUG
        if previewMode {
            cleared = ShieldReminderNotePreviewFixture.clear()
        } else {
            cleared = store.clear()
        }
        #else
        cleared = store.clear()
        #endif

        if cleared {
            readState = .defaultNote
            draft = ""
            pasteClipped = false
            feedback = .reset
            announcements.sync(count: 0)
            UIAccessibility.post(
                notification: .announcement,
                argument: ShieldReminderNoteAnnouncementTracker.resetAnnouncement
            )
            onDidChange()
        } else {
            readState = .unavailable
            storageWritable = false
            pasteClipped = false
            feedback = .unavailable
        }
    }

    private func reloadFromStoreIfNeeded() {
        #if DEBUG
        if previewMode {
            if let fixture = ShieldReminderNotePreviewFixture.load() {
                readState = fixture.readState
                storageWritable = fixture.writable
                if fixture.readState == .unavailable {
                    feedback = .unavailable
                }
            }
            return
        }
        #endif
        let refreshed = store.readState()
        let reachable = store.isStorageReachable
        let previousSaved = readState.customNote ?? ""
        readState = refreshed
        storageWritable = reachable
        if refreshed == .unavailable {
            feedback = .unavailable
        } else if draft == previousSaved {
            let nextDraft = refreshed.customNote ?? ""
            draft = nextDraft
            announcements.sync(count: nextDraft.count)
            if feedback == .unavailable {
                feedback = nil
            }
        }
    }
}
