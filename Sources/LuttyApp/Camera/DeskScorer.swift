import Foundation
import LuttyCamera
import LuttyCore

/// Scores the pictures on the card from the camera's small previews, and finds which belong to one burst. No file is
/// copied for it, and it only runs while the person waits for nothing.
@MainActor
final class DeskScorer {
    typealias Load = @MainActor (RollItem) async throws -> (preview: Data, photo: URL?)

    /// Hears the scores so far, several times a second at most.
    var found: (([RollItem.ID: RollScore], [RollItem.ID: String]) -> Void)?
    private(set) var isRunning = false

    private var items: [URL: RollItem] = [:]
    private var analyses: [URL: CullAnalysis] = [:]
    /// The starred ones, which go first.
    private var first: [URL] = []
    private var queue: CullAnalysisQueue?
    private var centre: URL?
    /// Handed out in this run, so none is scored twice.
    private var taken: Set<URL> = []
    private let prints = CullFeaturePrintCache()
    private var task: Task<Void, Never>?
    private var publishing: Task<Void, Never>?
    private var isStale = false

    /// Starts, or goes on with a longer list. `photos` are newest first. `width` is how many go side by side.
    func score(_ photos: [RollItem], first starred: [RollItem.ID], width: Int, load: @escaping Load) {
        let urls = photos.map { Self.url($0.id) }
        items = Dictionary(zip(urls, photos), uniquingKeysWith: { first, _ in first })
        first = starred.map(Self.url)
        queue = CullAnalysisQueue(order: urls, pending: Set(urls.filter { analyses[$0] == nil }))
        guard !isRunning, !photos.isEmpty else { return }
        isRunning = true
        taken = []
        task = Task { [weak self] in
            // A longer list may arrive while the last ones are finished.
            repeat {
                await withTaskGroup(of: Void.self) { group in
                    for _ in 0..<width { group.addTask { [weak self] in await self?.work(load) } }
                }
            } while !Task.isCancelled && self?.queue?.isEmpty == false
            if !Task.isCancelled { self?.isRunning = false }
        }
    }

    /// The pictures near this one go next.
    func follow(_ id: RollItem.ID?) { centre = id.map(Self.url) }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    func clear() {
        stop()
        publishing?.cancel()
        publishing = nil
        items = [:]
        analyses = [:]
        queue = nil
    }

    private func work(_ load: Load) async {
        while !Task.isCancelled, let (url, item) = next() {
            let date = Self.date(item)
            var analysis = await Task.detached(priority: .utility) { DeskScoreStore.standard.analysis(of: item.id, taken: date) }.value
            if analysis == nil {
                // One that cannot be read simply has no score.
                guard let picture = try? await load(item) else { continue }
                analysis = await Task.detached(priority: .utility) {
                    let new = try? await CullAnalyzer.analyzePreview(picture.preview, of: picture.photo, captureDate: date)
                    if let new { DeskScoreStore.standard.save(new, for: item.id) }
                    return new
                }.value
            }
            guard !Task.isCancelled, items[url] != nil else { return }
            guard let analysis else { continue }
            analyses[url] = analysis
            publish()
        }
    }

    private func next() -> (URL, RollItem)? {
        while var line = queue {
            let starred = first.isEmpty ? nil : first.removeFirst()
            let url = starred ?? line.next(limit: 1, around: centre).first
            queue = line
            guard let url else { return nil }
            if analyses[url] == nil, let item = items[url], taken.insert(url).inserted { return (url, item) }
        }
        return nil
    }

    private func publish() {
        isStale = true
        guard publishing == nil else { return }
        publishing = Task { [weak self] in
            var pause = Duration.milliseconds(400)
            while !Task.isCancelled, let self, isStale {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled else { return }
                isStale = false
                let began = ContinuousClock.now
                let analyses = analyses, prints = prints
                let (scores, bursts) = await Task.detached(priority: .utility) { Self.sort(analyses, prints) }.value
                guard !Task.isCancelled else { return }
                found?(scores, bursts)
                // Finding bursts takes longer the more there are, and must not take the time scoring needs.
                pause = max(.milliseconds(400), began.duration(to: .now) * 8)
            }
            if !Task.isCancelled { self?.publishing = nil }
        }
    }

    private nonisolated static func sort(_ analyses: [URL: CullAnalysis],
                                         _ prints: CullFeaturePrintCache) -> ([RollItem.ID: RollScore], [RollItem.ID: String]) {
        var scores: [RollItem.ID: RollScore] = [:], bursts: [RollItem.ID: String] = [:]
        for (url, analysis) in analyses where !analysis.analysisFailed { scores[id(url)] = RollScore(analysis) }
        for group in CullGrouper.group(urls: Array(analyses.keys), analyses: analyses, featurePrints: prints) where group.members.count > 1 {
            let key = CullBrowsing.groupKey(group)
            for member in group.members { bursts[id(member)] = key }
        }
        return (scores, bursts)
    }

    /// Culling works with URLs. A picture on a card gets one of its own, which names no file.
    private nonisolated static func url(_ id: RollItem.ID) -> URL {
        var parts = URLComponents()
        parts.scheme = "lutty-camera"
        parts.host = ""
        parts.path = "/" + id
        return parts.url ?? URL(filePath: "/" + id)
    }

    private nonisolated static func id(_ url: URL) -> RollItem.ID { String(url.path(percentEncoded: false).dropFirst()) }

    private nonisolated static func date(_ item: RollItem) -> Date {
        Date(timeIntervalSince1970: Double(item.taken.milliseconds) / 1000)
    }
}

extension RollScore {
    init(_ analysis: CullAnalysis) {
        let problem = analysis.issues.first.map { issue in
            switch issue {
            case .blurry: "Blurred"
            case .eyesClosed: "Eyes closed"
            case .overexposed: "Too bright"
            case .underexposed: "Too dark"
            case .utility: "Maybe not a photo"
            }
        }
        self.init(value: analysis.compositeScore,
                  isWeak: analysis.isBlurry || analysis.isOverexposed || analysis.isUnderexposed || analysis.isUtility == true,
                  problem: problem, closeUp: analysis.comparisonPoint)
    }
}

/// Scores of earlier visits, one small file for each picture, so a card is only scored once. macOS may empty the folder.
struct DeskScoreStore: Sendable {
    static let standard = DeskScoreStore(folder: CameraFolders.base("LUTTY_CACHE_DIR", or: .cachesDirectory).appending(path: "Camera Scores"))
    private static let limit = 20_000

    let folder: URL

    private func file(_ id: RollItem.ID) -> URL {
        folder.appending(path: String(id.map { $0.isLetter || $0.isNumber || "-_#".contains($0) ? $0 : "_" }.prefix(120)) + ".score")
    }

    func analysis(of id: RollItem.ID, taken: Date) -> CullAnalysis? {
        guard let data = try? Data(contentsOf: file(id)), let analysis = try? PropertyListDecoder().decode(CullAnalysis.self, from: data),
              analysis.version == CullAnalysis.currentVersion, analysis.captureDate == taken else { return nil }
        return analysis
    }

    func save(_ analysis: CullAnalysis, for id: RollItem.ID) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(analysis) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: file(id), options: .atomic)
    }

    /// Removes the oldest ones above the limit.
    func trim() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        guard files.count > Self.limit else { return }
        func date(_ file: URL) -> Date { (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        for file in files.map({ ($0, date($0)) }).sorted(by: { $0.1 < $1.1 }).prefix(files.count - Self.limit) {
            try? FileManager.default.removeItem(at: file.0)
        }
    }
}
