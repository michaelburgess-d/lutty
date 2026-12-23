import Foundation
import LuttyCore

/// Sending from the finishing screen, through the ordinary export queue.
@MainActor
extension Workspace {
    /// Where the exports go: the project's folder for them, or the one the person chose.
    func finishFolder(for photo: URL) -> URL { exportDirectory ?? defaultExportDirectory(for: photo, batch: false) }

    /// Queues `photos` for `destination` as one export, and returns its jobs. It takes no files from the Export tab and
    /// changes nothing there. `auto` gives a measurement that is known already.
    func exportFinished(_ photos: [URL], to destination: FinishDestination, auto: (URL, Grade) -> AutoAdjustment?) -> Set<UUID>? {
        finishPendingRetouchCommits()
        let models = modelPreflightReport(for: photos)
        let ready = photos.filter { !models.blockedFileIDs.contains($0.standardizedFileURL.path) }
        guard !models.isFullyBlocked, !ready.isEmpty else {
            finish.say(models.headerSummary ?? "These photos need an on-device model first.")
            return nil
        }
        // Location stays out unless the project says otherwise.
        var settings: [String: String] = exportLocation ? [:] : ["stripGPS": "true"]
        if !exportIncludeMetadata { settings["includeMetadata"] = "false" }
        var names = ExportNames(reserving: reservedExportDestinations), folders: Set<URL> = [], jobs: [AppExportJob] = []
        for photo in ready {
            var grade = resolvedGrade(for: photo)
            let presetID = destination.preset(for: grade.finishCrop)
            guard let preset = ExportTarget(rawValue: presetID),
                  let format = (try? ProductionExport.outputExtensions(source: photo, preset: presetID, settings: settings))?.first else { continue }
            let folder = finishFolder(for: photo)
            if folders.insert(folder).inserted {
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    succeeded(doing: "create the export folder")
                } catch {
                    let failure = FailureText(doing: "create the export folder", unaffected: "Nothing was exported.", error: error)
                    report(failure)
                    finish.say(failure.text)
                    return nil
                }
            }
            grade.autoAdjustment = auto(photo, grade)
            // A crop lands on whole pixels, so it can miss a post's exact shape by one. Filling the frame leaves no black
            // line there. The crop in use counts, and not an older one saved for the same shape.
            let fills = preset.definition?.dimensions.height != nil
            if fills { grade.cropVariants = [:] }
            if grade.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) { grade.textTokenContext = textTokenContext(for: photo) }
            let name = photo.deletingPathExtension().lastPathComponent + "__" + ProductionExport.presetFilenameSlug(presetID)
            jobs.append(AppExportJob(source: photo, destination: names.allocate(folder.appending(path: "\(name).\(format)")), grade: grade,
                                     preset: preset, aspect: fills ? .set : .keep, location: exportLocation, settings: settings,
                                     writeCaptionSidecar: exportWriteCaptionSidecar))
        }
        guard !jobs.isEmpty else {
            finish.say("These photos can’t be exported.")
            return nil
        }
        queueExportRun(jobs, name: "\(jobs.count) \(jobs.count == 1 ? "photo" : "photos") · \(destination.title)")
        if ready.count < photos.count { finish.say("\(photos.count - ready.count) left out, because they need an on-device model.") }
        return Set(jobs.map(\.id))
    }
}
