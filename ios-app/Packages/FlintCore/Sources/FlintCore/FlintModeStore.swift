//
//  FlintModeStore.swift
//  FlintCore
//
//  E.1B.2 - Mode persistence envelope, strict codec, typed states/errors, atomic write foundation.
//  Host app is the only writer. Extensions are read-only. No CRUD/seeding/UI/NFC.
//

import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum FlintModeStoreState: Equatable, Sendable {
    case loading
    case missing
    case ready([FlintMode])
    case corrupt
    case unsupportedSchema
    case unavailable
}

public enum FlintModeStoreError: Error, Equatable, Sendable {
    case missing
    case corrupt
    case unsupportedSchema
    case unavailable
    case writeFailed
    case validationFailed
    case notFound
    case deleteNotAllowed
    case reservedIdConflict
}

public struct FlintModeDocument: Codable, Equatable, Sendable {
    public static let envelopeSchemaVersion: Int = 1

    public let schemaVersion: Int
    public let updatedAtMs: Int64
    public let modes: [FlintMode]

    public init(schemaVersion: Int = envelopeSchemaVersion, updatedAtMs: Int64, modes: [FlintMode]) {
        self.schemaVersion = schemaVersion
        self.updatedAtMs = updatedAtMs
        self.modes = modes
    }
}

/// Narrow Sendable wrapper for FileManager capture in @Sendable closures.
/// FileManager is documented thread-safe by Apple; this wrapper makes that explicit
/// for Swift 5.9 Sendable checking without broad unchecked conformance on unrelated types.
private final class UncheckedSendableFileManager: @unchecked Sendable {
    let fileManager: FileManager
    init(_ fileManager: FileManager) { self.fileManager = fileManager }
}

public struct FlintModeStoreFileSystem: Sendable {
    public var writeData: @Sendable (Data, URL) throws -> Void
    public var syncFile: @Sendable (URL) throws -> Void
    public var replaceItem: @Sendable (_ destination: URL, _ temp: URL) throws -> Void
    public var moveItem: @Sendable (_ temp: URL, _ destination: URL) throws -> Void
    public var syncDirectory: @Sendable (URL) throws -> Void
    public var removeItem: @Sendable (URL) throws -> Void

    public init(
        writeData: @escaping @Sendable (Data, URL) throws -> Void,
        syncFile: @escaping @Sendable (URL) throws -> Void,
        replaceItem: @escaping @Sendable (_ destination: URL, _ temp: URL) throws -> Void,
        moveItem: @escaping @Sendable (_ temp: URL, _ destination: URL) throws -> Void,
        syncDirectory: @escaping @Sendable (URL) throws -> Void,
        removeItem: @escaping @Sendable (URL) throws -> Void
    ) {
        self.writeData = writeData
        self.syncFile = syncFile
        self.replaceItem = replaceItem
        self.moveItem = moveItem
        self.syncDirectory = syncDirectory
        self.removeItem = removeItem
    }

    public static func live(fileManager: FileManager = .default) -> FlintModeStoreFileSystem {
        let fm = UncheckedSendableFileManager(fileManager)
        return FlintModeStoreFileSystem(
            writeData: { data, url in
                #if os(iOS)
                try data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
                #else
                try data.write(to: url)
                #endif
            },
            syncFile: { url in
                #if canImport(Darwin)
                let fd = open(url.path, O_RDONLY)
                guard fd >= 0 else { throw FlintModeStoreError.writeFailed }
                let result = fsync(fd)
                close(fd)
                guard result == 0 else { throw FlintModeStoreError.writeFailed }
                #else
                _ = url
                #endif
            },
            replaceItem: { destination, temp in
                _ = try fm.fileManager.replaceItemAt(destination, withItemAt: temp)
            },
            moveItem: { temp, destination in
                try fm.fileManager.moveItem(at: temp, to: destination)
            },
            syncDirectory: { url in
                #if canImport(Darwin)
                let fd = open(url.path, O_RDONLY)
                guard fd >= 0 else { throw FlintModeStoreError.writeFailed }
                let result = fsync(fd)
                close(fd)
                guard result == 0 else { throw FlintModeStoreError.writeFailed }
                #else
                _ = url
                #endif
            },
            removeItem: { url in
                try fm.fileManager.removeItem(at: url)
            }
        )
    }
}

