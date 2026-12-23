import Foundation

/// A RAW and the JPEG or HEIF the camera wrote with it are one picture. The RAW is the file shown and edited. Both files
/// stay in the project, so nothing is lost when one of them is moved or removed.
public struct PicturePairs: Equatable, Sendable {
    /// Taken this close together, in seconds, two files of one name are the same picture.
    static let window = 3.0
    public static let rawExtensions: Set<String> = ["arw"]
    static let companionExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "hif"]

    /// Each file's other half, both ways, for every pair including those shown as two files.
    private var mates: [URL: URL] = [:]
    /// Companions that are not shown, because their RAW stands for them.
    private var hidden: Set<URL> = []

    public init() {}

    /// Files whose facts are not read yet are paired by name alone, so a picture does not appear and then vanish.
    ///
    /// `isEdited` says whether a companion has work of its own, which must stay in view.
    public init(_ files: [URL], facts: (URL) -> CameraFacts?, isEdited: (URL) -> Bool) {
        var raws: [String: URL] = [:]
        for url in files where Self.rawExtensions.contains(url.pathExtension.lowercased()) { raws[Self.name(url)] = url }
        guard !raws.isEmpty else { return }
        var companions: [String: [URL]] = [:]
        for url in files where Self.companionExtensions.contains(url.pathExtension.lowercased()) {
            let name = Self.name(url)
            if raws[name] != nil { companions[name, default: []].append(url) }
        }
        for (name, found) in companions {
            // With both a JPEG and a HEIF nobody can say which one belongs to the RAW.
            guard let raw = raws[name], let companion = found.first, found.count == 1 else { continue }
            let own = facts(companion)
            if let one = facts(raw), let own {
                guard let first = one.captured, let second = own.captured, abs(first - second) <= Self.window else { continue }
            }
            mates[raw] = companion
            mates[companion] = raw
            if own?.showsBoth != true, !isEdited(companion) { hidden.insert(companion) }
        }
    }

    public var isEmpty: Bool { mates.isEmpty }

    /// The other file of a picture that is shown as one.
    public func mate(of url: URL) -> URL? {
        guard let mate = mates[url], hidden.contains(url) || hidden.contains(mate) else { return nil }
        return mate
    }

    /// The JPEG or HEIF of the pair `url` is in, shown or not.
    public func companion(of url: URL) -> URL? {
        guard let mate = mates[url] else { return nil }
        return Self.rawExtensions.contains(url.pathExtension.lowercased()) ? mate : url
    }

    /// The RAW of the pair `url` is in.
    public func raw(of url: URL) -> URL? { companion(of: url).flatMap { mates[$0] } }

    public func isHidden(_ url: URL) -> Bool { hidden.contains(url) }

    /// The file that stands for the picture `url` belongs to.
    public func shown(_ url: URL) -> URL { hidden.contains(url) ? mates[url] ?? url : url }

    /// `files` with one file for each picture.
    public func pictures(_ files: [URL]) -> [URL] { hidden.isEmpty ? files : files.filter { !hidden.contains($0) } }

    /// `changes` for both files of every picture in it. A change named for the RAW wins over one for its companion.
    public func covering<Value>(_ changes: [URL: Value]) -> [URL: Value] {
        guard !hidden.isEmpty else { return changes }
        var result = changes
        for (url, value) in changes {
            guard let mate = mate(of: url), changes[mate] == nil || isHidden(mate) else { continue }
            result[mate] = value
        }
        return result
    }

    /// Both files of every picture in `files`.
    public func covering(_ files: Set<URL>) -> Set<URL> {
        hidden.isEmpty ? files : files.union(files.compactMap(mate(of:)))
    }

    /// The stars of a picture. The camera may have written them in one of its two files only.
    public func stars(of url: URL, facts: (URL) -> CameraFacts?) -> Int {
        max(facts(url)?.stars ?? 0, mate(of: url).flatMap(facts)?.stars ?? 0)
    }

    /// The marks that new files get: five stars from the camera are a pick, and a file that joins a picture takes its mark.
    /// Only files without a mark of their own get one.
    public func marks(for new: Set<URL>, facts: (URL) -> CameraFacts?, mark: (URL) -> MediaMark) -> [URL: MediaMark] {
        var changes: [URL: MediaMark] = [:]
        for url in new where mark(url) == .unmarked {
            let mate = mate(of: url), theirs = mate.map(mark) ?? .unmarked
            if theirs != .unmarked {
                changes[url] = theirs
                continue
            }
            // A picture that was here before with five stars and no mark was cleared by the person.
            let wasCleared = mate.map { !new.contains($0) && (facts($0)?.stars ?? 0) >= 5 } ?? false
            guard stars(of: url, facts: facts) >= 5, !wasCleared else { continue }
            changes[url] = .pick
            if let mate { changes[mate] = .pick }
        }
        return changes
    }

    private static func name(_ url: URL) -> String {
        let path = url.path
        return String(path.prefix(upTo: path.lastIndex(of: ".") ?? path.endIndex)).lowercased()
    }
}
