//
//  FlintModeStoreObservation.swift
//  FlintCore
//
//  E.1B.4.1/E.1B.4.2 - Process-local, Foundation-only Mode store observation.
//  NotificationCenter posts only after successful committed upsert/delete/seed mutations.
//  AsyncStream provides per-subscriber, cancellation-safe change observation.
//  No cross-process observation. writeDocument(_:) is intentionally outside emission contract.
//

import Foundation

public extension Notification.Name {
    static let flintModeStoreDidChange = Notification.Name("FlintModeStoreDidChange")
}

public enum FlintModeStoreChangeReason: String, Sendable, Equatable {
    case upsert
    case delete
    case seed
}

public struct FlintModeStoreChange: Sendable, Equatable {
    public let fileKey: String
    public let reason: FlintModeStoreChangeReason
    public let state: FlintModeStoreState

    public init(fileKey: String, reason: FlintModeStoreChangeReason, state: FlintModeStoreState) {
        self.fileKey = fileKey
        self.reason = reason
        self.state = state
    }
}

public enum FlintModeStoreObservationUserInfoKey {
    public static let change = "change"
}

enum FlintModeStoreObservationCoordinator {
    private static let registryLock = NSLock()
    private static var emissionQueues: [String: DispatchQueue] = [:]

    static func emissionQueue(forFileKey key: String) -> DispatchQueue {
        registryLock.lock()
        defer { registryLock.unlock() }
        if let existing = emissionQueues[key] {
            return existing
        }
        let queue = DispatchQueue(label: "com.flint.mode-store.observation.\(key)")
        emissionQueues[key] = queue
        return queue
    }

    static func enqueueCommittedChange(_ change: FlintModeStoreChange) {
        let queue = emissionQueue(forFileKey: change.fileKey)
        queue.async {
            NotificationCenter.default.post(
                name: .flintModeStoreDidChange,
                object: nil,
                userInfo: [FlintModeStoreObservationUserInfoKey.change: change]
            )
        }
    }
}

final class UncheckedSendableObservationTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: NSObjectProtocol?

    func set(_ newToken: NSObjectProtocol) {
        lock.lock()
        token = newToken
        lock.unlock()
    }

    func take() -> NSObjectProtocol? {
        lock.lock()
        let current = token
        token = nil
        lock.unlock()
        return current
    }
}

public extension FlintModeStore {
    /// Returns a process-local AsyncStream of committed Mode store change events for this store's file.
    ///
    /// - Scope: filtered by `FlintModeStore.fileKey(for: fileURL)`. Multiple subscribers receive independent streams.
    /// - Lifecycle: each call registers one NotificationCenter observer; observer is removed on stream termination/cancellation.
    /// - Delivery: notifications are posted on a per-file serial background emission queue; observers/yields run on that queue,
    ///   not the main thread. Consumers must dispatch to MainActor/UI as needed.
    /// - Ordering: per-file commit order is preserved for emitted upsert/delete/seed events.
    /// - Buffering: uses `.unbounded` buffering. Events are not dropped due to a finite buffer limit; slow consumers can
    ///   accumulate pending events and memory usage until they consume events or terminate the stream.
    /// - Semantics: change events only; no implicit initial snapshot. Use `loadState()`/`load()` for current state.
    /// - Limitation: process-local only. Cross-process observation/locking is not supported.
    /// - Limitation: E.1B.4.x emits observation for successful `upsert`, `delete`, and `seedMissingBuiltIns` commits.
    ///   Low-level `writeDocument(_:)` is intentionally outside this observation contract and does not emit notifications.
    func changes() -> AsyncStream<FlintModeStoreChange> {
        let key = Self.fileKey(for: fileURL)
        return AsyncStream(FlintModeStoreChange.self, bufferingPolicy: .unbounded) { continuation in
            let tokenBox = UncheckedSendableObservationTokenBox()
            let token = NotificationCenter.default.addObserver(
                forName: .flintModeStoreDidChange,
                object: nil,
                queue: nil
            ) { note in
                guard let change = note.userInfo?[FlintModeStoreObservationUserInfoKey.change] as? FlintModeStoreChange,
                      change.fileKey == key else { return }
                continuation.yield(change)
            }
            tokenBox.set(token)
            continuation.onTermination = { @Sendable _ in
                if let observer = tokenBox.take() {
                    NotificationCenter.default.removeObserver(observer)
                }
            }
        }
    }
}
