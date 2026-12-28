import Foundation
import LuttyCore
import LuttyFoundation

/// A draft's initial edits. All the inputs stay available for a different choice.
struct ArrivalFinish: Sendable {
    var picks: [URL] = []
    var clocks = CameraClocks()
    var edits: [String: LibrarySnapshot.Edit] = [:]
    var explanation = ""
    var makes: [String]?

    static func prepare(_ files: [URL], offsets: [Int], ratings: [Int], starred: Set<String>, limit: Int,
                        target: ArrivalTargetChoice, reel: Bool) async throws -> Self {
        let analyses = try await CullAnalyzer().analyzeBatch(files)
        let stars = Dictionary(zip(files, ratings)) { first, _ in first }
        let photos = files.filter { GradeEngine.isStill($0) }
        let groups = CullGrouper.group(urls: photos, analyses: analyses, cameraStars: stars)
        var bursts = CullBrowsing.burstKeys(groups)
        let raw = photos.filter { $0.pathExtension.lowercased() == "arw" }
        var references = Set<URL>()
        for folder in Dictionary(grouping: raw, by: { $0.deletingLastPathComponent() }).values where folder.count >= 3 {
            guard let sets = try? await RawBurstProof.groups(in: folder) else {
                try Task.checkCancellation()
                continue
            }
            for bracket in sets.hdr {
                let key = bracket.reference.url.path
                references.insert(bracket.reference.url)
                for frame in [bracket.short, bracket.reference, bracket.long] { bursts[frame.url] = key }
            }
            for burst in sets.clean + sets.night {
                guard let key = burst.first?.url.path else { continue }
                for frame in burst where !references.contains(frame.url) { bursts[frame.url] = key }
            }
        }
        try Task.checkCancellation()
        let chosen = select(files, analyses: analyses, stars: stars, starred: starred, bursts: bursts,
                            references: references, limit: limit)
        var result = ArrivalFinish(picks: chosen)
        if offsets.contains(where: { $0 != 0 }) {
            // The project stores one correction per camera identity. Two identical models
            // with different offsets can only share the explicit order of the chosen files.
            var corrections: [String: Set<Int>] = [:]
            let metadata = (try? await MediaMetadataReader.readCatalog(files)) ?? [:]
            try Task.checkCancellation()
            for (url, offset) in zip(files, offsets) {
                guard let info = metadata[url], let key = CameraClocks.cameraKey(make: info.make, model: info.model) else { continue }
                corrections[key, default: []].insert(offset)
            }
            result.clocks = CameraClocks(offsets: corrections.compactMapValues { values -> Double? in
                guard values.count == 1, let offset = values.first else { return nil }
                return Double(offset)
            })
        }
        let scenes = await FinishScene.read(chosen, cameraClocks: result.clocks)
        let pictures = FinishPictures(), matcher = ShotMatcher()
        var anchors: [ShotMatchInput] = []
        var matched = 0, cropped = 0
        var reasons: [String] = []
        let crop: FinishCrop
        switch target.rawName {
        case "instagram-square": crop = .square
        case "instagram-story": crop = .story
        case "instagram-feed", "instagram-portrait": crop = .portrait
        default: crop = .full
        }
        for url in chosen {
            try Task.checkCancellation()
            let key = LibraryPathKey.normalizedFilePath(url.path)
            let why = starred.contains(key) ? "Five stars" : references.contains(url) ? "Middle exposure" :
                BestMoment.reason(analyses[url] ?? .failed(), stars: stars[url] ?? 0)
            reasons.append("\(url.lastPathComponent) — \(why)")
            var grade = Grade()
            grade.input = PreviewMedia.defaultInput(for: url, inherited: nil)
            var edit = LibrarySnapshot.Edit()
            edit.input = grade.input.rawValue
            let input = ShotMatchInput(url: url, grade: grade)
            if let scene = scenes[url] {
                if let anchor = anchors.first(where: { scenes[$0.url]?.isSameLight(as: scene) == true }) {
                    edit.shotMatch = try? await matcher.match(target: input, reference: anchor, referenceMode: .light)
                    if edit.shotMatch != nil { matched += 1 }
                } else {
                    anchors.append(input)
                }
            }
            if crop != .full, let quick = try? await pictures.quick(url, grade: grade) {
                let framed = FinishEdit(crop: crop).applied(to: grade, subjects: quick.subjects)
                if let area = framed.cropRectangle, !quick.subjects.cutsFace(in: area) {
                    edit.crop = framed.crop.rawValue
                    edit.rectangle = area
                    cropped += 1
                }
            }
            if edit.rectangle != nil || edit.shotMatch != nil { result.edits[key] = edit }
        }
        try Task.checkCancellation()
        var makes: Set<FinishMake> = [.files]
        if chosen.count >= FinishMake.carousel.minimum {
            makes.insert(.carousel)
            if reel { makes.insert(.reel) }
        }
        result.makes = FinishMakes(makes).saved
        result.explanation = "Selected \(chosen.count) in capture order. Matched light on \(matched) and cropped \(cropped). "
            + "Style & Send can make \(FinishMake.allCases.filter(makes.contains).map(\.title).joined(separator: ", ")). "
            + reasons.joined(separator: ". ")
        return result
    }

    static func select(_ files: [URL], analyses: [URL: CullAnalysis], stars: [URL: Int], starred: Set<String>,
                       bursts: [URL: String], references: Set<URL>, limit: Int) -> [URL] {
        func priority(_ url: URL) -> Int {
            if starred.contains(LibraryPathKey.normalizedFilePath(url.path)) { return 2 }
            if references.contains(url) { return 1 }
            return 0
        }
        func score(_ url: URL) -> Float {
            BestMoment.score(analyses[url] ?? .failed(), stars: stars[url] ?? 0)
        }
        var best: [String: URL] = [:]
        for url in files {
            let key = bursts[url] ?? url.path
            if let old = best[key], (priority(old), score(old)) >= (priority(url), score(url)) { continue }
            best[key] = url
        }
        let candidates = files.filter { best[bursts[$0] ?? $0.path] == $0 }
        let ranked = candidates.sorted { (priority($0), score($0)) > (priority($1), score($1)) }
        let limit = max(1, limit)
        var selected = Set(ranked.filter { priority($0) == 2 }.prefix(limit))
        // Reserve a place for the strongest usable clip in a mixed shoot.
        if selected.count < limit, !selected.contains(where: { GradeEngine.isVideo($0) }),
           let clip = ranked.first(where: { GradeEngine.isVideo($0) && score($0) >= CullActions.suggestMinimumScore }) {
            selected.insert(clip)
        }
        let pictures = CullBrowsing.candidates(candidates, analyses: analyses, bursts: bursts,
            stars: { stars[$0] ?? 0 }, mark: { selected.contains($0) ? .pick : .unmarked })
        let clipCount = selected.filter { GradeEngine.isVideo($0) }.count
        let suggested = CullActions.suggestChanges(pictures, analyses: analyses, count: limit - clipCount)
        selected.formUnion(suggested.keys)
        if selected.isEmpty, let first = ranked.first { selected.insert(first) }
        return files.filter(selected.contains)
    }
}
