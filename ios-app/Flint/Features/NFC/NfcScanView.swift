import SwiftUI
import FamilyControls
import FlintCore

/// Scan screen: foreground Core NFC read of one `application/x-flint-nfc` tag, then a typed
/// trigger outcome. Explicit states: unavailable / ready / scanning / success(alias) / refusal.
struct NfcScanView: View {

    @ObservedObject private var scanModel: NfcScanModel

    @MainActor
    init() {
        _scanModel = ObservedObject(wrappedValue: NfcScanModel.shared)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("NFC tag").flintTitle(28)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                Text("Hold a Flint focus tag against the back of your phone. Only Flint tags — the MIME type application/x-flint-nfc — are recognised; nothing else is opened.")
                    .flintSecondary(15)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)

                if let outcome = scanModel.outcome {
                    NfcScanResultView(outcome: outcome)
                        .padding(.top, 22)
                    Button {
                        scanModel.clearResult()
                    } label: {
                        Text("Scan again")
                            .font(FlintFont.text(15, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 14)
                    .accessibilityLabel("Scan another tag")
                } else {
                    switch scanModel.state {
                    case .unavailable:
                        NfcScanUnavailableView()
                            .padding(.top, 22)
                    case .ready:
                        NfcScanReadyView(model: scanModel)
                            .padding(.top, 22)
                    case .scanning:
                        NfcScanScanningView(model: scanModel)
                            .padding(.top, 22)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(FlintGroundBackground())
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - States

private struct NfcScanUnavailableView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("NFC isn't available on this device.").flintRowTitle()
            Text("Flint can only scan when NFC is supported and enabled on the device.")
                .flintSecondary(13)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct NfcScanReadyView: View {
    @ObservedObject var model: NfcScanModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ready to scan").flintRowTitle()
            Text("Hold a Flint focus tag against the back of your phone. Scanning runs in the foreground only.")
                .flintSecondary(13)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.begin()
            } label: {
                Text("Scan for a tag")
                    .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(EmberButtonStyle())
            .accessibilityLabel("Scan for a tag")

            Button {
                model.cancel()
            } label: {
                Text("Not now")
                    .font(FlintFont.text(15, weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel scanning")
        }
    }
}

private struct NfcScanScanningView: View {
    @ObservedObject var model: NfcScanModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Scanning…").flintRowTitle()
            Text("Keep the tag near the back of your phone. Scanning stops when a tag is read or you cancel.")
                .flintSecondary(13)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.cancel()
            } label: {
                Text("Cancel")
                    .font(FlintFont.text(15, weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel scanning")
        }
    }
}

// MARK: - Result

private struct NfcScanResultView: View {
    let outcome: FlintNfcTriggerOutcome

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch outcome {
            case .started(let alias):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(FlintBrand.ember)
                    .accessibilityHidden(true)
                Text("Started “\(alias)”.")
                    .font(FlintFont.text(16, weight: .semibold))
                    .foregroundStyle(FlintBrand.bone)
                Text("Flint started a focus session for “\(alias)”. It's running until its planned end.")
                    .flintSecondary(13)
                    .fixedSize(horizontal: false, vertical: true)
            case .refused(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(FlintBrand.danger)
                    .accessibilityHidden(true)
                Text(message)
                    .font(FlintFont.text(16, weight: .semibold))
                    .foregroundStyle(FlintBrand.bone)
                Text("Nothing was started. No session was changed.")
                    .flintSecondary(13)
            case .noOpUnknown, .noOpDisabled, .noOpDeletedTarget, .noOpAmbiguousTarget, .refusedEmptySelection, .refusedMalformed, .refusedDuplicateTap:
                Text(FlintNfcTriggerOutcomeMessage(outcome))
                    .font(FlintFont.text(16, weight: .semibold))
                    .foregroundStyle(FlintBrand.bone)
        }
    }
}
}
