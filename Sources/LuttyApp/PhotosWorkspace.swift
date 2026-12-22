import CoreTransferable
import LuttyCore
import Photos
import PhotosUI
import SwiftUI

private struct PhotosTransfer: Transferable {
    let staged: PhotosImportStore.StagedFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            Self(staged: try PhotosImportStore().stage(received.file))
        }
        FileRepresentation(importedContentType: .movie) { received in
            Self(staged: try PhotosImportStore().stage(received.file))
        }
    }
}

@MainActor
final class PhotosWorkspace: ObservableObject {
    @Published private(set) var importing = false
    @Published private(set) var importMessage: String?
    @Published private(set) var importFailures: [String] = []
    @Published private(set) var saves: [UUID: SaveState] = [:]

    enum SaveState {
        case saving, saved, failed(String)
    }

    let store = PhotosImportStore()
    private var importTask: Task<Void, Never>?
    private var importJob: UUID?
    private var pendingTransfer: TransferRequest?
    /// Serializes Photos album saves so concurrent calls never race to create duplicate named albums.
    private var saveQueueTail: Task<Void, Never>?

    private struct TransferRequest {
        let id: UUID
        let progress: Progress
        let observation: NSKeyValueObservation
        let continuation: CheckedContinuation<PhotosTransfer?, any Error>
    }

    func importItems(_ items: [PhotosPickerItem], workspace: Workspace, selectsImported: Bool) {
        guard importTask == nil, !items.isEmpty else { return }
        let jobs = workspace.jobs
        let startPage = workspace.page
        let job = jobs.start("Import from Photos", kind: .photos, detail: "Preparing selected items")
        importJob = job
        jobs.update(job, completed: 0, total: items.count)
        importing = true
        importMessage = nil
        importFailures = []
        importTask = Task { [weak workspace] in
            var files: [URL] = []
            var failures: [String] = []

            for (index, item) in items.enumerated() {
                guard !Task.isCancelled else { break }
                jobs.update(job, detail: "Loading item \(index + 1) of \(items.count)")
                do {
                    guard let transfer = try await load(item, jobs: jobs, job: job, index: index,
                                                        total: items.count) else {
                        throw LuttyError.message("Photos did not supply a file for this item.")
                    }
                    try Task.checkCancellation()
                    let identifiers = item.supportedContentTypes.map(\.identifier)
                    let layout = store
                    let publish = Task.detached(priority: .utility) {
                        try layout.publish(transfer.staged, suggestedTypes: identifiers)
                    }
                    let url = try await withTaskCancellationHandler {
                        try await publish.value
                    } onCancel: { publish.cancel() }
                    files.append(url)
                } catch where !Task.isCancelled {
                    failures.append("Item \(index + 1) · \(FailureText.plainReason(for: error))")
                } catch {
                    break
                }
                jobs.update(job, completed: index + 1, total: items.count)
            }

            if let workspace, let first = files.first {
                await workspace.addAndWait(files, preservingOrder: true)
                // From Batch, imported files join the selection and the current file stays.
                if selectsImported { workspace.batchSelection.formUnion(files) }
                if workspace.page == startPage && !selectsImported { workspace.select(first) }
            }
            let imported = "Imported \(files.count) of \(items.count) items from Photos."
            let summary = Task.isCancelled ? "Import stopped. " + imported : imported
            let detail = failures.isEmpty ? summary : ([summary] + failures.prefix(3)).joined(separator: "\n")
            importMessage = summary
            importFailures = failures
            let state: BackgroundJob.State = Task.isCancelled ? .cancelled : (failures.isEmpty ? .completed : .failed)
            jobs.finish(job, state: state, detail: detail)
            importing = false
            importTask = nil
            importJob = nil
        }
        jobs.setCancellation(job) { [weak self] in self?.cancelTransfer() }
    }

    func cancelImport(jobs: BackgroundJobs) {
        if let importJob { jobs.cancel(importJob) }
    }