/// File-backed Mode document store foundation.
/// - App Group container directory: FlintModes/
/// - File: modes.v1.json
/// - Host app is the only writer. Extensions are read-only.
/// - In-process file operations are serialized by a process-local shared lock registry keyed by standardized file URL.
///   Two independently constructed stores targeting the same file share one lock. Different files do not block each other.
/// - Cross-process locking is NOT implemented.
/// - `FlintModeStoreState.loading` is a caller/UI state; the store does not emit it.
/// - `loadState()` maps decode/validation failures to `.corrupt` or `.unsupportedSchema`; use `loadDocument()` for typed errors.
/// - JSONDecoder default behavior ignores unknown keys; envelope/record schema versions are strictly validated.
/// - Future model/schema evolution requires an explicit versioned decoder/migration policy before persisting long-lived data.
public final class FlintModeStore: @unchecked Sendable {
    public static let directoryName = "FlintModes"
    public static let fileName = "modes.v1.json"

    private static let registryLock = NSLock()
    private static var lockRegistry: [String: NSLock] = [:]

    public let fileURL: URL?
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let fileSystem: FlintModeStoreFileSystem
    private let lock: NSLock
    private let lockKey: String?

    public init(
        fileURL: URL?,
        fileManager: FileManager = .default,
        fileSystem: FlintModeStoreFileSystem? = nil
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.fileSystem = fileSystem ?? .live(fileManager: fileManager)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        self.decoder = JSONDecoder()
        let key = fileURL.map { Self.lockKey(for: $0) }
        self.lockKey = key
        self.lock = key.map { Self.sharedLock(forKey: $0) } ?? NSLock()
    }

