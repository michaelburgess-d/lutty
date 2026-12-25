#if SNAP_CHECKS
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import LuttyCore
import UniformTypeIdentifiers

/// Lutty Snap's checks. Scripts/snap/check.py runs them on a Mac, for iOS rules and as a Mac program, and compares the
/// pictures. The app runs the same ones on a phone when it is built for that (Scripts/snap/phone.py).
@MainActor enum SnapChecks {
    private(set) static var failures = 0

    private static func check(_ isTrue: Bool, _ what: String) {
        if !isTrue { failures += 1 }
        print("\(isTrue ? "ok  " : "FAIL") \(what)")
    }

    private static func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.001) -> Bool { abs(a - b) <= tolerance }

    static func rules(_ folder: URL) async throws {
        // Trim
        var edit = SnapEdit()
        check(edit.kept(of: 10) == 0...10, "an untouched clip is kept whole")
        edit = edit.trimmed(start: 2, duration: 10).trimmed(end: 5, duration: 10)
        check(edit.kept(of: 10) == 2...5, "both ends trim")
        check(near(edit.trimmed(start: 9, duration: 10).kept(of: 10).lowerBound, 4.5), "the start can't pass the end")
        check(near(edit.trimmed(end: 0, duration: 10).kept(of: 10).upperBound, 2.5), "the end can't pass the start")
        check(edit.trimmed(start: -1, duration: 10).trimStart == nil && edit.trimmed(end: 11, duration: 10).trimEnd == nil,
              "dragging back to the ends removes the trim")
        check(SnapEdit(trimStart: 3).kept(of: 0.2) == 0...0.2, "a very short clip stays playable")

        // Looks
        check(SnapEdit().stepped(by: -1).stepped(by: 1).look == nil, "the looks go round")
        check(Set((0..<SnapEdit.looks.count).map { SnapEdit().stepped(by: $0).look }).count == SnapEdit.looks.count, "a swipe reaches every look")

        // Undo
        var history = SnapHistory(SnapEdit())
        for value in [0.8, 0.5, 0.3] { history.change(to: SnapEdit(strength: value), isDragging: true) }
        history.change(to: SnapEdit(strength: 0.3))
        check(history.canUndo, "a drag can be undone")
        history.undo()
        check(history.edit == SnapEdit() && !history.canUndo, "a whole drag is one step")
        history.redo()
        check(history.edit.strength == 0.3, "redo brings it back")
        history.change(to: SnapEdit(strength: 0.9), isDragging: true)
        history.undo()
        check(history.edit.strength == 0.3, "undo in the middle of a drag drops only the drag")

        // Memory
        let place = folder.appending(path: "store")
        let store = SnapStore(folder: place)
        try await store.learn(SnapEdit(look: "warm", strength: 0.6, auto: true, shape: .story, trimStart: 1), isVideo: false)
        for number in 0..<205 {
            try await store.record(SentItem(photo: "\(number)", isVideo: false, date: .now, edit: SnapEdit(look: "mono", trimEnd: 3),
                                            origin: PhotoOrigin(originalFilename: "IMG_\(number).HEIC")))
        }
        let again = await SnapStore(folder: place).load()
        check(again.sent.count == 200 && again.sent[0].photo == "204", "Sent keeps the newest 200 after a restart")
        check(again.sent[0].origin?.originalFilename == "IMG_204.HEIC", "Sent keeps what a Mac needs to find the original")
        check(again.sent[0].edit == SnapEdit(look: "mono", trimEnd: 3), "Sent keeps the look and trim")
        check(again.habits.edit(isVideo: false) == SnapEdit(look: "warm", strength: 0.6, auto: true), "the last look returns without the shape or trim")
        check(again.habits.edit(isVideo: true) == SnapEdit(), "photos and clips remember separately")
        let file = place.appending(path: "snap.json")
        try Data("broken".utf8).write(to: file)
        let empty = await SnapStore(folder: place).load()
        let kept = try FileManager.default.contentsOfDirectory(atPath: place.path)
        check(empty == .init() && kept.contains { $0.contains("unreadable") }, "an unreadable file is set aside, not overwritten")
        try await privacy(folder.appending(path: "privacy"))
    }

    /// A photo that holds a place, a serial number and names comes out without them, and keeps its time.
    private static func privacy(_ folder: URL) async throws {
        let file = folder.appending(path: "Private.jpg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let canvas = CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        canvas.setFillColor(CGColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        guard let writer = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LuttyError.message("No writer")
        }
        CGImageDestinationAddImage(writer, canvas.makeImage()!, [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.123456, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 1.654321, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifBodySerialNumber: "SERIAL-4711",
                                             kCGImagePropertyExifCameraOwnerName: "OWNER-4711",
                                             kCGImagePropertyExifDateTimeOriginal: "2026:12:25 10:00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "ARTIST-4711"],
        ] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw LuttyError.message("Not written") }
        let before = try Data(contentsOf: file)
        check(before.range(of: Data("SERIAL-4711".utf8)) != nil && place(of: file), "the test photo really holds private details")

        let studio = SnapStudio()
        let source = try await studio.open(file)
        for use in [SnapStudio.Use.share, .save] {
            let made = try await studio.make(source, SnapEdit(look: "warm"), for: use, into: folder.appending(path: "\(use)"))
            let data = try Data(contentsOf: made)
            check(!place(of: made) && data.range(of: Data("4711".utf8)) == nil, "\(use): no place, serial number or name")
            check(data.range(of: Data("2026:12:25 10:00:00".utf8)) != nil, "\(use): the time it was taken stays")
        }
        check(try Data(contentsOf: file) == before, "the original is unchanged")
    }

    private static func place(of file: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let tags = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return true }
        return tags[kCGImagePropertyGPSDictionary] != nil
    }

    private static func save(_ image: CGImage, to file: URL) throws {
        guard let writer = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("No writer")
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw LuttyError.message("Not written") }
    }

    private static func size(of file: URL) -> CGSize {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return .zero }
        return CGSize(width: image.width, height: image.height)
    }

    static func render(_ files: [URL], into folder: URL) async throws {
        let studio = SnapStudio()
        let photoEdits: [(String, SnapEdit)] = SnapEdit.looks.map { ($0?.rawValue ?? "none", SnapEdit(look: $0?.rawValue)) } + [
            ("auto", SnapEdit(auto: true)),
            ("half", SnapEdit(look: "dramatic", strength: 0.5, auto: true)),
            ("portrait", SnapEdit(look: "warm", shape: .portrait)),
            ("story", SnapEdit(look: "mono", shape: .story, place: CGPoint(x: 0, y: 0))),
        ]
        let clipEdits: [(String, SnapEdit)] = [
            ("trim", SnapEdit(look: "vibrant", auto: true, trimStart: 0.5, trimEnd: 1.5)),
            ("whole", SnapEdit()),
            ("story", SnapEdit(look: "teal-amber", shape: .story, trimStart: 0.25, isMuted: true)),
        ]
        for file in files {
            let source = try await studio.open(file)
            let stem = file.deletingPathExtension().lastPathComponent
            for (name, edit) in source.isVideo ? clipEdits : photoEdits {
                let start = ContinuousClock.now
                let shown = try await studio.picture(source, edit)
                let drawn = ContinuousClock.now
                let made = try await studio.make(source, edit, for: .share, into: folder.appending(path: "\(stem)/\(name)"))
                print("time \(stem) \(name): shown \(drawn - start), made \(ContinuousClock.now - drawn)")
                try save(shown, to: folder.appending(path: "\(stem)-\(name)-shown.png"))
                if edit.shape != .original, !source.isVideo {
                    let wanted = edit.shape == .portrait ? CGSize(width: 1080, height: 1350) : CGSize(width: 1080, height: 1920)
                    check(size(of: made) == wanted || size(of: made).width < 1080, "\(stem) \(name) has the post's size: \(size(of: made))")
                }
                if source.isVideo {
                    let asset = AVURLAsset(url: made)
                    let length = try await asset.load(.duration).seconds
                    let kept = edit.kept(of: source.duration?.seconds ?? 0)
                    check(near(length, kept.upperBound - kept.lowerBound, 0.1), "\(stem) \(name) lasts \(length) s")
                    let tags = try await asset.load(.metadata).compactMap { $0.identifier?.rawValue.lowercased() }
                    check(!tags.contains { $0.contains("location") || $0.contains("xyz") || $0.contains("author") }, "\(stem) \(name) holds no place or name")
                    let sound = try await asset.loadTracks(withMediaType: .audio)
                    check(!edit.isMuted || sound.isEmpty, "\(stem) \(name) has no sound when it is off")
                }
            }
        }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
extension SnapChecks {
    /// Scripts/snap/phone.py puts files in Documents/Checks/in, starts the app with SNAP_CHECKS set, and reads the results.
    static func runIfAsked() async {
        guard ProcessInfo.processInfo.environment["SNAP_CHECKS"] != nil else { return }
        let folder = URL.documentsDirectory.appending(path: "Checks"), output = folder.appending(path: "out")
        do {
            try? FileManager.default.removeItem(at: output)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try await rules(FileManager.default.temporaryDirectory.appending(path: "snap-checks-\(UUID().uuidString)"))
            let files = try FileManager.default.contentsOfDirectory(at: folder.appending(path: "in"), includingPropertiesForKeys: nil)
            try await render(files, into: output)
            print(failures == 0 ? "PASS" : "\(failures) failed")
        } catch {
            print("FAIL \(error)")
        }
        exit(0)
    }
}
#endif
#endif
