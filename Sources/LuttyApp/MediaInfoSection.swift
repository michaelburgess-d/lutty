import Foundation
import LuttyCore
import SwiftUI

/// The Info disclosure for the current media item. Metadata is read only while the disclosure is open, and a
/// result is shown only when it belongs to the current selection, file revision and open state. Whether it is open
/// is saved like any section (plan 57), so it stays as the person left it and follows Collapse All and Reset UI.
struct MediaInfoSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    /// Saved place names for the Place row. Reads never start a lookup; the lookup task below asks for one.
    @ObservedObject private var placeNames: PlaceNameStore
    /// Clip-version stacks for the Versions row.
    @ObservedObject private var versions: MediaVersionsController
    @StateObject private var presentation = Presentation()

    init(workspace: Workspace) {
        self.workspace = workspace
        _placeNames = ObservedObject(wrappedValue: workspace.placeNames)
        _versions = ObservedObject(wrappedValue: workspace.versions)
    }

    private final class Presentation: ObservableObject {
        @Published var loaded: Loaded?
    }

    private struct Key: Hashable {
        let file: URL?
        let modified: Date?
        let posterRevision: Int
        let infoRevision: Int
        let expanded: Bool
    }

    private enum Outcome {
        case info(MediaMetadata)
        case failed(String)
    }

    private struct Loaded {
        let key: Key
        let outcome: Outcome
    }

    /// When a place-name lookup for the shown clip may be wanted: open, with a location, and lookups on.
    private struct PlaceLookup: Hashable {
        let info: Key
        let coordinate: MediaPlaces.Coordinate?
        let enabled: Bool
    }

    private var key: Key {
        let file = workspace.selection
        return Key(file: file, modified: file.flatMap { workspace.mediaDates[$0] },
                   posterRevision: workspace.posters.revision, infoRevision: workspace.mediaInfoRevision,
                   expanded: settings.isSectionExpanded("media.info", default: LuttySectionRegistry.defaultExpanded))
    }

    var body: some View {
        let key = key
        let coordinate = loadedCoordinate(key)
        let lookup = PlaceLookup(info: key, coordinate: coordinate, enabled: settings.lookUpPlaceNames)
        LuttyDisclosure("Info", id: "media.info") {
            VStack(alignment: .leading, spacing: 4) {
                if let loaded = presentation.loaded, loaded.key == key {
                    switch loaded.outcome {
                    case .info(let metadata):
                        let savedPlace = coordinate.flatMap { placeNames.savedName(for: $0) }
                        let versionSummary = key.file.flatMap { file in
                            versions.stack(for: file).map { MediaVersionsInfoFormatting.summary(for: file, in: $0) }
                        }
                        if let file = key.file { pictureRows(file) }
                        MediaInfoRows(metadata: metadata, file: key.file, placeName: savedPlace,
                                      versionInfo: versionSummary,
                                      editedDuration: editedDuration(for: metadata),
                                      editedDimensions: editedDimensions(for: metadata),
                                      cameraClocks: workspace.cameraClocks)
                        // A saved name shows whether lookups are on or off, so the opt-in is only for unnamed places.
                        if coordinate != nil, savedPlace == nil {
                            if !settings.lookUpPlaceNames {
                                PlaceNameLookupPrompt(settings: settings, compact: true)
                                    .padding(.top, 4)
                            } else if placeNames.isResolving {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Looking up place name…").foregroundStyle(LuttyTheme.secondary)
                                }
                                .padding(.top, 4)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    case .failed(let message):
                        Text("Couldn’t read this file’s details. \(message)")
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Reading info…").foregroundStyle(LuttyTheme.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(LuttyTheme.secondaryFont)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: key) { await load(key) }
        .task(id: lookup) { lookUpPlace(lookup) }
    }

    /// The stars, and the camera's own when they differ, then the other file of a RAW and JPEG picture.
    @ViewBuilder private func pictureRows(_ file: URL) -> some View {
        let mark = workspace.workflow.mark(for: file), camera = workspace.cameraStars(of: file)
        if mark.stars(camera: camera) > 0 {
            LuttyValueRow("Stars", value: "★\(mark.stars(camera: camera))"
                + (mark == .unmarked ? " from the camera" : camera > 0 && camera < 5 ? " (★\(camera) from the camera)" : ""))
        }
        if let mate = workspace.picturePairs.mate(of: file) {
            LuttyValueRow("Files", value: "\(file.lastPathComponent), \(mate.lastPathComponent)")
        }
    }

    /// The current file's edited duration for the Source → Edited Duration row (`UX-004`): the
    /// committed timeline applied to the source duration the metadata reader reported. Derived
    /// from `workspace.grade` on every render, so it tracks undo and redo with nothing stored.
    private func editedDuration(for metadata: MediaMetadata) -> Double? {
        guard let source = metadata.duration, source.isFinite, source > 0 else { return nil }
        return workspace.grade.timeline.duration(sourceDuration: source)
    }

    /// The current file's cropped pixel size for the Source → Edited Dimensions row (`UX-004`),
    /// on the metadata's own pixel basis so both sides of the arrow agree, or nil when the file
    /// has no pixel size or the crop keeps the whole frame.
    private func editedDimensions(for metadata: MediaMetadata) -> String? {
        guard let pixelSize = metadata.pixelSize else { return nil }
        let size = CGSize(width: Double(pixelSize.width), height: Double(pixelSize.height))
        guard size.width > 0, size.height > 0 else { return nil }
        // `cropBounds(in:)` resolves the crop in the post-geometry canvas, so a rotated or
        // straightened frame reports its delivered size rather than the unrotated source size.
        let bounds = workspace.grade.cropBounds(in: CGRect(origin: .zero, size: size))
        let width = Int(bounds.width.rounded())
        let height = Int(bounds.height.rounded())
        guard width > 0, height > 0,
              width != Int(size.width.rounded()) || height != Int(size.height.rounded()) else { return nil }
        return "\(width) × \(height)"
    }

    /// The location of the clip whose info is shown, or nil while reading, on failure or without one.
    private func loadedCoordinate(_ key: Key) -> MediaPlaces.Coordinate? {
        guard let loaded = presentation.loaded, loaded.key == key, case .info(let metadata) = loaded.outcome else {
            return nil
        }
        return MediaPlaces.Coordinate(metadata)
    }

    /// Asks for the shown clip's place name when Info is open, lookups are on, this is not a capture and no saved
    /// name covers it. The store sends nothing while lookups are off.
    private func lookUpPlace(_ lookup: PlaceLookup) {
        guard lookup.info.expanded, let coordinate = lookup.coordinate, lookup.enabled, !workspace.isCaptureSession,
              placeNames.savedName(for: coordinate) == nil else { return }
        placeNames.resolveIfNeeded(for: coordinate)
    }

    private func load(_ key: Key) async {
        guard !Task.isCancelled, self.key == key else { return }
        presentation.loaded = nil
        guard key.expanded, let file = key.file else { return }
        let outcome: Outcome
        do {
            outcome = .info(try await MediaMetadataReader.read(file))
        } catch {
            guard !Task.isCancelled else { return }
            outcome = .failed(FailureText.plainReason(for: error))
        }
        guard !Task.isCancelled, self.key == key else { return }
        presentation.loaded = Loaded(key: key, outcome: outcome)
    }
}

private struct MediaInfoRows: View {
    let metadata: MediaMetadata
    var file: URL?
    var placeName: String?
    var versionInfo: String?
    var editedDuration: Double?
    var editedDimensions: String?
    var cameraClocks = CameraClocks()

    var body: some View {
        let split = MediaInfoFormatting.splitRows(metadata, file: file, placeName: placeName, versionInfo: versionInfo,
                                                  editedDuration: editedDuration, editedDimensions: editedDimensions,
                                                  cameraClocks: cameraClocks)
        if split.core.isEmpty && split.technical.isEmpty {
            Text("No details available for this file.").foregroundStyle(LuttyTheme.secondary)
        } else {
            ForEach(split.core, id: \.title) { row in
                infoRowView(row, tooltipDetail: (row.title == "Captured" || row.title == "Place") ? split.coordinatesTooltip : nil)
            }
            if !split.technical.isEmpty {
                LuttyDisclosure("Technical Details", id: "media.info.technical", level: .group) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(split.technical, id: \.title) { row in
                            infoRowView(row, tooltipDetail: nil)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func infoRowView(_ row: MediaInfoFormatting.Row, tooltipDetail: String?) -> some View {
        let base = VStack(alignment: .trailing, spacing: 1) {
            LuttyValueRow(row.title, value: row.value)
                .textSelection(.enabled)
            if let note = row.note {
                Text(note)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.title)
        .accessibilityValue([row.value, row.note].compactMap { $0 }.joined(separator: ", "))

        if let tooltipDetail, !tooltipDetail.isEmpty {
            base.optionTooltip(row.title, detail: "Coordinates: \(tooltipDetail)")
        } else {
            base
        }
    }
}

enum MediaInfoFormatting {
    struct Row {
        let title: String
        let value: String
        var note: String?
    }

    struct SplitRows {
        let core: [Row]
        let technical: [Row]
        let coordinatesTooltip: String?
    }

    /// Splits shot-identifying core rows (`Captured` → `Versions` / `Place`) from demoted technical codec/filesystem
    /// rows (`File Created`, `Frame Rate`, `Transfer`, `Audio`, `File Size`). Coordinates move off Level 1 into a tooltip.
    static func splitRows(_ metadata: MediaMetadata, file: URL? = nil, placeName: String? = nil,
                          versionInfo: String? = nil, editedDuration: Double? = nil,
                          editedDimensions: String? = nil, cameraClocks: CameraClocks = CameraClocks(),
                          currentZone: TimeZone = .current) -> SplitRows {
        var core: [Row] = []
        let cleanPlace = placeName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        if let date = metadata.captureDate {
            let clockOffset = cameraClocks.offset(make: metadata.make, model: metadata.model)
            let shownDate = cameraClocks.corrected(date, make: metadata.make, model: metadata.model)
            var capturedRow = captured(shownDate, offset: metadata.utcOffsetSeconds,
                                       assumedLocalZone: metadata.captureTimeAssumesLocalZone == true,
                                       currentZone: currentZone)
            let clockNote = abs(clockOffset) >= 1e-6 ? "Clock corrected (\(CameraClocks.shortOffsetText(clockOffset)))" : nil
            let extras = [clockNote, cleanPlace].compactMap { $0 }
            if !extras.isEmpty {
                capturedRow.note = ([capturedRow.note] + extras).compactMap { $0 }.joined(separator: " · ")
            }
            core.append(capturedRow)
        }
        if let file {
            core.append(Row(title: "Filename", value: file.lastPathComponent))
            let folderName = file.deletingLastPathComponent().lastPathComponent
            if !folderName.isEmpty {
                core.append(Row(title: "Folder", value: folderName))
            }
        }
        if let camera = cameraText(make: metadata.make, model: metadata.model) {
            core.append(Row(title: "Camera", value: camera))
        }
        if let lens = metadata.lens { core.append(Row(title: "Lens", value: lens)) }
        if let exposure = exposureText(metadata) { core.append(Row(title: "Exposure", value: exposure)) }
        if let profile = metadata.pictureProfile { core.append(Row(title: "Picture Profile", value: profile)) }
        if let size = metadata.pixelSize {
            let orientation = metadata.orientation.map { " · \($0.rawValue.capitalized)" } ?? ""
            let source = "\(size.width) × \(size.height)"
            if let editedDimensions, editedDimensions != source {
                core.append(Row(title: "Dimensions", value: "\(source) → \(editedDimensions)\(orientation)",
                                note: "Source → Edited"))
            } else {
                core.append(Row(title: "Dimensions", value: "\(source)\(orientation)"))
            }
        }
        if let duration = metadata.duration {
            if let editedDuration, editedDuration.isFinite, abs(editedDuration - duration) > 0.05 {
                core.append(Row(title: "Duration",
                                value: "\(durationText(duration)) → \(durationText(editedDuration))",
                                note: "Source → Edited"))
            } else {
                core.append(Row(title: "Duration", value: durationText(duration)))
            }
        }
        if let versions = versionInfo?.trimmingCharacters(in: .whitespacesAndNewlines), !versions.isEmpty {
            core.append(Row(title: "Versions", value: versions))
        }
        if let cleanPlace, metadata.captureDate == nil {
            core.append(Row(title: "Place", value: cleanPlace))
        }

        var technical: [Row] = []
        if let date = metadata.fileCreationDate {
            technical.append(Row(title: "File Created", value: dateText(date, zone: currentZone),
                                 note: metadata.captureDate == nil ? "No capture date stored" : nil))
        }
        if let fps = metadata.frameRate {
            technical.append(Row(title: "Frame Rate", value: "\(fps.formatted(.number.precision(.fractionLength(0...3)))) fps"))
        }
        if let transfer = metadata.transfer { technical.append(Row(title: "Transfer", value: transferText(transfer))) }
        if let tracks = metadata.audioTracks { technical.append(Row(title: "Audio", value: audioText(tracks))) }
        if let bytes = metadata.fileSize {
            technical.append(Row(title: "File Size", value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
        }

        let coords: String? = if let latitude = metadata.latitude, let longitude = metadata.longitude {
            coordinateText(latitude: latitude, longitude: longitude)
        } else {
            nil
        }
        return SplitRows(core: core, technical: technical, coordinatesTooltip: coords)
    }

    /// Leads with shot-identifying facts (`UX-040`, `UX-095`): Capture date (with UTC offset and place name),
    /// Filename, Folder, Camera, Dimensions and Source → Edited Duration, demoting File Created and codec rows below.
    static func rows(_ metadata: MediaMetadata, file: URL? = nil, placeName: String? = nil,
                     versionInfo: String? = nil, editedDuration: Double? = nil,
                     editedDimensions: String? = nil, cameraClocks: CameraClocks = CameraClocks(),
                     currentZone: TimeZone = .current) -> [Row] {
        let split = splitRows(metadata, file: file, placeName: placeName, versionInfo: versionInfo,
                              editedDuration: editedDuration, editedDimensions: editedDimensions,
                              cameraClocks: cameraClocks, currentZone: currentZone)
        var result = split.core + split.technical
        if let coords = split.coordinatesTooltip {
            result.append(Row(title: "Coordinates", value: coords))
        }
        return result
    }

    /// A stored offset shows the clip's own local time. Without one, the reader assumed the Mac's current zone, so
    /// the time is shown in that zone and the assumption is stated.
    static func captured(_ date: Date, offset: Int?, assumedLocalZone: Bool, currentZone: TimeZone) -> Row {
        if let offset, let zone = TimeZone(secondsFromGMT: offset) {
            return Row(title: "Captured", value: dateText(date, zone: zone), note: "\(offsetText(offset)), stored")
        }
        let zoneName = currentZone.abbreviation(for: date) ?? currentZone.identifier
        let note = assumedLocalZone ? "Assumed this Mac’s time zone (\(zoneName))" : "Displayed in \(zoneName)"
        return Row(title: "Captured", value: dateText(date, zone: currentZone), note: note)
    }

    static func dateText(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, timeZone: zone))
    }

    static func offsetText(_ seconds: Int) -> String {
        let sign = seconds < 0 ? "−" : "+"
        let minutes = abs(seconds) / 60
        return String(format: "UTC%@%02d:%02d", sign, minutes / 60, minutes % 60)
    }

    static func durationText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        if seconds < 60 { return "\(seconds.formatted(.number.precision(.fractionLength(1)))) s" }
        guard let whole = Int(exactly: seconds.rounded(.down)) else { return "—" }
        let hours = whole / 3600, minutes = whole / 60 % 60, secs = whole % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    static func transferText(_ transfer: VideoTransfer) -> String {
        switch transfer {
        case .sdr: "SDR"
        case .hlg: "HDR · HLG"
        case .pq: "HDR · PQ"
        case .colorMatched: "sRGB or linear"
        }
    }

    static func audioText(_ tracks: [MediaMetadata.AudioTrack]) -> String {
        guard !tracks.isEmpty else { return "None" }
        let layouts = tracks.map { track -> String in
            switch track.channels {
            case nil: "unknown layout"
            case 1: "mono"
            case 2: "stereo"
            case let count?: "\(count) ch"
            }
        }
        let count = tracks.count == 1 ? "1 track" : "\(tracks.count) tracks"
        return "\(count): \(layouts.joined(separator: ", "))"
    }

    static func cameraText(make: String?, model: String?) -> String? {
        let make = make?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let model = model?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        switch (make, model) {
        case let (make?, model?):
            return model.lowercased().hasPrefix(make.lowercased()) ? model : "\(make) \(model)"
        case let (make?, nil): return make
        case let (nil, model?): return model
        case (nil, nil): return nil
        }
    }

    static func exposureText(_ metadata: MediaMetadata) -> String? {
        func text(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }
        let shutter = metadata.shutterSeconds.map { $0 < 0.3 ? "1/\((1 / $0).formatted(.number.precision(.fractionLength(0)).grouping(.never))) s" : "\(text($0)) s" }
        let parts = [shutter, metadata.aperture.map { "f/\(text($0))" },
                     metadata.iso.map { "ISO \($0.formatted(.number.precision(.fractionLength(0)).grouping(.never)))" },
                     metadata.focalLength.map { "\(text($0)) mm" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func coordinateText(latitude: Double, longitude: Double) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(5))
        let lat = "\(abs(latitude).formatted(style))° \(latitude < 0 ? "S" : "N")"
        let lon = "\(abs(longitude).formatted(style))° \(longitude < 0 ? "W" : "E")"
        return "\(lat), \(lon)"
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
