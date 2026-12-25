import Foundation
import LuttyCamera
import LuttyCore
import Photos

/// Takes pictures from the camera to where they are wanted: finished files for a chat, a post or Photos, or checked
/// copies of the originals.
struct DeskDelivery: Sendable {
    typealias Fetch = @Sendable (@escaping @Sendable (Double) -> Void) async throws -> [URL]

    struct Job: Sendable {
        /// The card's entry, for remembering that it was dealt with. Nil for a shot that is not listed yet.
        var id: RollItem.ID?
        var name: String
        var recipe: DeskRecipe
        var taken: CameraClock?
        /// False when the item's only file is a RAW format Lutty cannot open (such as DNG).
        var canOpen: Bool = true
        /// The file that gives a good picture soonest.
        var quick: Fetch
        /// Copies every file of the shot into a folder.
        var copy: @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> [URL]
    }

    /// An imported file with the look it was chosen with.
    struct Import: Sendable {
        var file: URL
        var recipe: DeskRecipe
    }

    /// A finished photo or clip with its original and grade, for recording in the Shared list once delivery succeeds.
    struct Delivered: Sendable {
        var source: URL
        var output: URL
        var grade: Grade
        var lookToken: String?
    }

    struct Outcome: Sendable {
        var files: [URL] = []
        var delivered: [Delivered] = []
        var imports: [Import] = []
        var ids: [RollItem.ID] = []
        /// What went wrong with one of them, in plain words. The others were still delivered.
        var failure: String?
    }

    var jobs: [Job]
    var destination: DeskDestination
    var sourceCapabilities: SourceCapabilities = .sony
    var write: @Sendable (URL, Grade, QuickDelivery.Target, URL, GradeEngine) async throws -> URL

    func progressText(_ index: Int) -> String {
        let verb = destination.takesOriginals ? "Copying" : "Preparing"
        return jobs.count > 1 ? "\(verb) \(index + 1) of \(jobs.count)" : "\(verb) \(jobs.first?.name ?? "")"
    }

