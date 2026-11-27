import Combine
import FlintCore
import Foundation

/// App-layer bridge that exposes Flint Mode store state to SwiftUI/app consumers.
///
/// E.1B.5 contract:
/// - Uses `FlintModeStore.loadStateAndChanges()` to atomically capture initial state and register
///   process-local observation while holding the store's per-file lock.
/// - Never misses committed mutations between snapshot and subscription.
/// - Never applies a stale initial snapshot over a newer committed state; initial state comes from
///   the same locked snapshot that precedes any subsequently observed commit.
/// - Preserves per-file event ordering and MainActor publication.
/// - Publishes state on MainActor. Stream event delivery originates on the store's per-file
///   background emission queue; this consumer hops to MainActor before publishing.
/// - Process-local only; inherits FlintModeStore observation guarantees/limitations.
@MainActor
public final class FlintModeStoreViewModel: ObservableObject {
    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var observation: Task<Void, Never>?
        private var stream: Task<Void, Never>?

        func setStream(_ task: Task<Void, Never>?) {
            lock.lock()
            stream = task
            lock.unlock()
        }

        func setObservation(_ task: Task<Void, Never>?) {
            lock.lock()
            observation = task
            lock.unlock()
        }

        func streamTask() -> Task<Void, Never>? {
            lock.lock()
            defer { lock.unlock() }
            return stream
        }

        func cancelAll() {
            lock.lock()
            let observationTask = observation
            let streamTask = stream
            observation = nil
            stream = nil
            lock.unlock()
            observationTask?.cancel()
            streamTask?.cancel()
        }
    }

    @Published public private(set) var state: FlintModeStoreState

    private let store: FlintModeStore
    private let loadStateAndChanges: @Sendable () -> (state: FlintModeStoreState, changes: AsyncStream<FlintModeStoreChange>)
    nonisolated private let tasks = TaskBox()

    public init(store: FlintModeStore, initialState: FlintModeStoreState = .loading, autoStart: Bool = true) {
        self.store = store
        self.loadStateAndChanges = { [store] in store.loadStateAndChanges() }
        self.state = initialState
        if autoStart {
            start()
        }
    }

    /// Test seam: allows deterministic control over atomic snapshot+subscription.
    internal init(
        store: FlintModeStore,
        initialState: FlintModeStoreState = .loading,
        autoStart: Bool = true,
        loadStateAndChanges: @escaping @Sendable () -> (state: FlintModeStoreState, changes: AsyncStream<FlintModeStoreChange>)
    ) {
        self.store = store
        self.loadStateAndChanges = loadStateAndChanges
        self.state = initialState
        if autoStart {
            start()
        }
    }

    /// Starts (or restarts) observation. Safe to call multiple times.
    public func start() {
        stop()
        state = .loading

        let loadStateAndChanges = self.loadStateAndChanges
        tasks.setObservation(Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await Task.detached(priority: .userInitiated) {
                loadStateAndChanges()
            }.value
            guard !Task.isCancelled else { return }
            if self.state != snapshot.state {
                self.state = snapshot.state
            }

            let fileKey = FlintModeStore.fileKey(for: self.store.fileURL)
            let streamTask = Task { @MainActor [weak self] in
                guard let self else { return }
                for await event in snapshot.changes {
                    guard !Task.isCancelled else { return }
                    guard event.fileKey == fileKey else { continue }
                    if self.state != event.state {
                        self.state = event.state
                    }
                }
            }
            self.tasks.setStream(streamTask)
            await streamTask.value
        })
    }

    /// Stops observation and cancels in-flight tasks. State is preserved.
    public func stop() {
        tasks.cancelAll()
    }

    deinit {
        tasks.cancelAll()
    }
}
