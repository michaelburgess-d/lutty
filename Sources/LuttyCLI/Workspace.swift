import CoreGraphics
import Darwin
import Foundation
import LuttyCore
import LuttyComposite
import LuttyProject

struct Decision: Codable, Equatable {
    var input: String
    var look: String?
    var lookLink: UUID?
    var strength = 1.0
    var crop = "original"
    var rectangle: [Double]?
    var customCropRatio: Double?
    var cropVariants: [String: [Double]]?
    var geometry: PictureGeometry?
    var stabilisation: StabilisationSettings?
    var clipMotion: ClipMotion?
    var videoFX: [VideoFXSpan]?
    var auto = "default"
    var autoBias: AutoBias?
    var autoBiasBaseline: PictureAdjustments?
    var shotMatch: ShotMatchLayer?
    var inputLut: String?
    var rendering: String?
    var picture: PictureAdjustments?
    var retouch: [RetouchSpot]?
    var retouchOperations: [RetouchOperation]?
    var styleLayers: [StyleLayerDecision]?
    var textOverlays: [TextOverlay]?
    var timeline: TimelineEdits?
    var shotGrades: ShotGrades?
    var audio: AudioEdits?
    var pictureReplacements: [PictureReplacement]?
    var reelCover: ReelCover?

    /// The default decision for an unedited file. A video takes its camera log tag (Apple Log) once
    /// `CameraTagIngest` has read it, then the bundled-sample names, as the app's viewer does.
    init(file: String) {
        input = PreviewMedia.defaultInput(for: URL(fileURLWithPath: file), inherited: nil).rawValue
    }

    func grade(library: [URL] = []) throws -> Grade {
        var grade = Grade()
        if let look {
            if let stock = StockLook(rawValue: look) {
                grade.look = Cube(stock: stock)
            } else {
                let style = try StyleLoader.load(URL(fileURLWithPath: look), library: library)
                grade.look = style
                grade.layerStyles[look] = style
            }
        }
        if let inputLut {
            let style = try grade.layerStyles[inputLut] ?? StyleLoader.load(URL(fileURLWithPath: inputLut), library: library)
            grade.technicalLook = style
            grade.layerStyles[inputLut] = style
        }
        grade.autoMode = AutoMode(rawValue: auto) ?? .folderDefault
        grade.autoBias = autoBias
        grade.shotMatch = shotMatch
        grade.retouch = retouch ?? []
        grade.retouchOperations = retouchOperations ?? []
        grade.input = InputProfile(rawValue: input) ?? .display
        grade.rendering = rendering.flatMap(LogRendering.init(rawValue:)) ?? .standard
        grade.strength = strength
        grade.lookLink = lookLink
        if let named = FrameCrop(rawValue: crop == "original" ? "Original" : crop) {
            grade.crop = named
        } else if let ratio = FrameCrop.parseRatio(crop) {
            grade.crop = .custom
            grade.customCropRatio = ratio
        } else {
            grade.crop = .original
        }
        if let customCropRatio { grade.customCropRatio = customCropRatio }
        if let rectangle, rectangle.count == 4 {
            grade.cropRectangle = CGRect(x: rectangle[0], y: rectangle[1], width: rectangle[2], height: rectangle[3])
        }
        if let cropVariants {
            for (key, values) in cropVariants where values.count == 4 {
                let rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
                if CropGeometry.isValid(rect) { grade.cropVariants[key] = rect }
            }
        }
        grade.geometry = geometry ?? PictureGeometry()
        grade.stabilisation = stabilisation ?? StabilisationSettings()
        grade.clipMotion = clipMotion ?? ClipMotion()
        grade.videoFX = videoFX ?? []
        grade.picture = picture ?? PictureAdjustments()
        grade.styleLayers = styleLayers ?? []
        for key in Set(grade.styleLayers.compactMap(\.styleKey))
            where StockLook(rawValue: key) == nil && grade.layerStyles[key] == nil {
            grade.layerStyles[key] = try StyleLoader.load(URL(fileURLWithPath: key), library: library)
        }
        grade.textOverlays = textOverlays ?? []
        grade.timeline = timeline ?? TimelineEdits()
        grade.shotGrades = shotGrades ?? ShotGrades()
        grade.audio = audio ?? AudioEdits()
        grade.pictureReplacements = pictureReplacements ?? []
        grade.reelCover = reelCover
        return grade
    }
}