    /// Works through the jobs one after another, so the camera and the GPU serve one at a time.
    func run(progress: @escaping @MainActor @Sendable (String, Double?) -> Void) async -> Outcome {
        var outcome = Outcome()
        let engine = GradeEngine()
        do {
            let outbox = destination.takesOriginals ? nil : try DeskOutbox.standard.makeFolder()
            for (index, job) in jobs.enumerated() {
                try Task.checkCancellation()
                let text = progressText(index)
                await progress(text, nil)
                let report: @Sendable (Double) -> Void = { part in Task { await progress(text, part) } }
                do {
                    if let outbox {
                        let result = try await finish(job, into: outbox, engine: engine, report: report)
                        outcome.files.append(result.output)
                        outcome.delivered.append(result)
                        if let id = job.id { outcome.ids.append(id) }
                    } else {
                        if destination == .openInLutty, !job.canOpen {
                            outcome.failure = "\(job.name) is in a RAW format Lutty cannot open. Use Import to copy the file instead."
                            continue
                        }
                        let copied = try await job.copy(Self.importFolder(for: job.taken), report)
                        outcome.files += copied
                        if let best = Self.best(copied) {
                            let recipe = destination == .openInLutty ? try? await job.recipe.placed(on: best, engine: engine) : nil
                            outcome.imports.append(Import(file: best, recipe: recipe ?? job.recipe))
                            if let id = job.id { outcome.ids.append(id) }
                        } else if destination == .openInLutty {
                            outcome.failure = "\(job.name) was copied, but Lutty cannot open this kind of file."
                        } else if let id = job.id {
                            outcome.ids.append(id)
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let reason: String
                    if !sourceCapabilities.hasConnectionHelp, (error as? CameraError)?.isDisconnectedOrRemoved == true {
                        reason = "\(sourceCapabilities.sentenceSubject) was disconnected before copying finished. Reconnect it and try again."
                    } else {
                        reason = FailureText.cameraReason(for: error, doing: "deliver a picture from \(sourceCapabilities.subject)")
                    }
                    outcome.failure = jobs.count > 1 ? "\(job.name) failed: \(reason)" : reason
                }
            }
        } catch {
            if !FailureText.isCancellation(error) {
                outcome.failure = FailureText.cameraReason(for: error, doing: "prepare pictures from \(sourceCapabilities.subject)")
            }
        }
        return outcome
    }

    private func finish(_ job: Job, into folder: URL, engine: GradeEngine, report: @escaping @Sendable (Double) -> Void) async throws -> Delivered {
        guard job.canOpen else {
            throw LuttyError.message("\(job.name) is in a RAW format Lutty cannot open. Use Import to copy the file instead.")
        }
        guard let source = try await job.quick(report).first else { throw LuttyError.message("\(job.name) has no file Lutty can use.") }
        let placed = try await job.recipe.placed(on: source, engine: engine)
        let grade = placed.grade(input: await DeskPictures.input(for: source))
        let lookToken = placed.look.cube != nil ? placed.look.id : nil
        guard GradeEngine.isVideo(source) else {
            let output = try await write(source, grade, photoTarget, folder, engine)
            return Delivered(source: source, output: output, grade: grade, lookToken: lookToken)
        }
        let output = folder.appending(path: source.deletingPathExtension().lastPathComponent + ".mp4")
        try await ProductionExport.run(source: source, grade: grade, destination: output, preset: clipPreset, aspect: "keep",
                                       includeLocation: false, settings: [:]) { step in
            if case .encoding(let part) = step { report(part) }
        }
        return Delivered(source: source, output: output, grade: grade, lookToken: lookToken)
    }

    private var photoTarget: QuickDelivery.Target {
        switch destination {
        case .whatsApp: .whatsApp
        case .whatsAppHD: .whatsAppHD
        case .instagramPost: .instagramFeed
        case .instagramStory: .instagramStory
        case .share, .photos, .importFiles, .openInLutty: .fullSize
        }
    }

    /// Clips use the presets the Export tab offers.
    private var clipPreset: String {
        switch destination {
        case .whatsApp: "whatsapp"
        case .whatsAppHD: "youtube-1080p"
        case .instagramPost: "instagram-feed"
        case .instagramStory: "instagram-reel"
        case .share, .photos, .importFiles, .openInLutty: "high-def-video"
        }
    }

    // MARK: Import

    /// `camera.importFolder`, or Pictures/Lutty, with a folder for the day the picture was taken.
    static func importFolder(for taken: CameraClock?) -> URL {
        let chosen = SettingsStore.shared.optionalString(for: "camera.importFolder")
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
        let base = CameraDeskServices.pretendFolder ?? chosen
            ?? URL.picturesDirectory.appending(path: "Lutty", directoryHint: .isDirectory)
        let day = taken?.dayDescription ?? String(Date.now.ISO8601Format(.iso8601Date(timeZone: .current)).prefix(10))
        return base.appending(path: day, directoryHint: .isDirectory)
    }

    /// The RAW when there is one: the file with the most to work with.
    static func best(_ files: [URL]) -> URL? {
        files.first { $0.pathExtension.lowercased() == "arw" } ?? files.first { GradeEngine.isStill($0) || GradeEngine.isVideo($0) }
    }

    // MARK: Photos

    /// Adds files without reading the library, so macOS asks only for permission to add.
    static func saveToPhotos(_ files: [URL]) async throws {
        // A pretend camera leaves the real library alone.
        guard CameraDeskServices.pretendFolder == nil else { return }
        var permission = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if permission == .notDetermined { permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
        guard permission == .authorized || permission == .limited else {
            throw LuttyError.message("Allow Lutty to add photos in System Settings › Privacy & Security › Photos, then try again.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            for file in files {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = file.lastPathComponent
                PHAssetCreationRequest.forAsset().addResource(with: GradeEngine.isVideo(file) ? .video : .photo, fileURL: file,
                                                              options: options)
            }
        }
    }
}
