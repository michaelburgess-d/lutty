import Foundation
import LuttyCore
import SwiftUI

/// The Info disclosure for the current media item. Metadata is read only while the disclosure is open, and a
/// result is shown only when it belongs to the current selection, file revision and open state. Whether it is open
/// is saved like any section (plan 57), so it stays as the person left it and follows Collapse All and Reset UI.
struct MediaInfoSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var presentation = Presentation()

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

    private var key: Key {
        let file = workspace.selection
        return Key(file: file, modified: file.flatMap { workspace.mediaDates[$0] },
                   posterRevision: workspace.posters.revision, infoRevision: workspace.mediaInfoRevision,
                   expanded: settings.isSectionExpanded("media.info", default: LuttySectionRegistry.defaultExpanded))
    }

    var body: some View {
        let key = key
        LuttyDisclosure("Info", id: "media.info") {
            VStack(alignment: .leading, spacing: 4) {
                if let loaded = presentation.loaded, loaded.key == key {
                    switch loaded.outcome {
                    case .info(let metadata):
                        MediaInfoRows(metadata: metadata)
                    case .failed(let message):
                        Text("Couldn’t read info: \(message)")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Reading info…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(LuttyTheme.secondaryFont)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: key) { await load(key) }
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
            outcome = .failed(error.localizedDescription)
        }
        guard !Task.isCancelled, self.key == key else { return }
        presentation.loaded = Loaded(key: key, outcome: outcome)
    }
}

private struct MediaInfoRows: View {
    let metadata: MediaMetadata

    var body: some View {
        let rows = MediaInfoFormatting.rows(metadata)
        if rows.isEmpty {
            Text("No details available for this file.").foregroundStyle(.secondary)
        } else {
            ForEach(rows, id: \.title) { row in
                // The form grid: the title at the leading edge, the value at the trailing edge.
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.title).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(row.value).textSelection(.enabled)
                        if let note = row.note {
                            Text(note).foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.title)
                .accessibilityValue([row.value, row.note].compactMap { $0 }.joined(separator: ", "))
            }
        }
    }
}

enum MediaInfoFormatting {
    struct Row {
        let title: String
        let value: String
        var note: String?
    }

    static func rows(_ metadata: MediaMetadata, currentZone: TimeZone = .current) -> [Row] {
        var rows: [Row] = []
        if let date = metadata.captureDate {
            rows.append(captured(date, offset: metadata.utcOffsetSeconds,
                                 assumedLocalZone: metadata.captureTimeAssumesLocalZone == true, currentZone: currentZone))
        } else if let date = metadata.fileCreationDate {
            rows.append(Row(title: "File Created", value: dateText(date, zone: currentZone),
                            note: "No capture date stored"))
        }
        if let duration = metadata.duration { rows.append(Row(title: "Duration", value: durationText(duration))) }
        if let size = metadata.pixelSize {
            let orientation = metadata.orientation.map { " · \($0.rawValue.capitalized)" } ?? ""
            rows.append(Row(title: "Dimensions", value: "\(size.width) × \(size.height)\(orientation)"))
        }
        if let fps = metadata.frameRate {
            rows.append(Row(title: "Frame Rate", value: "\(fps.formatted(.number.precision(.fractionLength(0...3)))) fps"))
        }
        if let transfer = metadata.transfer { rows.append(Row(title: "Transfer", value: transferText(transfer))) }
        if let tracks = metadata.audioTracks { rows.append(Row(title: "Audio", value: audioText(tracks))) }
        if let camera = cameraText(make: metadata.make, model: metadata.model) {
            rows.append(Row(title: "Camera", value: camera))
        }
        if let bytes = metadata.fileSize {
            rows.append(Row(title: "File Size", value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
        }
        if let latitude = metadata.latitude, let longitude = metadata.longitude {
            rows.append(Row(title: "Coordinates", value: coordinateText(latitude: latitude, longitude: longitude)))
        }
        return rows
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