struct Look: Codable {
    let path: String
    let title: String
    let status: String
    let reason: String?
    var role: String? = nil
    var gamut: String? = nil
    var applied: [String]? = nil
    var skipped: [String]? = nil
    var approximated: [String]? = nil
    /// Neutral-ramp summary for table LUTs.
    var analysis: String? = nil
    /// "input" when the ramp looks like a log-to-display transform, otherwise "creative".
    var suggestedRole: String? = nil
    var warnings: [String]? = nil
}

struct WorkspaceState: Codable {
    var folder: String?
    var recentFolders: [String]?
    var folderDefaults: [String: AdditionalCommands.Defaults]?
    var inheritedDefaults: [String: AdditionalCommands.Defaults]?
    /// Camera log tags by file, with the file revision each was read from (`CameraTagIngest`).
    var cameraLogTags: [String: PreviewMedia.CameraLogTags.Record]?
    /// True for a state hydrated from a project package. Not stored.
    var isProject = false
    /// Saved place names keyed by rounded cluster-centre coordinates (`MediaPlaces.RoundedCoordinate.storageKey`).
    var placeNames: [String: String]?
    var styleURLs: [URL] { looks.filter { $0.status != "unsupported" }.map { URL(fileURLWithPath: $0.path) } }
    var files: [String] = []
    /// Files added one by one rather than by opening `folder`. Opening another folder keeps them.
    var dropped: [String] = []
    /// Files taken out of the project. Reading a folder leaves them out; adding one brings it back.
    var removed: [String]?
    var selected: [String] = []
    var current: String?
    var looks: [Look] = []
    var decisions: [String: Decision] = [:]
    var history: WorkspaceHistory?
    // Staged under the project lock. Only the history entries go into the journal.
    var spatialChanges: [SpatialChange] = []
    var momentsByFile: [String: ClipMoments]?
    var enhanceByFile: [String: EnhanceRecord]?
    var marks: [String: MediaMark]?
    /// What the camera wrote in each photo, by file. A photo with an entry is never read again.
    var cameraFacts: [String: CameraFacts]?
    /// Per-item Instagram caption and alt-text notes (plan 88), independent of visual `decisions`.
    var postNotes: [String: PostNotes]?
    /// Named copies of each file's earlier edits, newest first.
    var editSnapshots: [String: [EditSnapshot]]?
    /// The second versions of files, by the path that stands for each. Only a project has any.
    var virtualCopies: [String: VirtualCopy]?
    /// Custom Profile Grid drag order keyed by folder path (plan 86).
    var profileGridOrder: [String: [String]]?
    /// Per-camera clock offsets in seconds, keyed by normalised camera identity.
    var cameraClocks: [String: Double]?
    var filter = Filter()
    var view = ViewState()
    var transport = Transport()
    var stream: StreamState? = nil
    var compositeProject: CompositeProject? = nil
    var recordAttachments: RecordAttachmentsState? = nil
    var jobs: [Job] = []
    var pausedExportVolumes: Set<String>?
    /// Saved quick export configuration. A malformed value falls back to nil rather than failing the workspace.
    @LossyOptional private var storedLastExport: QuickExportConfiguration? = nil
    var lastExport: QuickExportConfiguration? {
        get { storedLastExport }
        set { storedLastExport = newValue }
    }

    enum CodingKeys: String, CodingKey {
        case folder, files, dropped, removed, selected, current, looks, decisions, history, momentsByFile, filter, view, transport, jobs
        case recentFolders, folderDefaults, inheritedDefaults, pausedExportVolumes, marks, cameraLogTags, enhanceByFile, placeNames
        case postNotes, editSnapshots, virtualCopies, profileGridOrder, cameraClocks, cameraFacts, stream, compositeProject, recordAttachments
        case storedLastExport = "lastExport"
    }

    struct Filter: Codable {
        var kind = "all"
        var search = ""
        var sort = "name"
        var mark: MediaMark?

        var library: LibraryFilter {
            LibraryFilter(search: search, kind: LibraryFilter.Kind(rawValue: kind) ?? .all, mark: mark)
        }

