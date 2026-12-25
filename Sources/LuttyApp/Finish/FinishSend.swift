import Foundation
import LuttyCore

/// Sending from the finishing screen, through the ordinary export queue.
@MainActor
extension Workspace {
    /// Where the exports go: the project's folder for them, or the one the person chose.
    func finishFolder(for photo: URL) -> URL { exportDirectory ?? defaultExportDirectory(for: photo, batch: false) }

    /// Queues `list` as separate files for each of `destinations`, as the slides of a carousel, or both, in one export. It takes
    /// no files from the Export tab and changes nothing there. `auto` gives a measurement that is known already.
    func exportFinished(_ list: [URL], to destinations: Set<FinishDestination>, slides frame: CarouselFrame?,
                        auto: (URL, Grade) -> AutoAdjustment?) -> (files: Set<UUID>, slides: Set<UUID>, folder: URL?)? {
        finishPendingRetouchCommits()
        let models = modelPreflightReport(for: list)
        let ready = list.filter { !models.blockedFileIDs.contains($0.standardizedFileURL.path) }
        guard !models.isFullyBlocked, let first = ready.first else {
            finish.say(models.headerSummary ?? "These files need an on-device model first.")
            return nil
        }
        // Location stays out unless the project says otherwise.
        var settings: [String: String] = exportLocation ? [:] : ["stripGPS": "true"]
        if !exportIncludeMetadata { settings["includeMetadata"] = "false" }
        var folders: Set<URL> = []
        func make(_ folder: URL) -> Bool {
            guard folders.insert(folder).inserted else { return true }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                succeeded(doing: "create the export folder")
                return true
            } catch {
                let failure = FailureText(doing: "create the export folder", unaffected: "Nothing was exported.", error: error)
                report(failure)
                finish.say(failure.text)
                return false
            }
        }
        func job(_ source: URL, to output: URL, _ grade: Grade, preset: ExportTarget, fills: Bool, _ settings: [String: String],
                 kind: AppExportJob.GroupKind? = nil, folder: URL? = nil) -> AppExportJob {
            var grade = grade
            grade.autoAdjustment = auto(source, grade)
            // The crop in use counts, and not an older one saved for the same shape.
            if fills { grade.cropVariants = [:] }
            if grade.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) { grade.textTokenContext = textTokenContext(for: source) }
            return AppExportJob(source: source, destination: output, grade: grade, preset: preset, aspect: fills ? .set : .keep,
                                location: exportLocation, settings: settings, groupKind: kind, groupDirectory: folder,
                                writeCaptionSidecar: exportWriteCaptionSidecar)
        }

        var names = ExportNames(reserving: reservedExportDestinations), files: [AppExportJob] = [], slides: [AppExportJob] = []
        var bases: Set<URL> = []
        for destination in FinishDestination.allCases where destinations.contains(destination) {
            for source in ready {
                let grade = resolvedGrade(for: source)
                let chosen = destination.preset(for: grade.finishCrop, isVideo: GradeEngine.isVideo(source))
                let settings = settings.merging(chosen.settings) { $1 }
                guard let preset = ExportTarget(rawValue: chosen.id),
                      let format = (try? ProductionExport.outputExtensions(source: source, preset: chosen.id, settings: settings))?.first else { continue }
                var folder = finishFolder(for: source)
                bases.insert(folder)
                if destinations.count > 1 { folder.append(path: destination.folderName, directoryHint: .isDirectory) }
                guard make(folder) else { return nil }
                let name = source.deletingPathExtension().lastPathComponent + "__" + ProductionExport.presetFilenameSlug(chosen.id)
                files.append(job(source, to: names.allocate(folder.appending(path: "\(name).\(format)")), grade, preset: preset, fills: chosen.fills, settings,
                                 kind: .files))
            }
        }
        var folder: URL?
        if let frame, ready.count >= CarouselBatchPlan.minimumSlideCount {
            let name = Self.sanitisedExportStem(activeProject?.displayName, fallback: first.deletingPathExtension().lastPathComponent)
            let place = resolvedCarouselOutputFolder(for: first, preferredSubfolderName: "\(name)-carousel")
            let plan = CarouselBatchPlan.resolve(sources: Array(ready.prefix(CarouselBatchPlan.maximumSlideCount)), directory: place, options: CarouselBatchOptions(frame: frame),
                                                 reserving: reservedExportDestinations, extraSettings: settings)
            guard make(place) else { return nil }
            folder = place
            for slide in plan.slides {
                guard let preset = ExportTarget(rawValue: slide.preset) else { continue }
                let grade = resolvedGrade(for: slide.source)
                let made = CarouselBatchOptions.finishSlide(slide.source, grade, frame: frame, extraSettings: settings)
                slides.append(job(slide.source, to: slide.destination, grade, preset: preset, fills: made.fills, made.settings,
                                  kind: .carousel, folder: place))
            }
        }
        var jobs = files + slides
        guard !jobs.isEmpty else {
            finish.say("These files can’t be exported.")
            return nil
        }
        let makes: [FinishMake] = (files.isEmpty ? [] : [.files]) + (slides.isEmpty ? [] : [.carousel])
        let name = FinishWords.things(makes, count: files.count, noun: FinishScreen.noun(of: files.map(\.source)))
        if jobs.count > 1 {
            // One press is one thing, whatever it makes.
            let group = UUID(), common = bases.count == 1 ? bases.first : nil
            for index in jobs.indices {
                jobs[index].groupID = group
                jobs[index].groupName = slides.isEmpty ? "\(name) · \(FinishDestination.title(of: destinations))" : name.prefix(1).capitalized + name.dropFirst()
                if jobs[index].groupKind == .files { jobs[index].groupDirectory = common }
            }
        } else {
            jobs[0].groupKind = nil
        }
        queueExportRun(jobs, name: name)
        if ready.count < list.count { finish.say("\(list.count - ready.count) left out, because they need an on-device model.") }
        return (Set(files.map(\.id)), Set(slides.map(\.id)), folder)
    }
}
