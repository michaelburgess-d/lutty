import Dispatch
import Foundation
import LuttyComposite

/// Everything one project save writes, captured as values. A nil sidecar is left as it is on disk.
public struct ProjectSidecars: Sendable {
    public var manifest: ProjectManifest
    public var exportConfiguration: ProjectExportConfiguration
    public var unify: ProjectUnifyState?
    public var composite: CompositeProject?
    public var record: ProjectRecordState?
    public var batch: ProjectBatchState?

    public init(manifest: ProjectManifest, exportConfiguration: ProjectExportConfiguration) {
        self.manifest = manifest
        self.exportConfiguration = exportConfiguration
    }

    /// One save with the same result as writing `older` and then this one.
    fileprivate func replacing(_ older: ProjectSidecars?) -> ProjectSidecars {
        guard let older else { return self }
        var merged = self
        merged.unify = unify ?? older.unify
        merged.composite = composite ?? older.composite
        merged.record = record ?? older.record
        merged.batch = batch ?? older.batch
        return merged
    }

    fileprivate func write(to packageURL: URL) throws {
        try ProjectPackageStore.saveManifest(manifest, in: packageURL)
        try ProjectPackageStore.saveExportConfiguration(exportConfiguration, in: packageURL)
        if let unify { try ProjectPackageStore.saveUnifyState(unify, in: packageURL) }
        if let composite { try ProjectPackageStore.saveCompositeProject(composite, in: packageURL) }
        if let record { try ProjectPackageStore.saveRecordState(record, in: packageURL) }
        if let batch { try ProjectPackageStore.saveBatchState(batch, in: packageURL) }
    }
}

/// Encodes and writes project files in order on one background queue, so autosave does not block the interface.
/// The synchronous calls wait for earlier writes first, so an older save can never replace a newer one.
public final class ProjectSidecarWriter: @unchecked Sendable {
    public static let shared = ProjectSidecarWriter()

    private struct Pending {
        var sidecars: ProjectSidecars
        var onSuccess: @Sendable () -> Void
        var onFailure: @Sendable (any Error) -> Void
    }

    private let queue: DispatchQueue
    private let lock = NSLock()
    /// At most one waiting save per package; a newer one is merged into it.
    private var pending: [String: Pending] = [:]
    private var closedPackages: Set<String> = []

    public convenience init() {
        self.init(queue: DispatchQueue(label: "lutty.project-sidecar-writer", qos: .userInitiated))
    }

    package init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// Queues a save. Does nothing when the package is closed. `onSuccess` and `onFailure` run on the writer's queue.
    /// A save merged into a newer one reports only through the newer one.
    public func enqueue(_ sidecars: ProjectSidecars, to packageURL: URL,
                        onSuccess: @escaping @Sendable () -> Void = {},
                        onFailure: @escaping @Sendable (any Error) -> Void) {
        let key = Self.key(for: packageURL)
        let isFirst = lock.withLock { () -> Bool in
            guard !closedPackages.contains(key) else { return false }
            let older = pending[key]
            pending[key] = Pending(sidecars: sidecars.replacing(older?.sidecars),
                                   onSuccess: onSuccess, onFailure: onFailure)
            return older == nil
        }
        if isFirst { queue.async { self.writePending(key, to: packageURL) } }
    }

    /// Saves now, in place of a save still waiting in the queue.
    public func write(_ sidecars: ProjectSidecars, to packageURL: URL) throws {
        let key = Self.key(for: packageURL)
        try queue.sync {
            try requireOpen(key)
            let older = lock.withLock { pending.removeValue(forKey: key) }
            try sidecars.replacing(older?.sidecars).write(to: packageURL)
        }
    }

    /// Writes only the manifest, after any save still waiting in the queue.
    public func writeManifest(_ manifest: ProjectManifest, to packageURL: URL) throws {
        let key = Self.key(for: packageURL)
        try queue.sync {
            try requireOpen(key)
            writePending(key, to: packageURL)
            try ProjectPackageStore.saveManifest(manifest, in: packageURL)
        }
    }

    /// Returns when every save queued so far is on disk.
    public func waitForPendingWrites() {
        queue.sync {}
    }

    /// Call before deleting or trashing a package. Drops its waiting save, waits for one already being written,
    /// and refuses later saves until `open(_:)`, so nothing can put files back afterwards.
    public func close(_ packageURL: URL) {
        let key = Self.key(for: packageURL)
        lock.withLock {
            closedPackages.insert(key)
            pending[key] = nil
        }
        queue.sync {}
    }

    /// Accepts saves for a package again. Call when it is opened or saved.
    public func open(_ packageURL: URL) {
        let key = Self.key(for: packageURL)
        lock.withLock { _ = closedPackages.remove(key) }
    }

    private func writePending(_ key: String, to packageURL: URL) {
        guard let next = lock.withLock({ pending.removeValue(forKey: key) }) else { return }
        do {
            try next.sidecars.write(to: packageURL)
        } catch {
            next.onFailure(error)
            return
        }
        next.onSuccess()
    }

    private func requireOpen(_ key: String) throws {
        guard !lock.withLock({ closedPackages.contains(key) }) else {
            throw ProjectError.ioFailed("'\((key as NSString).lastPathComponent)' was closed.")
        }
    }

    private static func key(for packageURL: URL) -> String {
        LibraryPathKey.normalizedFolderPath(packageURL.path)
    }
}
