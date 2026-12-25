import CoreGraphics
import CoreImage
import Foundation
import LuttyCollection
import LuttyCore
import LuttyFoundation

public struct CollectionExportOptions: Equatable, Sendable {
    public var format = "png"
    /// Adds each film's title and subtitles to the pictures.
    public var credited = false
    public var contactSheet = true
    /// Leaves out pictures whose file is missing or changed. Otherwise one of them stops the export.
    public var skipsUnavailable = false
    /// Pictures to leave out, each with the reason it can’t be drawn.
    public var excluded: [UUID: String] = [:]

    public init() {}
}

/// What an export wrote, or would write.
public struct CollectionExport: Codable, Equatable, Sendable {
    public struct Picture: Codable, Equatable, Sendable {
        /// Its place in the collection, from 1.
        public var position: Int
        public var id: UUID
        public var filename: String
        public var source: String
        public var seconds: Double?
    }

    public struct Omission: Codable, Equatable, Sendable {
        public var position: Int
        public var id: UUID
        public var source: String
        public var reason: String
    }

    public var collection: String
    public var pictures: [Picture]
    public var omitted: [Omission]
    public var contactSheet: String?
    /// The number ending every name in this set, when its folder already held one.
    public var setNumber: Int?
}

public enum CollectionDelivery {
    /// Writes every picture in order at full size, with an optional contact sheet. Nothing is ever replaced: a
    /// folder that already holds a set gets a numbered one beside it. Files appear only once all of them are ready.
    public static func export(_ collection: MediaCollection, using renderer: CollectionRenderer, to directory: URL,
                              options: CollectionExportOptions = .init(), dryRun: Bool = false,
                              progress: (@Sendable (_ done: Int, _ total: Int) async -> Void)? = nil) async throws -> CollectionExport {
        guard ["png", "jpg", "jpeg"].contains(options.format) else { throw LuttyError.message("Choose PNG or JPEG.") }
        var written = try plan(collection, options: options)
        guard !written.pictures.isEmpty else {
            throw LuttyError.message(collection.placements.isEmpty ? "\(collection.name) is empty."
                : "None of the files in \(collection.name) can be used.")
        }
        let names = written.pictures.map(\.filename) + (options.contactSheet ? ["contact-sheet.jpg"] : [])
        var number: Int?
        while names.contains(where: { exists(FrameFinder.numbered(directory.appending(path: $0), number)) }) {
            number = (number ?? 1) + 1
        }
        func output(_ name: String) -> URL { FrameFinder.numbered(directory.appending(path: name), number) }
        written.setNumber = number
        for index in written.pictures.indices {
            written.pictures[index].filename = output(written.pictures[index].filename).lastPathComponent
        }
        if options.contactSheet { written.contactSheet = output("contact-sheet.jpg").lastPathComponent }
        if dryRun { return written }

        let engine = GradeEngine(context: SharedCIContexts.working)
        let sheet = options.contactSheet ? try ContactSheet(labels: written.pictures.map(label)) : nil
        let staging = StagingFolders()
        defer { staging.finish() }
        var pending: [StagedFile] = []
        let placements = Dictionary(uniqueKeysWithValues: collection.placements.map { ($0.id, $0) })
        for index in written.pictures.indices {
            try Task.checkCancellation()
            guard let placement = placements[written.pictures[index].id] else { continue }
            let image = try await draw(placement, at: written.pictures[index].position, in: collection, using: renderer,
                                       credited: options.credited)
            let file = directory.appending(path: written.pictures[index].filename)
            try autoreleasepool {
                sheet?.draw(try engine.thumbnail(image, longEdge: 320), for: index)
                pending.append(try staging.write(file, number: index) { try engine.writeCapturedFrame(image, to: $0) })
            }
            await progress?(index + 1, written.pictures.count)
        }
        if let sheet, let name = written.contactSheet {
            let image = try sheet.finish()
            pending.append(try staging.write(directory.appending(path: name), number: pending.count) {
                try engine.writeCapturedFrame(CIImage(cgImage: image), to: $0)
            })
        }
        try requireUnchanged(collection, pictures: written.pictures, credited: options.credited)
        try Task.checkCancellation()
        var published: [(file: URL, identity: UnifyFileIdentity)] = []
        do {
            for file in pending {
                let verified = try file.folder.verifiedFile(file.staged)
                published.append((file.output, try ExportPublication.publish(file.staged, expected: verified.identity, to: file.output)))
            }
        } catch {
            // Leave no partial set, and touch only files this export made.
            for made in published where UnifyFileIdentity.regularFile(at: made.file) == made.identity {
                try? FileManager.default.removeItem(at: made.file)
            }
            throw error
        }
        return written
    }

    /// Draws a picture for a file. A failure says which picture it was.
    static func draw(_ placement: CollectionPlacement, at position: Int, in collection: MediaCollection,
                     using renderer: CollectionRenderer, credited: Bool) async throws -> CIImage {
        do {
            return try await renderer.image(placement, in: collection, credited: credited)
        } catch let error as LuttyError {
            throw LuttyError.message("Picture \(position): \(error.localizedDescription)")
        }
    }

    /// A file replaced while its pictures were drawn would leave a set made from two versions.
    static func requireUnchanged(_ collection: MediaCollection, pictures: [CollectionExport.Picture],
                                 credited: Bool) throws {
        let drawn = Set(pictures.map(\.id))
        let used = Set(collection.placements.filter { drawn.contains($0.id) }.map(\.sourceID))
        for source in collection.sources where used.contains(source.id) {
            try source.requireReady()
            if credited { try source.credit?.validate() }
        }
    }

    static func plan(_ collection: MediaCollection, options: CollectionExportOptions) throws -> CollectionExport {
        var written = CollectionExport(collection: collection.name, pictures: [], omitted: [])
        let states = Dictionary(uniqueKeysWithValues: collection.sources.map { ($0.id, $0.state()) })
        for (index, placement) in collection.placements.enumerated() {
            guard let source = collection.source(of: placement) else { continue }
            if let reason = options.excluded[placement.id] {
                written.omitted.append(.init(position: index + 1, id: placement.id, source: source.name, reason: reason))
                continue
            }
            let state = states[source.id] ?? .missing
            guard state == .ready else {
                if !options.skipsUnavailable { try source.requireReady(state) }
                written.omitted.append(.init(position: index + 1, id: placement.id, source: source.name, reason: state.rawValue))
                continue
            }
            let stem = String(source.url.deletingPathExtension().lastPathComponent.prefix(48).map {
                $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_"
            })
            let time = placement.frame.map { "-" + String(format: "%012lld", Int64(($0.seconds * 1000).rounded())) } ?? ""
            written.pictures.append(.init(
                position: index + 1, id: placement.id,
                filename: "\(String(format: "%04d", index + 1))-\(stem)\(time).\(options.format == "jpeg" ? "jpg" : options.format)",
                source: source.name, seconds: placement.frame?.seconds))
        }
        return written
    }

    static func label(_ picture: CollectionExport.Picture) -> String {
        caption(position: picture.position, source: picture.source, seconds: picture.seconds)
    }

    public static func caption(position: Int, source: String, seconds: Double?) -> String {
        "\(position)  \(source)" + (seconds.map { "  " + FrameSearch.timecode($0) } ?? "")
    }

    package static func exists(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path, &info) == 0
    }
}
