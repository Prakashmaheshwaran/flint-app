import SwiftUI
import FamilyControls
import FlintCore

/// NFC tag management: register a scanned Flint tag, edit its alias / target / duration / break
/// level, enable or disable it, and reset the registry. All writes stay local to the App Group
/// suite — tags are never synced across devices (the registries are device-local by design).
struct NfcTagsView: View {

    @ObservedObject private var scanModel: NfcScanModel

    @MainActor
    init() {
        _scanModel = ObservedObject(wrappedValue: NfcScanModel.shared)
    }
    @State private var registrations: [FlintNfcRegistration] = []
    @State private var groups: [FlintAppGroup] = []
    @State private var scannedToken: String?
    @State private var aliasDraft: String = ""
    @State private var groupIdDraft: String = ""
    @State private var durationDraft: Int = 25
    @State private var breakLevelDraft: FlintNfcBreakLevel = .easy
    @State private var enabledDraft: Bool = true
    @State private var feedback: String?
    @State private var confirmReset = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("NFC tags").flintTitle(28)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                Text("Register the stickers that should start a Flint focus session. Only Flint tags — the MIME type application/x-flint-nfc — are recognised; anything else is ignored.")
                    .flintSecondary(15)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)

                if scannedToken == nil {
                    Text("Scan a Flint tag to register it here.")
                        .flintSecondary(15)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 24)
                    NavigationLink {
                        NfcScanView()
                    } label: {
                        Text("Scan a tag")
                            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                            .frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(EmberButtonStyle())
                    .padding(.top, 12)
                    .accessibilityIdentifier("nfc.tags.scan")
                }

                if scannedToken != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Register this tag").flintRowTitle()
                        Text("Name it, pick the focus it should start, then save. The sticker keeps its token.")
                            .flintSecondary(13)
                            .fixedSize(horizontal: false, vertical: true)
                        TextField("Bedtime", text: $aliasDraft)
                            .font(FlintFont.text(16))
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 12).fill(FlintBrand.bone(0.06)))
                        Picker("Target focus", selection: $groupIdDraft) {
                            Text("Choose a focus").tag("")
                            ForEach(groups) { group in
                                Text(group.name).tag(group.id)
                            }
                        }
                        Stepper("Duration", value: $durationDraft, in: 1...1440)
                            .labelsHidden()
                        Picker("Break level", selection: $breakLevelDraft) {
                            ForEach(FlintNfcBreakLevel.allCases, id: \.self) { level in
                                Text(level.rawValue).tag(level)
                            }
                        }
                        Button {
                            saveScannedTag()
                        } label: {
                            Text("Register tag")
                                .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                                .frame(maxWidth: .infinity, minHeight: 56)
                        }
                        .buttonStyle(EmberButtonStyle())
                        .accessibilityIdentifier("nfc.tags.register")
                    }
                    .padding(.top, 22)
                }

                if registrations.isEmpty {
                    Text("No Flint tags registered on this device yet.")
                        .flintSecondary(15)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 24)
                } else {
                    VStack(spacing: 0) {
                        ForEach(registrations, id: \.tokenHex) { registration in
                            NfcTagRow(registration: registration)
                        }
                    }
                    .padding(.top, 20)
                }

                Button {
                    confirmReset = true
                } label: {
                    Text("Reset all tags")
                        .font(FlintFont.text(15, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(FlintBrand.mist)
                }
                .buttonStyle(.plain)
                .padding(.top, 28)
                .accessibilityIdentifier("nfc.tags.reset")

                if let feedback = feedback {
                    Text(feedback)
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(FlintGroundBackground())
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onChange(of: scanModel.scannedTokenHex) { tokenHex in
            scannedToken = tokenHex
            if tokenHex == nil { resetDrafts() }
        }
        .confirmationDialog("Reset all Flint tags?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset all tags", role: .destructive) { resetRegistry() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every registered tag on this device will stop working. Stickers keep their payloads.")
        }
    }

    // MARK: - Drafts

    private func resetDrafts() {
        aliasDraft = ""
        groupIdDraft = ""
        durationDraft = 25
        breakLevelDraft = .easy
        enabledDraft = true
    }

    // MARK: - Data

    private func load() {
        guard let registry = FlintNfcRegistry() else { return }
        registrations = (try? registry.loadAll()) ?? []
        groups = FlintGroupStore()?.loadAppGroups() ?? []
    }

    // MARK: - Actions

    private func saveScannedTag() {
        guard let tokenHex = scannedToken, let registry = FlintNfcRegistry() else { return }
        // Same gate as the save path of an existing tag, and the same rule the coordinator applies
        // at trigger time: a focus that is missing or not unique is never bound to a sticker.
        if let problem = FlintNfcTargetResolver.checkRegistrationTarget(groups: groups, targetGroupId: groupIdDraft) {
            switch problem {
            case .missing: feedback = "Choose a saved focus."
            case .ambiguous: feedback = "Two saved foci share that identifier. Delete the duplicate first."
            }
            return
        }
        let registration = FlintNfcRegistration(tokenHex: tokenHex, alias: aliasDraft, targetGroupId: groupIdDraft,
                                                durationMinutes: durationDraft, breakLevel: breakLevelDraft, enabled: enabledDraft)
        do { _ = try registry.add(registration) } catch {
            feedback = "That tag couldn't be registered. Nothing was changed."
            return
        }
        scannedToken = nil
        resetDrafts()
        load()
    }

    private func resetRegistry() {
        guard let registry = FlintNfcRegistry() else { return }
        registry.clear()
        load()
    }
}

// MARK: - Row

private struct NfcTagRow: View {
    let registration: FlintNfcRegistration

    var body: some View {
        NavigationLink {
            NfcTagDetailView(registration: registration)
        } label: {
            FlintRow(title: registration.alias, subtitle: shortToken(registration.tokenHex), value: registration.enabled ? "On" : "Off", chevron: true)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Detail

private struct NfcTagDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let registration: FlintNfcRegistration
    @State private var groups: [FlintAppGroup] = []
    @State private var alias: String
    @State private var groupId: String
    @State private var durationMinutes: Int
    @State private var breakLevel: FlintNfcBreakLevel
    @State private var enabled: Bool
    @State private var feedback: String?

    init(registration: FlintNfcRegistration) {
        self.registration = registration
        self._alias = State(initialValue: registration.alias)
        self._groupId = State(initialValue: registration.targetGroupId)
        self._durationMinutes = State(initialValue: registration.durationMinutes)
        self._breakLevel = State(initialValue: registration.breakLevel)
        self._enabled = State(initialValue: registration.enabled)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(registration.alias).flintTitle(28)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                Text(shortToken(registration.tokenHex))
                    .flintSecondary(13)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)

                VStack(alignment: .leading, spacing: 12) {
                    Text("Tag details").flintRowTitle()
                    TextField("Bedtime", text: $alias)
                        .font(FlintFont.text(16))
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(FlintBrand.bone(0.06)))
                    Picker("Target focus", selection: $groupId) {
                        Text("Choose a focus").tag("")
                        ForEach(groups) { group in
                            Text(group.name).tag(group.id)
                        }
                    }
                    Stepper("Duration", value: $durationMinutes, in: 1...1440)
                        .labelsHidden()
                    Picker("Break level", selection: $breakLevel) {
                        ForEach(FlintNfcBreakLevel.allCases, id: \.self) { level in
                            Text(level.rawValue).tag(level)
                        }
                    }
                    Toggle(isOn: Binding(get: { enabled }, set: { enabled = $0 })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Enabled").flintRowTitle()
                            Text("A turned-off tag is never triggered by a tap.")
                                .flintSecondary(13)
                        }
                    }
                    .tint(FlintBrand.ember)
                }
                .padding(.top, 22)

                Button {
                    save()
                } label: {
                    Text("Save tag")
                        .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(EmberButtonStyle())
                .padding(.top, 20)
                .accessibilityIdentifier("nfc.tags.save")

                Button {
                    remove()
                } label: {
                    Text("Remove tag")
                        .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .foregroundStyle(FlintBrand.danger)
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
                .accessibilityIdentifier("nfc.tags.remove")

                if let feedback = feedback {
                    Text(feedback)
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(FlintGroundBackground())
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
    }

    private func load() {
        guard FlintNfcRegistry() != nil else { return }
        groups = FlintGroupStore()?.loadAppGroups() ?? []
    }

    private func save() {
        if let problem = FlintNfcTargetResolver.checkRegistrationTarget(groups: groups, targetGroupId: groupId) {
            switch problem {
            case .missing: feedback = "Choose a saved focus."
            case .ambiguous: feedback = "Two saved foci share that identifier. Delete the duplicate first."
            }
            return
        }
        var updated = registration
        updated.alias = alias
        updated.targetGroupId = groupId
        updated.durationMinutes = durationMinutes
        updated.breakLevel = breakLevel
        updated.enabled = enabled
        guard let registry = FlintNfcRegistry() else {
            feedback = "Couldn't reach the tag store on this device."
            return
        }
        do { _ = try registry.reassign(tokenHex: registration.tokenHex, replacement: updated) } catch {
            feedback = "That tag couldn't be saved. Nothing was changed."
            return
        }
        dismiss()
    }

    private func remove() {
        guard let registry = FlintNfcRegistry() else { return }
        _ = registry.remove(tokenHex: registration.tokenHex)
        dismiss()
    }
}

/// A token is identity material, not a secret, but the UI never needs all 32 characters: a prefix
/// is enough to tell two stickers apart without printing the whole identifier on screen.
private func shortToken(_ hex: String) -> String {
    hex.count <= 8 ? hex : String(hex.prefix(8)) + "..."
}
