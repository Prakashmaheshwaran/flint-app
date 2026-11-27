//
//  NfcScanModel.swift
//  Flint NFC - Core NFC reader-session lifecycle (iOS app feature)
//
//  One `NFCNDEFReaderSession` at a time, invalidated on end, cancellation/error never treated as
//  success, foreground only, no URL opening (only the Flint MIME is honoured).
//
//  NOT COMPILED OR RUN: no Apple toolchain exists on the machine this was written on. Every symbol
//  below was checked against the SDK's documented API surface, but the Mac build is the first real
//  test of it.
//

import Foundation
import Combine
import CoreNFC
import FlintCore

/// Whether an NFC reader session can be used at all on this device. Mirrors the Android
/// `NfcAvailability` / `NfcCapability.classify` three-state vocabulary.
public enum NfcAvailability: Equatable {
    case available
    case disabled
    case unsupported
}

/// The reader-session lifecycle state for the scan screen.
@MainActor
public final class NfcScanModel: NSObject, ObservableObject {

    public enum State: Equatable {
        case unavailable
        case ready
        case scanning
    }

    @Published public private(set) var state: State = .ready
    @Published public private(set) var outcome: FlintNfcTriggerOutcome?
    /// Canonical token hex of the tag that produced the current outcome (nil for malformed or
    /// unreadable payloads; the fail-closed path never records a token).
    @Published public private(set) var scannedTokenHex: String?

    public nonisolated static let shared = NfcScanModel()

    private static let scanTimeoutNanoseconds: UInt64 = 60_000_000_000

    private nonisolated let registry: FlintNfcRegistry?
    private nonisolated let groups: () -> [FlintAppGroup]
    private nonisolated let session: FlintNfcSessionStartPort
    private nonisolated let coordinator: FlintNfcTriggerCoordinator?

    private var nfcSession: NFCNDEFReaderSession?
    private var timeoutTask: Task<Void, Never>?

    nonisolated public override init() {
        let groups = { FlintGroupStore()?.loadAppGroups() ?? [] }
        let session = FlintNfcSessionStarter()
        let registry = FlintNfcRegistry()
        self.registry = registry
        self.groups = groups
        self.session = session
        self.coordinator = registry.map { registry in
            FlintNfcTriggerCoordinator(registry: registry, groups: groups, session: session)
        }
        super.init()
    }

    // MARK: - Lifecycle

    /// Begin a foreground reader session. One session at a time: while a scan is running the state
    /// is not `ready`, so a second begin is a no-op.
    public func begin() {
        guard state == .ready else { return }
        // A new scan starts from a clean result: the previous outcome and token must never be
        // mistaken for this scan's.
        outcome = nil
        scannedTokenHex = nil
        guard let nfcSession = makeSession() else {
            state = .unavailable
            return
        }
        self.nfcSession = nfcSession
        state = .scanning
        nfcSession.begin()
        startTimeout()
    }

    /// Invalidate the running session and return to a non-scanning state. Cancellation or error is
    /// never a success.
    public func cancel() {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let nfcSession = nfcSession else {
            state = .ready
            return
        }
        nfcSession.invalidate()
        self.nfcSession = nil
        state = .ready
    }

    /// Clear the last result so the screen can scan again. Also clears the token, so a second scan
    /// can never be registered with the first sticker's identity.
    public func clearResult() {
        outcome = nil
        scannedTokenHex = nil
        state = .ready
    }

    private func makeSession() -> NFCNDEFReaderSession? {
        // `readingAvailable` is a TYPE property on NFCNDEFReaderSession, not an instance property.
        guard NFCNDEFReaderSession.readingAvailable else { return nil }
        return NFCNDEFReaderSession(delegate: self, queue: .main, invalidateAfterFirstRead: true)
    }

    private func startTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.scanTimeoutNanoseconds)
            guard !Task.isCancelled else { return }
            // Session state is MainActor-isolated; timeout returns via the same actor.
            self?.cancel()
        }
    }

    /// Returns true when the message carried a Flint record and was routed to the coordinator.
    private func handle(message: NFCNDEFMessage) -> Bool {
        guard let record = message.records.first(where: { record in
            // A MIME record's `type` is Data holding the MIME string; it is never a String.
            record.typeNameFormat == .media
                && String(data: record.type, encoding: .utf8) == FlintNfcPayload.mimeType
        }) else {
            return false
        }
        // `NFCNDEFPayload.payload` is non-optional Data.
        let payload = record.payload
        let result = coordinator?.handle(payload: payload) ?? .refusedMalformed
        if case .ok(let decoded) = FlintNfcPayload.decode(payload) {
            scannedTokenHex = FlintNfcPayload.canonicalTokenHex(decoded.token)
        }
        outcome = result
        return true
    }
}

// MARK: - Delegate

extension NfcScanModel: NFCNDEFReaderSessionDelegate {

    // NFCNDEFReaderSession is created with queue: .main, so delegate callbacks arrive on the main
    // queue. MainActor.assumeIsolated is safe under that invariant and satisfies Swift 6's
    // nonisolated ObjC protocol requirement without changing scan behavior.
    nonisolated public func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        MainActor.assumeIsolated {
            let handled = messages.contains { handle(message: $0) }
            if !handled {
                // A tag with no Flint MIME is refused explicitly, never silently ignored and never
                // treated as a success.
                outcome = .refusedMalformed
            }
            session.invalidate()
            self.nfcSession = nil
            state = .ready
        }
    }

    nonisolated public func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        MainActor.assumeIsolated {
            // Cancellation, timeout or reader error: never a success.
            if self.nfcSession === session { self.nfcSession = nil }
            state = .ready
        }
    }
}