        mutating func update(_ command: Invocation, includeSort: Bool = true) throws {
            if let value = command["kind"] {
                kind = try command.choice(value, from: ["all", "still", "video"], label: "kind")
            }
            if includeSort, let value = command["sort"] {
                sort = try command.choice(value, from: ["name", "modified"], label: "sort")
            }
            if let value = command["search"] { search = value }
            if let value = command["mark"] {
                _ = try command.choice(value, from: ["all"] + MediaMark.allCases.map(\.rawValue), label: "mark")
                mark = MediaMark(rawValue: value)
            }
        }
    }

    struct ViewState: Codable {
        var page = "media"
        /// Active subtab when `page == "record"` (`capture`, `composite`, or `stream`).
        var recordSection: String?
        var previewMode: PreviewMode?
        var previewGallery: PreviewGallery?
        /// The layout preferences the CLI reports and tests set. Absent means the defaults, with the selector the
        /// legacy `previewGallery` stands for. Read it through `layoutPreferences`.
        var layout: LayoutPreferences?
        /// The Multi preview's page, one-based. Clamped to the selection when reported.
        var multiPage: Int?
        var zoom = 1.0
        var zoomMode: String?
        var pan = [0.0, 0.0]
        /// Whether Inspector was auto-revealed on arrival to an inspector-only tab (`UX-289`).
        var inspectorAutoRevealed: Bool?
        /// Optional per-visit lanes override while on a surface whose lanes start hidden (`UX-020`).
        var surfaceLanesOverride: Bool?

        private enum CodingKeys: String, CodingKey {
            case page, recordSection, previewMode, previewGallery, layout, multiPage, zoom, zoomMode, pan
            case inspectorAutoRevealed, surfaceLanesOverride
        }

        init() {}

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            page = Self.page(named: try values.decode(String.self, forKey: .page))
            recordSection = try values.decodeIfPresent(String.self, forKey: .recordSection)
            previewMode = try values.decodeIfPresent(PreviewMode.self, forKey: .previewMode)
            previewGallery = try values.decodeIfPresent(PreviewGallery.self, forKey: .previewGallery)
            // Layout is a preference: an unreadable value falls back to the defaults rather than failing the workspace.
            layout = (try? values.decodeIfPresent(LayoutPreferences.self, forKey: .layout)) ?? nil
            multiPage = (try? values.decodeIfPresent(Int.self, forKey: .multiPage)) ?? nil
            zoom = try values.decode(Double.self, forKey: .zoom)
            zoomMode = try values.decodeIfPresent(String.self, forKey: .zoomMode)
            pan = try values.decode([Double].self, forKey: .pan)
            inspectorAutoRevealed = (try? values.decodeIfPresent(Bool.self, forKey: .inspectorAutoRevealed)) ?? nil
            surfaceLanesOverride = (try? values.decodeIfPresent(Bool.self, forKey: .surfaceLanesOverride)) ?? nil
        }

        static let editorPages = WorkspaceSurface.stagePages
        static let pages = WorkspaceSurface.allPages
        static let recordSections = ["capture", "composite", "stream"]
        /// Other names `view page` and `ui screenshot --page` accept: Styles is `looks`, and the former Workflows
        /// page is now part of the Workflows page named `automation`.
        static let pageAliases = ["styles": "looks", "workflows": "automation", "changelog": "updates"]

        static func page(named name: String) -> String { pageAliases[name] ?? name }

        mutating func navigate(to destination: String) {
            guard page != destination else { return }
            previewMode = nil
            surfaceLanesOverride = nil
            let transition = WorkspaceNavigationReducer.inspectorTransition(
                from: page,
                to: destination,
                inspectorShown: layoutPreferences.inspector,
                inspectorAutoRevealed: inspectorAutoRevealed == true
            )
            if transition.inspectorChanged {
                updateLayout { $0.setShown(transition.inspectorShown, .inspector) }
            }
            inspectorAutoRevealed = transition.inspectorAutoRevealed ? true : nil
            page = destination
        }

        mutating func setFullscreen(_ show: Bool) {
            if show && !Self.editorPages.contains(page) { navigate(to: "media") }
            previewMode = show ? .fullscreen : nil
        }

        /// The effective layout preferences. A workspace from before layout preferences keeps its gallery.
        var layoutPreferences: LayoutPreferences {
            guard let layout else { return LayoutPreferences(gallery: previewGallery) }
            return layout.normalized()
        }

        /// The legacy gallery the selector stands for: the selector's own for the strip and rows, otherwise the
        /// last gallery chosen.
        var gallery: PreviewGallery {
            layoutPreferences.selector.gallery ?? previewGallery ?? .filmstrip
        }