    private func load(_ item: PhotosPickerItem, jobs: BackgroundJobs, job: UUID,
                      index: Int, total: Int) async throws -> PhotosTransfer? {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            let progress = item.loadTransferable(type: PhotosTransfer.self) { [weak self] result in
                Task { @MainActor in
                    guard let self, let pending = self.pendingTransfer, pending.id == id else { return }
                    self.pendingTransfer = nil
                    pending.continuation.resume(with: result)
                }
            }
            let observation = progress.observe(\.fractionCompleted) { [weak self] progress, _ in
                let fraction = progress.fractionCompleted
                guard fraction.isFinite, fraction >= 0 else { return }
                let percent = ((Double(index) + min(fraction, 1)) * 100 / Double(total)).rounded(.down)
                Task { @MainActor in
                    guard self?.pendingTransfer?.id == id else { return }
                    jobs.updateFraction(job, fraction: percent / 100)
                }
            }
            pendingTransfer = TransferRequest(id: id, progress: progress, observation: observation, continuation: continuation)
        }
    }

    private func cancelTransfer() {
        importTask?.cancel()
        guard let pending = pendingTransfer else { return }
        pendingTransfer = nil
        pending.progress.cancel()
        pending.continuation.resume(throwing: CancellationError())
    }

    static func canSave(_ url: URL) -> Bool { resource(for: url) != nil }

    private func enqueueSave(_ work: @escaping @MainActor () async -> Void) {
        let previous = saveQueueTail
        saveQueueTail = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    func save(_ url: URL, exportID: UUID, albumName: String? = nil, jobs: BackgroundJobs) {
        guard let resource = Self.resource(for: url), FileManager.default.isReadableFile(atPath: url.path) else { return }
        switch saves[exportID] {
        case .saving, .saved: return
        case .failed, nil: break
        }
        saves[exportID] = .saving
        let normalizedAlbum = Self.normalizedAlbumName(albumName)
        let job = jobs.start("Save to Photos", kind: .photos, detail: url.lastPathComponent)
        let action = "save ‘\(url.lastPathComponent)’ to Photos"
        enqueueSave { [weak self] in
            guard let self else { return }
            do {
                let message = try await Self.performSave(urls: [(url, resource)], albumName: normalizedAlbum)
                self.saves[exportID] = .saved
                jobs.finish(job, detail: message)
                jobs.settleFailure(doing: action)
            } catch {
                let failure = FailureText(doing: action, unaffected: "The exported file is unchanged.", error: error)
                self.saves[exportID] = .failed(failure.text)
                jobs.fail(job, with: failure)
            }
        }
    }

    func saveBatch(_ urls: [URL], groupID: UUID, albumName: String? = nil, jobs: BackgroundJobs) {
        let items = urls.compactMap { url -> (URL, PHAssetResourceType)? in
            guard let resource = Self.resource(for: url),
                  FileManager.default.isReadableFile(atPath: url.path) else { return nil }
            return (url, resource)
        }
        guard !items.isEmpty else { return }
        switch saves[groupID] {
        case .saving, .saved: return
        case .failed, nil: break
        }
        saves[groupID] = .saving
        let normalizedAlbum = Self.normalizedAlbumName(albumName)
        let job = jobs.start("Save All to Photos", kind: .photos,
                             detail: "\(items.count) \(items.count == 1 ? "item" : "items")")
        let others = items.count > 1 ? " and \(items.count - 1) more" : ""
        let action = "save ‘\(items[0].0.lastPathComponent)’\(others) to Photos"
        enqueueSave { [weak self] in
            guard let self else { return }
            do {
                let message = try await Self.performSave(urls: items, albumName: normalizedAlbum)
                self.saves[groupID] = .saved
                jobs.finish(job, detail: message)
                jobs.settleFailure(doing: action)
            } catch {
                let failure = FailureText(doing: action, unaffected: "The exported files are unchanged.", error: error)
                self.saves[groupID] = .failed(failure.text)
                jobs.fail(job, with: failure)
            }
        }
    }

    private static func normalizedAlbumName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func performSave(urls: [(URL, PHAssetResourceType)], albumName: String?) async throws -> String {
        let label = urls.count == 1 ? urls[0].0.lastPathComponent : "\(urls.count) items"
        if let albumName {
            var rwStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if rwStatus == .notDetermined {
                rwStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            }
            if rwStatus == .authorized || rwStatus == .limited {
                let fetchOptions = PHFetchOptions()
                fetchOptions.predicate = NSPredicate(format: "title = %@", albumName)
                let existingAlbum = PHAssetCollection.fetchAssetCollections(
                    with: .album,
                    subtype: .albumRegular,
                    options: fetchOptions
                ).firstObject
                try await PHPhotoLibrary.shared().performChanges {
                    var placeholders: [PHObjectPlaceholder] = []
                    placeholders.reserveCapacity(urls.count)
                    for (url, resource) in urls {
                        let asset = PHAssetCreationRequest.forAsset()
                        let options = PHAssetResourceCreationOptions()
                        options.originalFilename = url.lastPathComponent
                        options.shouldMoveFile = false
                        asset.addResource(with: resource, fileURL: url, options: options)
                        if let placeholder = asset.placeholderForCreatedAsset {
                            placeholders.append(placeholder)
                        }
                    }
                    if let existingAlbum,
                       let albumChange = PHAssetCollectionChangeRequest(for: existingAlbum) {
                        albumChange.addAssets(placeholders as NSArray)
                    } else {
                        let created = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName)
                        created.addAssets(placeholders as NSArray)
                    }
                }
                return "Added \(label) to Photos album “\(albumName)”."
            }
            // Fall back cleanly to .addOnly Recents if full library access for named albums was declined.
            var addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if addStatus == .notDetermined {
                addStatus = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            }
            guard addStatus == .authorized || addStatus == .limited else {
                throw LuttyError.message("Allow Lutty to add photos in System Settings, then try again.")
            }
            try await addAssetsOnly(urls)
            return "Saved \(label) to Recents (Photos library access for album “\(albumName)” was declined)."
        }

        // Default Recents path: strictly .addOnly authorization (zero read access to user's Photos library).
        var permission = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if permission == .notDetermined {
            permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard permission == .authorized || permission == .limited else {
            throw LuttyError.message("Allow Lutty to add photos in System Settings, then try again.")
        }
        try await addAssetsOnly(urls)
        return "Added \(label) to Photos."
    }

    private static func addAssetsOnly(_ urls: [(URL, PHAssetResourceType)]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            for (url, resource) in urls {
                let asset = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = url.lastPathComponent
                options.shouldMoveFile = false
                asset.addResource(with: resource, fileURL: url, options: options)
            }
        }
    }

    private static func resource(for url: URL) -> PHAssetResourceType? {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "tif", "tiff", "heic", "heif", "hif": .photo
        case "mov", "mp4", "m4v": .video
        default: nil
        }
    }
}

