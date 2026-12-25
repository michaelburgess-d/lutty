import Foundation
import LuttyFoundation

/// One line of a contents file: an exported clip, and the files it is saved as.
public struct ClipContentsRow: Equatable, Sendable {
    /// 1-based position among included clips, as in the file names.
    public var number: Int
    public var title: String
    /// Seconds in the original film.
    public var start: Double
    public var end: Double
    /// Exported length in seconds, after the film's own cuts and speed changes.
    public var length: Double
    /// One name for each shape that can be exported.
    public var files: [String]
}

/// A table of a sequence's exported clips, for a course page or a spreadsheet.
public enum ClipContents {
    /// One row for each clip, with the file names a first export into an empty folder would use.
    public static func build(_ sequence: ClipSequence, grade: Grade,
                             options: ClipExportOptions) async throws -> [ClipContentsRow] {
        var sequence = sequence
        // Neither changes a video's name, and both take time to prepare.
        sequence.captions = false
        sequence.titleCard = false
        let unused = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        return rows(for: try await ClipExport.plan(sequence, grade: grade, to: unused, options: options))
    }

    /// Groups an export plan into one row for each clip. A clip that can't be exported is left out.
    static func rows(for planned: [PlannedClip]) -> [ClipContentsRow] {
        var rows: [ClipContentsRow] = []
        for item in planned where item.problem == nil {
            if rows.last?.number == item.index {
                rows[rows.count - 1].files.append(item.file.lastPathComponent)
            } else {
                rows.append(ClipContentsRow(
                    number: item.index, title: item.title, start: item.start, end: item.end,
                    length: item.duration, files: [item.file.lastPathComponent]
                ))
            }
        }
        return rows
    }

    /// Comma-separated text with a heading line. Times are `HH:MM:SS.mmm`.
    public static func csv(_ rows: [ClipContentsRow]) -> String {
        let lines = [["Number", "Title", "Start", "End", "Length", "Files"]] + rows.map { row in
            [
                String(row.number), row.title, FrameSearch.timecode(row.start), FrameSearch.timecode(row.end),
                FrameSearch.timecode(row.length), row.files.joined(separator: "; "),
            ]
        }
        return lines.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// Writes the table as UTF-8 text. When `overwrite` is false (default), refuses to overwrite an existing file.
    public static func write(_ rows: [ClipContentsRow], to destination: URL, overwrite: Bool = false) throws {
        guard !rows.isEmpty else {
            throw LuttyError.message("Include at least one clip that can be exported before saving a contents file.")
        }
        // Without the byte order mark, Excel misreads accents and curly quotes.
        try ClipChapters.write("\u{FEFF}" + csv(rows), to: destination, overwrite: overwrite)
    }

    private static func field(_ text: String) -> String {
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