        /// Changes the layout preferences and keeps the legacy gallery in step with a strip or rows selector.
        mutating func updateLayout(_ change: (inout LayoutPreferences) -> Void) {
            var preferences = layoutPreferences
            change(&preferences)
            layout = preferences.normalized()
            if let gallery = preferences.selector.gallery { previewGallery = gallery }
        }

        mutating func resetLayout() {
            var preferences = layoutPreferences
            preferences.reset()
            layout = preferences
            previewGallery = nil
            multiPage = nil
            inspectorAutoRevealed = nil
            surfaceLanesOverride = nil
        }
    }

    struct Transport: Codable {
        var time = 0.0
        var speed = 1.0
        var playing = false
    }

    struct StreamState: Codable, Equatable {
        var onAir = false
        var width = 1920
        var height = 1080
        var preset = "full-hd"
        var fps = 30
        var showSafeArea = false
        var pointerGuard = true
        var recordToo = false
        var connectApp = "zoom"
        var outputMode = "automatic"

        var formatted: String { "\(width)×\(height)" }
    }

    struct RecordAttachmentsState: Codable, Equatable {
        var background: String? = nil
        var content1: String? = nil
        var content2: String? = nil
        var overlays: [String] = []
    }

    struct Job: Codable {
        var id = UUID().uuidString
        let file: String
        var output: String
        var status: String
        var error: String?
        var metadata: [String: String]?
        var recipe: ExportRecipe?
        var stagedIdentity: String?
        var publicationDestination: String?
        // An explicit retry may probe the paused volumes it needs.
        var spaceRetryVolumes: Set<String>?
        /// Multi-slide outputs for a panoramic carousel split job. Nil for single-output exports.
        var carouselSplitOutputs: [String]?
        /// The check of each output, in the same order.
        var deliveries: [DeliveryRecord]?
        var groupID: String? = nil
        var groupName: String? = nil
        /// Saved to `state.lastExport` when this job finishes, so failed or queued runs never overwrite it early.
        var pendingLastExport: QuickExportConfiguration? = nil
        /// The project the export came from, for the Shared list.
        var projectID: UUID? = nil
        var projectPath: String? = nil
        /// When it was asked for, or retried, in seconds since the reference date.
        var requestedAt: TimeInterval? = Date().timeIntervalSinceReferenceDate
    }

    static func path(_ value: String) -> String { CanonicalPath.standardized(value) }

    /// `path` for finding a saved media item. Foundation drops the /private prefix of the system folders only
    /// while the file exists, so an item that has gone missing would no longer match its own path.
    static func mediaPath(_ value: String) -> String {
        CanonicalPath.normalizedMediaPath(value)
    }

    func item(_ path: String? = nil) throws -> String {
        guard let path else {
            guard let current, files.contains(current) else {
                throw CLIError.failed("E_MEDIA", "Select a media item in the workspace.")
            }
            return current
        }
        if let matched = CanonicalPath.match(path, in: files) { return matched }
        throw CLIError.failed("E_MEDIA", "Select a media item in the workspace.")
    }

    /// `item(_:)` for many paths.
    func items(_ paths: [String]) throws -> [String] {
        let library = Set(files)
        return try paths.map {
            let file = Self.path($0)
            return library.contains(file) ? file : try item($0)
        }
    }

    func video() throws -> URL {
        let url = URL(fileURLWithPath: try item())
        guard GradeEngine.isVideo(url) else { throw CLIError.failed("E_MEDIA", "Select a video first.") }
        return url
    }

    func decision(_ file: String) -> Decision { decisions[file] ?? AdditionalCommands.defaultDecision(file, state: self) }

    func moments(for file: String) -> ClipMoments {
        momentsByFile?[file] ?? ClipMoments()
    }

    mutating func setMoments(_ moments: ClipMoments, for file: String) {
        var updated = momentsByFile ?? [:]
        updated[file] = moments.moments.isEmpty ? nil : moments
        momentsByFile = updated.isEmpty ? nil : updated
    }

    func enhanceRecord(for file: String) -> EnhanceRecord { enhanceByFile?[file] ?? EnhanceRecord() }

    mutating func setEnhanceRecord(_ record: EnhanceRecord, for file: String) {
        var records = enhanceByFile ?? [:]
        records[file] = record.isEmpty ? nil : record
        enhanceByFile = records.isEmpty ? nil : records
    }

    func mark(for file: String) -> MediaMark { marks?[file] ?? .unmarked }

    /// Marks pictures. A mark on a RAW covers the JPEG that is the same picture.
    mutating func setMark(_ mark: MediaMark, files: [String]) {
        let pairs = picturePairs
        for file in files {
            setMarkOfFile(mark, file)
            if let mate = pairs.mate(of: Self.url(file)) { setMarkOfFile(mark, mate.path) }
        }
    }

    /// Marks one file by itself, as undo needs.
    mutating func setMarkOfFile(_ mark: MediaMark, _ file: String) {
        if marks == nil { marks = [:] }
        marks?[file] = mark == .unmarked ? nil : mark
    }

    func postNotes(for file: String) -> PostNotes {
        postNotes?[file] ?? PostNotes()
    }

    func snapshots(for file: String) -> [EditSnapshot] { editSnapshots?[file] ?? [] }

    mutating func setSnapshots(_ snapshots: [EditSnapshot], for file: String) {
        var updated = editSnapshots ?? [:]
        updated[file] = snapshots.isEmpty ? nil : snapshots
        editSnapshots = updated.isEmpty ? nil : updated
    }

    mutating func setPostNotes(_ notes: PostNotes, for file: String) {
        var updated = postNotes ?? [:]
        updated[file] = (notes.caption.isEmpty && notes.altText.isEmpty) ? nil : notes
        postNotes = updated.isEmpty ? nil : updated
    }

    var profileGridOrderKey: String {
        folder ?? "__session__"
    }

    var profileGridFiles: [String] {
        let urls = multiPreviewFiles.map { URL(fileURLWithPath: $0) }
        return ProfileGridLayout.ordered(urls, customOrder: profileGridOrder?[profileGridOrderKey]).map(\.path)
    }

    var savedPlaceNames: MediaPlaces.SavedNames { MediaPlaces.SavedNames(placeNames) }

    mutating func setSavedPlaceNames(_ savedNames: MediaPlaces.SavedNames) {
        placeNames = savedNames.persistedDictionary
    }

    mutating func select(_ files: [String], extend: Bool = false) {
        if !extend { selected = [] }
        let pairs = picturePairs
        let files = pairs.isEmpty ? files : files.map { pairs.shown(Self.url($0)).path }
        var seen = Set(selected)
        for file in files where seen.insert(file).inserted { selected.append(file) }
        activate(files.last)
    }

    /// Change the preview without changing library membership.
    mutating func activate(_ file: String?) {
        if current != file {
            current = file
            view.zoom = 1
            view.zoomMode = "fit"
            view.pan = [0, 0]
            transport.time = 0
            transport.playing = false
        }
    }

    mutating func open(_ path: String, recursive: Bool) throws {
        let root = URL(fileURLWithPath: path)
        // Before the first folder, every file was added by itself.
        let added = folder == nil ? files : dropped
        let hidden = Set(removed ?? [])
        let found = try MediaFiles.scan(root, recursive: recursive).map(\.path).filter { !hidden.contains($0) }
        let known = Set(found)
        files = found + added.filter { !known.contains($0) }
        folder = root.standardizedFileURL.path
        dropped = added
        select(Array(files.prefix(1)))
        AdditionalCommands.recordFolder(in: &self)
    }

    mutating func add(_ paths: [String], drop: Bool) throws {
        let urls = paths.map { URL(fileURLWithPath: Self.path($0)) }
        let folders = try urls.filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
        if drop, folders.count > 1 { throw CLIError.usage("Drop one workspace folder at a time.") }
        if drop, let root = folders.first { try open(root.path, recursive: false) }
        var additions = try urls.flatMap { url in
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return [url] }
            let media = try MediaFiles.scan(url)
            return try drop ? media + Self.lookFiles(in: url).filter { !MediaFiles.isMedia($0) } : media
        }
        let lookPaths = drop ? additions.filter {
            Self.lookExtensions.contains($0.pathExtension.lowercased()) && !MediaFiles.isMedia($0)
        }.map(\.path) : []
        if drop, !lookPaths.isEmpty {
            let looks = Set(lookPaths)
            additions.removeAll { looks.contains($0.path) }
        }
        // Dropping a folder opens it, which doesn't bring back what was taken out of the project.
        var takenOut = Set(removed ?? [])
        if drop, !folders.isEmpty, !takenOut.isEmpty {
            let individual = Set(urls.map(\.path))
            additions.removeAll { takenOut.contains($0.path) && !individual.contains($0.path) }
        }
        let existingFiles = files
        var known = Set(files)
        var addedFiles: [String] = []
        for url in additions {
            guard MediaFiles.isMedia(url) else {
                throw CLIError.failed("E_MEDIA", "Unsupported media item \(url.itemName).")
            }
            let path = url.path
            if takenOut.remove(path) != nil { removed?.removeAll { $0 == path } }
            if known.insert(path).inserted {
                files.append(path)
                addedFiles.append(path)
                if folder != nil { dropped.append(path) }
            }
        }
        if !addedFiles.isEmpty && !existingFiles.isEmpty {
            unlinkStaleReturningLooks(for: addedFiles, existing: existingFiles)
        }
        AdditionalCommands.recordMedia(additions.map(\.path), in: &self)
        let firstTarget = additions.first?.path ?? files.first
        if let firstTarget, current == nil || (drop && !additions.isEmpty) { select([firstTarget]) }
        if !lookPaths.isEmpty, let look = try importLooks(lookPaths).last, look.status == "ready", let current {
            let before = self
            var grade = decision(current)
            grade.look = look.path
            decisions[current] = grade
            spreadLinkedLooks(from: before, changedFiles: [current])
        }
    }

    func filtered(using override: Filter? = nil) -> [String] {
        let filter = override ?? self.filter
        // The app's one library filter: Media, Batch and the tray list the same files.
        let library = filter.library
        let byDate = filter.sort == "modified"
        // Read each name and date once. The comparator runs about twelve times per file in a full library.
        let candidates = pictures.compactMap { file -> (path: String, name: String, modified: Date?)? in
            let url = URL(filePath: file, directoryHint: .notDirectory)
            let name = url.itemName
            guard library.matches(name: name, isVideo: GradeEngine.isVideo(url), mark: mark(for: file)) else { return nil }
            guard byDate else { return (file, name, nil) }
            let values = try? url.mediaFile.resourceValues(forKeys: [.contentModificationDateKey])
            return (file, name, values?.contentModificationDate ?? .distantPast)
        }
        return candidates.sorted { left, right in
            if let a = left.modified, let b = right.modified, a != b { return a > b }
            let order = left.name.localizedStandardCompare(right.name)
            return order == .orderedSame ? left.path < right.path : order == .orderedAscending
        }.map { $0.path }
    }

    private static let lookExtensions = Cube.supportedExtensions.union(["icc", "look", "drx"])

    private static func lookFiles(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { lookExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    mutating func importLooks(_ paths: [String], role: String = "creative", gamut: String? = nil) throws -> [Look] {
        var results: [Look] = []
        let files = try paths.flatMap { path in
            let url = URL(fileURLWithPath: Self.path(path))
            return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true ? Self.lookFiles(in: url) : [url]
        }
        let library = styleURLs + files
        for url in files {
            let path = url.path
            let kind = url.pathExtension.lowercased()
            let title = url.deletingPathExtension().lastPathComponent
            let entry: Look
            if Cube.supportedExtensions.contains(kind) {
                do {
                    let cube = try Cube(file: url, library: library)
                    guard role != "input" || cube.canBeTechnical else {
                        throw LuttyError.message("Input styles require a .cube, .3dl, Hald .png, .clf, or .ctf transform.")
                    }
                    var warnings = cube.analysis?.warnings ?? []
                    if let analysis = cube.analysis {
                        if role == "input" && !analysis.suggestsInputTransform {
                            warnings.append("The neutral ramp does not look like a log-to-display transform.")
                        } else if role != "input" && analysis.suggestsInputTransform {
                            warnings.append("The neutral ramp looks like a log-to-display transform; "
                                + "import it with --role input to use it as an input transform.")
                        }
                    }
                    entry = Look(path: path, title: cube.title, status: cube.status, reason: nil,
                                 role: role, gamut: gamut, applied: cube.applied, skipped: cube.skipped,
                                 approximated: cube.approximated.isEmpty ? nil : cube.approximated,
                                 analysis: cube.analysis?.summary,
                                 suggestedRole: cube.analysis == nil ? nil : cube.suggestedRole,
                                 warnings: warnings.isEmpty ? nil : warnings)
                } catch {
                    entry = Look(path: path, title: title, status: "unsupported", reason: error.localizedDescription)
                }
            } else {
                entry = Look(path: path, title: title, status: "unsupported", reason: "Unsupported style extension .\(kind).")
            }
            looks.removeAll { $0.path == path }
            looks.append(entry)
            results.append(entry)
        }
        return results
    }

    func look(_ name: String) throws -> Look {
        if let exact = looks.first(where: { $0.path == Self.path(name) }) { return exact }
        let matches = looks.filter { $0.title == name || URL(fileURLWithPath: $0.path).lastPathComponent == name }
        guard matches.count == 1, let match = matches.first else {
            throw CLIError.failed("E_LOOK", matches.isEmpty ? "Import a look named \(name) first." : "Use an absolute path for the look named \(name).")
        }
        return match
    }

    func creative(_ name: String) throws -> String? {
        if name == "original" || name == "natural" { return nil }
        if let stock = StockLook(rawValue: name) { return stock.rawValue }
        let item = try look(name)
        guard item.status != "unsupported", item.role != "input" else {
            throw CLIError.failed("E_LOOK", item.reason ?? "Choose a creative style.")
        }
        return item.path
    }

    /// The files the Multi preview shows: the selected files shown by the filter, then the ones it hides.
    var multiPreviewFiles: [String] {
        // The app's rule (and Make Reel's): shown files in their shown order, then selected files the filter hides.
        let library = Filter(kind: "all", search: "", sort: filter.sort, mark: nil)
        return LibrarySelection.ordered(Set(selected), shown: filtered(using: filter), library: filtered(using: library))
    }

    /// The Multi preview's grid for an area, or nil when the preview shows Single. As in the app, Picture with a
    /// current file edits one file on one canvas, and a current file outside the selection shows alone.
    /// `singleCanvasToolActive` adds the caller's own one-canvas tools, such as a crop draft.
    func multiPreview(in size: CGSize, singleCanvasToolActive: Bool = false) -> (MultiPreviewLayout, [String])? {
        let preferences = view.layoutPreferences
        let files = multiPreviewFiles
        let pictureEditing = (view.page == "picture" || view.page == "touchup") && current != nil
        guard WorkspaceSurface.resolved(page: view.page) == .stage,
              MultiPreviewLayout.isEffective(arrangement: preferences.arrangement, fileCount: files.count,
                                             singleCanvasToolActive: singleCanvasToolActive || pictureEditing,
                                             currentIsSelected: current.map(selected.contains) ?? true)
        else { return nil }
        let layout = MultiPreviewLayout(in: size, fileCount: files.count, perPage: preferences.multiPerPage,
                                        page: (view.multiPage ?? 1) - 1)
        return (layout, Array(files[layout.visibleRange]))
    }

    func profileGridPreview(in size: CGSize, singleCanvasToolActive: Bool = false) -> (ProfileGridLayout, [String])? {
        let preferences = view.layoutPreferences
        guard preferences.multiStyle == .profileGrid,
              multiPreview(in: size, singleCanvasToolActive: singleCanvasToolActive) != nil else { return nil }
        let files = profileGridFiles
        let layout = ProfileGridLayout(in: size, itemCount: files.count, aspect: preferences.profileGridAspect)
        return (layout, files)
    }

    var resolvedCameraClocks: CameraClocks {
        CameraClocks(cameraClocks)
    }

    func scope(_ name: String) throws -> [String] {
        switch name {
        case "current": [try item()]
        case "selection": selected
        case "filtered": filtered()
        case "picked": pictures.filter { mark(for: $0) == .pick }
        case "all": pictures
        default: throw CLIError.usage("Scope must be current, selection, filtered, picked, or all.")
        }
    }

    /// Resolves `name`, ordering `picked` by Style & Send's saved order and then corrected capture time.
    /// Callers where order does not matter should use `scope(_:)` to avoid needless metadata reads.
    func orderedScope(_ name: String) async throws -> [String] {
        let raw = try scope(name)
        guard name == "picked", raw.count > 1 else { return raw }
        let urls = raw.map { URL(fileURLWithPath: $0) }
        let savedOrder = profileGridOrder?[CameraClocks.finishOrderKey] ?? []
        let unordered = CameraClocks.unorderedPicks(urls, savedOrder: savedOrder)
        let metadata: [URL: MediaMetadata] = unordered.count > 1
            ? await CameraClocks.readDates(for: unordered)
            : [:]
        return resolvedCameraClocks.orderedPicks(urls, savedOrder: savedOrder) { metadata[$0] }.map(\.path)
    }
}

struct WorkspaceLock: @unchecked Sendable {
    let url: URL
    private let file: FileHandle

    private static let lockQueue = DispatchQueue(
        label: "d.michaelburgess.lutty.workspace-lock",
        qos: .userInitiated,
        attributes: .concurrent
    )

    init(_ path: String) throws {
        url = URL(fileURLWithPath: WorkspaceState.path(path))
        let descriptor = try Self.openLockDescriptor(for: url)
        file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw CLIError.failed("E_WORKSPACE", "Could not lock the workspace.")
        }
    }

    private init(url: URL, file: FileHandle) {
        self.url = url
        self.file = file
    }

    /// Acquires the workspace lock without blocking Swift's cooperative thread pool.
    static func acquire(_ path: String, interruptible: Bool = false) async throws -> WorkspaceLock {
        let url = URL(fileURLWithPath: WorkspaceState.path(path))
        let descriptor = try openLockDescriptor(for: url)
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        if interruptible {
            while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                let code = errno
                if code == EINTR { continue }
                guard code == EWOULDBLOCK else {
                    throw CLIError.failed("E_WORKSPACE", "Could not lock the workspace.")
                }
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(10))
            }
            return WorkspaceLock(url: url, file: file)
        }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            guard code == EWOULDBLOCK else {
                throw CLIError.failed("E_WORKSPACE", "Could not lock the workspace.")
            }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lockQueue.async {
                    while flock(descriptor, LOCK_EX) != 0 {
                        if errno == EINTR { continue }
                        continuation.resume(throwing: CLIError.failed("E_WORKSPACE", "Could not lock the workspace."))
                        return
                    }
                    continuation.resume()
                }
            }
            return WorkspaceLock(url: url, file: file)
        }
        return WorkspaceLock(url: url, file: file)
    }

    private static func openLockDescriptor(for url: URL) throws -> Int32 {
        let descriptor = open(url.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw CLIError.failed("E_WORKSPACE", "Could not open the workspace lock.")
        }
        return descriptor
    }

    func load() throws -> WorkspaceState {
        try Self.loadSnapshot(at: url)
    }

    static func loadSnapshot(at url: URL) throws -> WorkspaceState {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError.failed("E_WORKSPACE", "Initialize the workspace first.")
        }
        return try decodeSnapshot(Data(contentsOf: url))
    }

    static func decodeSnapshot(_ data: Data) throws -> WorkspaceState {
        let envelope = try JSONDecoder().decode(StoredWorkspace.self, from: data)
        guard envelope.version == 1 else { throw CLIError.failed("E_WORKSPACE", "Unsupported workspace version.") }
        return envelope.state
    }

    static func encodeSnapshot(_ state: WorkspaceState) throws -> Data {
        try JSONEncoder().encode(StoredWorkspace(version: 1, state: state))
    }

    func save(_ state: WorkspaceState) throws {
        try write(Self.encodeSnapshot(state))
    }

    /// Saves a state encoded as `encodeSnapshot` does.
    func write(_ snapshot: Data) throws {
        try snapshot.write(to: url, options: .atomic)
    }

    private struct StoredWorkspace: Codable {
        let version: Int
        let state: WorkspaceState
    }
}

func json<T: Encodable>(_ value: T) throws -> Any {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
}

@propertyWrapper
fileprivate struct LossyOptional<Value: Codable>: Codable {
    var wrappedValue: Value?

    init(wrappedValue: Value? = nil) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        wrappedValue = try? Value(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

fileprivate extension KeyedDecodingContainer {
    func decode<Value: Codable>(_ type: LossyOptional<Value>.Type, forKey key: Key) throws -> LossyOptional<Value> {
        LossyOptional(wrappedValue: (try? decodeIfPresent(Value.self, forKey: key)) ?? nil)
    }
}

fileprivate extension KeyedEncodingContainer {
    mutating func encode<Value: Codable>(_ value: LossyOptional<Value>, forKey key: Key) throws {
        try encodeIfPresent(value.wrappedValue, forKey: key)
    }
}