struct PhotosImportControl<Leading: View>: View {
    @ObservedObject private var photos: PhotosWorkspace
    @StateObject private var picker = Picker()
    let workspace: Workspace
    /// Adds the imported files to the selection, as Batch's Selection section does.
    let selectsImported: Bool
    let leading: Leading

    private final class Picker: ObservableObject {
        @Published var presented = false
        @Published var selection: [PhotosPickerItem] = []
    }

    init(workspace: Workspace, selectsImported: Bool = false, @ViewBuilder leading: () -> Leading) {
        self.workspace = workspace
        self.selectsImported = selectsImported
        self.leading = leading()
        _photos = ObservedObject(wrappedValue: workspace.photos)
    }

    var body: some View {
        let failures = photos.importFailures
        VStack(alignment: .leading, spacing: 5) {
            LuttyFlowLayout(spacing: 8, rowSpacing: 6) {
                leading
                LuttyIconButton(title: "Import from Photos…", systemImage: "photo.on.rectangle.angled",
                                detail: "Choose photos and videos from your Photos library. Lutty copies them, so the "
                                    + "originals stay as they are.", showsTitle: true) {
                    picker.presented = true
                }
                .disabled(photos.importing)
                if photos.importing {
                    LuttyIconButton(
                        title: "Cancel Import",
                        systemImage: "xmark",
                        detail: "Stop copying the remaining items from Photos. Items already copied stay.",
                        showsTitle: true
                    ) {
                        photos.cancelImport(jobs: workspace.jobs)
                    }
                } else if FileManager.default.fileExists(atPath: photos.store.directory.path) {
                    LuttyIconButton(title: "Open Photos Imports", systemImage: "folder",
                                    detail: "Browse the media already copied from Photos.", showsTitle: true) {
                        workspace.openFolder(photos.store.directory)
                    }
                }
            }
            if let message = photos.importMessage {
                Text(message).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !failures.isEmpty {
                DisclosureGroup("\(failures.count) Import Errors") {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(failures.indices, id: \.self) { index in
                                Text(failures[index]).font(LuttyTheme.secondaryFont)
                            }
                        }
                    }
                    .frame(maxHeight: 120)
                }
            }
        }
        .photosPicker(isPresented: $picker.presented, selection: $picker.selection,
                      maxSelectionCount: MediaFiles.limit, selectionBehavior: .ordered,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current,
                      photoLibrary: .shared())
        .onChange(of: picker.selection) { _, selection in
            guard !selection.isEmpty else { return }
            photos.importItems(selection, workspace: workspace, selectsImported: selectsImported)
            picker.selection = []
        }
    }
}

struct PhotosExportActions<Leading: View>: View {
    @ObservedObject var photos: PhotosWorkspace
    let url: URL
    let exportID: UUID
    let jobs: BackgroundJobs
    @ViewBuilder let leading: () -> Leading

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                leading()
                if PhotosWorkspace.canSave(url) {
                    switch photos.saves[exportID] {
                    case .saving:
                        Label("Saving to Photos…", systemImage: "photo.badge.arrow.down")
                            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    case .saved:
                        Label("Added to Photos", systemImage: "checkmark")
                            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    case .failed, nil:
                        LuttyIconButton(title: "Save to Photos", systemImage: "photo.badge.arrow.down",
                                        detail: "Add this exported file to your Photos library.",
                                        showsTitle: true, action: save)
                            .disabled(!FileManager.default.isReadableFile(atPath: url.path))
                    }
                }
            }
            if case let .failed(message) = photos.saves[exportID] {
                Text(message).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func save() {
        photos.save(url, exportID: exportID, albumName: LuttySettings.shared.photosDestinationAlbum, jobs: jobs)
    }
}