    internal static func lockKey(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    internal static func sharedLock(forKey key: String) -> NSLock {
        registryLock.lock()
        defer { registryLock.unlock() }
        if let existing = lockRegistry[key] {
            return existing
        }
        let lock = NSLock()
        lockRegistry[key] = lock
        return lock
    }

    internal static func sharedLock(for url: URL) -> NSLock {
        sharedLock(forKey: lockKey(for: url))
    }

    public static func fileKey(for fileURL: URL?) -> String {
        guard let fileURL else { return "flint-mode-store:unavailable" }
        return lockKey(for: fileURL)
    }

    private func makeCommittedChange(reason: FlintModeStoreChangeReason, modes: [FlintMode]) -> FlintModeStoreChange {
        FlintModeStoreChange(fileKey: Self.fileKey(for: fileURL), reason: reason, state: .ready(modes))
    }

    private func enqueueCommittedChangeLocked(_ change: FlintModeStoreChange) {
        // Enqueue while holding the per-file lock so commit order determines emission order.
        // The actual NotificationCenter post runs asynchronously on a per-file serial queue.
        FlintModeStoreObservationCoordinator.enqueueCommittedChange(change)
    }

    public static func appGroupFileURL(
        appGroupID: String = FlintGroupStore.appGroupID,
        fileManager: FileManager = .default
    ) -> URL? {
        guard let container = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            return nil
        }
        return container
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    public static func appGroupStore(
        appGroupID: String = FlintGroupStore.appGroupID,
        fileManager: FileManager = .default
    ) -> FlintModeStore {
        FlintModeStore(fileURL: appGroupFileURL(appGroupID: appGroupID, fileManager: fileManager), fileManager: fileManager)
    }

    public func loadState() -> FlintModeStoreState {
        lock.lock()
        defer { lock.unlock() }
        return loadStateLocked()
    }

    /// Atomically captures current state and registers process-local observation before releasing
    /// the per-file lock. This prevents missing committed mutations between snapshot and subscription.
    /// The returned stream has the same delivery/ordering/buffering semantics as `changes()`.
    public func loadStateAndChanges() -> (state: FlintModeStoreState, changes: AsyncStream<FlintModeStoreChange>) {
        lock.lock()
        let initial = loadStateLocked()
        let key = Self.fileKey(for: fileURL)
        let stream = AsyncStream<FlintModeStoreChange>(bufferingPolicy: .unbounded) { continuation in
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
        lock.unlock()
        return (state: initial, changes: stream)
    }

    private func loadStateLocked() -> FlintModeStoreState {
        guard let fileURL else { return .unavailable }
        do {
            guard let data = try readDataIfPresent(at: fileURL) else { return .missing }
            let document = try decodeDocument(from: data)
            return .ready(document.modes)
        } catch let error as FlintModeStoreError {
            switch error {
            case .corrupt, .validationFailed, .writeFailed, .notFound, .deleteNotAllowed, .reservedIdConflict:
                return .corrupt
            case .missing:
                return .missing
            case .unsupportedSchema:
                return .unsupportedSchema
            case .unavailable:
                return .unavailable
            }
        } catch {
            return .unavailable
        }
    }

    public func loadDocument() throws -> FlintModeDocument? {
        lock.lock()
        defer { lock.unlock() }
        return try loadDocumentLocked()
    }

    /// Returns validated modes. Missing storage throws `.missing`. Corrupt/unsupported/unavailable throw typed errors.
    /// Does not auto-initialize missing storage.
    public func load() throws -> [FlintMode] {
        lock.lock()
        defer { lock.unlock() }
        let document = try requireLoadedDocumentLocked()
        return document.modes
    }

    /// Returns a validated snapshot for the given ID, or nil if not present in a valid document.
    /// Missing/corrupt/unsupported/unavailable storage throws typed errors.
    public func get(id: String) throws -> FlintMode? {
        lock.lock()
        defer { lock.unlock() }
        let document = try requireLoadedDocumentLocked()
        return document.modes.first(where: { $0.id == id })
    }

    /// Creates or updates a mode in one serialized transaction. Missing storage fails closed with `.missing`;
    /// initialize with `seedMissingBuiltIns()` first. Corrupt/unsupported/unavailable storage fails closed.
    @discardableResult
    public func upsert(_ mode: FlintMode) throws -> FlintMode {
        lock.lock()
        let change: FlintModeStoreChange
        let result: FlintMode
        do {
            let document = try requireLoadedDocumentLocked()
            var modes = document.modes
            let previous = modes.first(where: { $0.id == mode.id })

            if let previous {
                try validateUpsert(mode, previous: previous, existingModes: modes)
                guard let idx = modes.firstIndex(where: { $0.id == mode.id }) else {
                    throw FlintModeStoreError.notFound
                }
                modes[idx] = mode
            } else {
                try validateUpsert(mode, previous: nil, existingModes: modes)
                modes.append(mode)
            }

            let next = FlintModeDocument(
                schemaVersion: FlintModeDocument.envelopeSchemaVersion,
                updatedAtMs: max(document.updatedAtMs, mode.updatedAtMs),
                modes: modes
            )
            try writeDocumentLocked(next)
            result = mode
            change = makeCommittedChange(reason: .upsert, modes: next.modes)
        } catch {
            lock.unlock()
            throw error
        }
        enqueueCommittedChangeLocked(change)
        lock.unlock()
        return result
    }

    /// Deletes a custom mode by ID in one serialized transaction.
    /// Built-in modes cannot be deleted. Missing IDs throw `.notFound`.
    /// Corrupt/unsupported/unavailable/missing storage fails closed.
    /// `nowMs == nil` uses a deterministic monotonic bump (+1) without signed overflow;
    /// if `updatedAtMs == Int64.max`, the timestamp remains `Int64.max`.
    /// Explicit `nowMs` is clamped monotonically: `max(document.updatedAtMs, nowMs)`.
    public func delete(id: String, nowMs: Int64? = nil) throws {
        lock.lock()
        let change: FlintModeStoreChange
        do {
            let document = try requireLoadedDocumentLocked()
            guard let existing = document.modes.first(where: { $0.id == id }) else {
                throw FlintModeStoreError.notFound
            }
            guard existing.kind == .custom else {
                throw FlintModeStoreError.deleteNotAllowed
            }

            let remaining = document.modes.filter { $0.id != id }
            let nextUpdatedAtMs: Int64
            if let nowMs {
                nextUpdatedAtMs = max(document.updatedAtMs, nowMs)
            } else {
                let (bumped, overflow) = document.updatedAtMs.addingReportingOverflow(1)
                nextUpdatedAtMs = overflow ? Int64.max : bumped
            }
            let next = FlintModeDocument(
                schemaVersion: FlintModeDocument.envelopeSchemaVersion,
                updatedAtMs: nextUpdatedAtMs,
                modes: remaining
            )
            try writeDocumentLocked(next)
            change = makeCommittedChange(reason: .delete, modes: next.modes)
        } catch {
            lock.unlock()
            throw error
        }
        enqueueCommittedChangeLocked(change)
        lock.unlock()
    }

    /// Seeds missing canonical built-in modes. Idempotent. Preserves existing/customized modes.
    /// Initializes missing storage. A valid empty document receives missing built-ins.
    /// Corrupt/unsupported/unavailable storage fails closed and is never overwritten.
    @discardableResult
    public func seedMissingBuiltIns(nowMs: Int64 = 0) throws -> [FlintMode] {
        lock.lock()
        let change: FlintModeStoreChange?
        let result: [FlintMode]
        do {
            let existingDocument = try loadDocumentLocked()
            let baseDocument = existingDocument ?? FlintModeDocument(
                schemaVersion: FlintModeDocument.envelopeSchemaVersion,
                updatedAtMs: nowMs,
                modes: []
            )

            var modes = baseDocument.modes
            var existingIDs = Set(modes.map(\.id))
            var changed = false

            for template in FlintMode.builtInTemplates {
                let builtInID = template.modeId
                if existingIDs.contains(builtInID) {
                    guard let existing = modes.first(where: { $0.id == builtInID }) else { continue }
                    if existing.kind != .builtIn || existing.templateId != template.templateId {
                        throw FlintModeStoreError.reservedIdConflict
                    }
                    continue
                }

                let seeded = FlintMode.makeBuiltIn(from: template, nowMs: nowMs)
                let errors = seeded.validationErrors()
                guard errors.isEmpty else { throw FlintModeStoreError.validationFailed }
                modes.append(seeded)
                existingIDs.insert(builtInID)
                changed = true
            }

            if existingDocument == nil || changed {
                let next = FlintModeDocument(
                    schemaVersion: FlintModeDocument.envelopeSchemaVersion,
                    updatedAtMs: changed ? max(baseDocument.updatedAtMs, nowMs) : baseDocument.updatedAtMs,
                    modes: modes
                )
                try writeDocumentLocked(next)
                result = next.modes
                change = makeCommittedChange(reason: .seed, modes: next.modes)
            } else {
                result = modes
                change = nil
            }
        } catch {
            lock.unlock()
            throw error
        }
        if let change {
            enqueueCommittedChangeLocked(change)
        }
        lock.unlock()
        return result
    }

    public func decodeDocument(from data: Data) throws -> FlintModeDocument {
        if data.isEmpty {
            throw FlintModeStoreError.corrupt
        }

        let envelope: FlintModeDocument
        do {
            envelope = try decoder.decode(FlintModeDocument.self, from: data)
        } catch let error as DecodingError {
            throw mapDecodingError(error)
        } catch {
            throw FlintModeStoreError.corrupt
        }

        try validateDocument(envelope)
        return envelope
    }

    public func encodeDocument(_ document: FlintModeDocument) throws -> Data {
        try validateDocument(document)
        do {
            return try encoder.encode(document)
        } catch {
            throw FlintModeStoreError.writeFailed
        }
    }

    /// Atomic write foundation. Preserves original file on encoding/writing/syncing/replacement failure.
    public func writeDocument(_ document: FlintModeDocument) throws {
        lock.lock()
        defer { lock.unlock() }
        try writeDocumentLocked(document)
    }

    internal func withSerializedFileOperation<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    internal func loadDocumentLocked() throws -> FlintModeDocument? {
        guard let fileURL else { throw FlintModeStoreError.unavailable }
        guard let data = try readDataIfPresent(at: fileURL) else { return nil }
        return try decodeDocument(from: data)
    }

    internal func writeDocumentLocked(_ document: FlintModeDocument) throws {
        guard let fileURL else { throw FlintModeStoreError.unavailable }
        let data = try encodeDocument(document)
        try atomicWriteLocked(data, to: fileURL)
    }

    private func requireLoadedDocumentLocked() throws -> FlintModeDocument {
        guard let document = try loadDocumentLocked() else {
            throw FlintModeStoreError.missing
        }
        return document
    }

    private func validateUpsert(_ mode: FlintMode, previous: FlintMode?, existingModes: [FlintMode]) throws {
        if mode.kind == .custom && FlintMode.BuiltInID.all.contains(mode.id) {
            throw FlintModeStoreError.reservedIdConflict
        }
        let errors = mode.validationErrors()
        guard errors.isEmpty else { throw FlintModeStoreError.validationFailed }

        if mode.kind == .builtIn {
            guard FlintMode.BuiltInID.all.contains(mode.id) else {
                throw FlintModeStoreError.validationFailed
            }
            guard let templateId = mode.templateId, let template = FlintMode.builtInTemplate(forTemplateId: templateId) else {
                throw FlintModeStoreError.validationFailed
            }
            guard template.modeId == mode.id else {
                throw FlintModeStoreError.validationFailed
            }
        }

        if let previous {
            if previous.kind != mode.kind {
                throw FlintModeStoreError.validationFailed
            }
            if previous.kind == .builtIn {
                guard previous.id == mode.id, previous.templateId == mode.templateId else {
                    throw FlintModeStoreError.validationFailed
                }
            }
        }
    }

    public func validateDocument(_ document: FlintModeDocument) throws {
        guard document.schemaVersion == FlintModeDocument.envelopeSchemaVersion else {
            throw FlintModeStoreError.unsupportedSchema
        }
        if document.updatedAtMs < 0 {
            throw FlintModeStoreError.corrupt
        }

        var seenIds = Set<String>()
        for mode in document.modes {
            if mode.schemaVersion != FlintMode.schemaVersionCurrent {
                throw FlintModeStoreError.unsupportedSchema
            }
            if !seenIds.insert(mode.id).inserted {
                throw FlintModeStoreError.corrupt
            }
            let errors = mode.validationErrors()
            if !errors.isEmpty {
                throw FlintModeStoreError.validationFailed
            }
        }
    }

    private func mapDecodingError(_ error: DecodingError) -> FlintModeStoreError {
        switch error {
        case .dataCorrupted:
            return .corrupt
        case .keyNotFound, .typeMismatch, .valueNotFound:
            return .corrupt
        @unknown default:
            return .corrupt
        }
    }

    private func readDataIfPresent(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                return nil
            }
            #if canImport(Darwin)
            if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                return nil
            }
            #endif
            throw FlintModeStoreError.unavailable
        } catch {
            throw FlintModeStoreError.unavailable
        }
    }

    private func cleanupStaleTemporaryFilesLocked(in directory: URL) {
        guard let items = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items {
            let name = item.lastPathComponent
            guard name.hasPrefix(".tmp-"), name.hasSuffix(".json"), name != fileURL?.lastPathComponent else { continue }
            try? fileSystem.removeItem(item)
        }
    }

    private func atomicWriteLocked(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try protect(directory)
        } catch {
            throw FlintModeStoreError.unavailable
        }

        cleanupStaleTemporaryFilesLocked(in: directory)

        let temp = directory.appendingPathComponent(".tmp-\(UUID().uuidString).json")
        do {
            try fileSystem.writeData(data, temp)
            try protect(temp)
            try fileSystem.syncFile(temp)
            if fileManager.fileExists(atPath: url.path) {
                try fileSystem.replaceItem(url, temp)
            } else {
                try fileSystem.moveItem(temp, url)
            }
            // Post-commit durability boundary: if directory fsync fails after a successful replace/move,
            // report writeFailed. The new document may already be visible; rollback is not promised.
            try fileSystem.syncDirectory(directory)
        } catch let error as FlintModeStoreError {
            try? fileSystem.removeItem(temp)
            throw error
        } catch {
            try? fileSystem.removeItem(temp)
            throw FlintModeStoreError.writeFailed
        }
    }

    private func protect(_ url: URL) throws {
        #if os(iOS)
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
    }
}
