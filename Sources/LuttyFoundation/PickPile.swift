import Foundation

/// What a person decided about a photo or clip. A pick is a five-star picture, as it is on the camera.
public enum MediaMark: String, CaseIterable, Codable, Sendable {
    case unmarked, pick, reject

    public var title: String {
        switch self {
        case .unmarked: "No Stars"
        case .pick: "Five Stars"
        case .reject: "Reject"
        }
    }

    /// What counts when the person chose nothing in Lutty: five stars given on the camera are a pick.
    public init(chosen: MediaMark?, cameraStars: Int) {
        self = chosen ?? (cameraStars >= 5 ? .pick : .unmarked)
    }
}

/// The three piles a shoot is sorted into. The raw values are the keys that open them.
public enum PickPile: Int, CaseIterable, Identifiable, Sendable {
    case picks = 1, review, all
    public var id: Self { self }
}

/// What sorting needs to know about one picture, whether it is a file, or still on the card.
public struct PickCandidate<ID: Hashable & Sendable>: Sendable {
    public var id: ID
    public var mark: MediaMark
    /// Stars given on the camera, 0 to 5. Lutty shows them and never changes them.
    public var cameraStars: Int
    /// The burst it belongs to, or nil.
    public var burst: String?
    /// How good it looks, higher is better. Nil until it is scored.
    public var score: Float?
    /// When available, a whole-frame comparison that already includes camera stars.
    public var momentScore: Float?
    /// Blurred, badly exposed or not really a photo.
    public var isWeak: Bool
    /// Already delivered or imported, so it is not asked about again.
    public var isHandled: Bool

    public init(_ id: ID, mark: MediaMark = .unmarked, cameraStars: Int = 0, burst: String? = nil, score: Float? = nil,
                isWeak: Bool = false, isHandled: Bool = false, momentScore: Float? = nil) {
        self.id = id
        self.mark = mark
        self.cameraStars = cameraStars
        self.burst = burst
        self.score = score
        self.momentScore = momentScore
        self.isWeak = isWeak
        self.isHandled = isHandled
    }

    /// The same picture under another name, such as its place in a list, which is much quicker to look up than a file.
    public func identified<Other>(as other: Other) -> PickCandidate<Other> {
        PickCandidate<Other>(other, mark: mark, cameraStars: cameraStars, burst: burst, score: score, isWeak: isWeak,
                             isHandled: isHandled, momentScore: momentScore)
    }
}

/// One place in a pile: a picture, or the best of a burst standing for the rest of it.
public struct PickRow<ID: Hashable & Sendable>: Equatable, Sendable {
    public var id: ID
    /// The pictures it stands for, itself first. Marks made on a burst nobody opened apply as `PickOrder` says.
    public var members: [ID]

    public init(id: ID, members: [ID]) {
        self.id = id
        self.members = members
    }
}

/// The order of the piles and what a mark on a burst settles. Shared by the camera, Cull and the command line.
/// Cull names pictures by their places in a list. The versions made for that are ten times as quick as the general ones,
/// which matters on every step through a whole shoot.
public enum PickOrder {
    /// How many pictures after the one in view keep their place while scores are still arriving.
    public static let steadyAhead = 8

    /// The rows of a pile, for `pictures` in display order.
    ///
    /// - Picks are in display order.
    /// - Review holds what is still undecided. A burst is one row, and leaves once one of its pictures has five stars.
    ///   Pictures with one to four camera stars come first, most stars first, and weak ones come last.
    /// - All holds everything, each picture by itself.
    ///
    /// `shown` and `current` are the rows on screen and the picture in view. Rows up to it, and the next few, stay where
    /// they are, so nothing moves under the person's hands.
    @specialized(where ID == Int)
    public static func rows<ID>(_ pile: PickPile, of pictures: [PickCandidate<ID>], shown: [PickRow<ID>] = [],
                                current: ID? = nil) -> [PickRow<ID>] {
        switch pile {
        case .all: return pictures.map { PickRow(id: $0.id, members: [$0.id]) }
        case .picks: return pictures.filter { $0.mark == .pick }.map { PickRow(id: $0.id, members: [$0.id]) }
        case .review: return steady(review(pictures), shown: shown, current: current)
        }
    }

    /// The rows of the review pile in their own order, before anything keeps its place.
    @specialized(where ID == Int)
    public static func review<ID>(_ pictures: [PickCandidate<ID>]) -> [PickRow<ID>] {
        let settled = settledBursts(pictures)
        // Works with places instead of copies, because this runs after every mark on a whole shoot.
        var members: [String: [Int]] = [:], open: [Int] = []
        for (index, picture) in pictures.enumerated() where picture.mark == .unmarked && !picture.isHandled {
            guard let burst = picture.burst else {
                open.append(index)
                continue
            }
            guard !settled.contains(burst) else { continue }
            // A burst has the place of its first picture.
            if members[burst] == nil { open.append(index) }
            members[burst, default: []].append(index)
        }
        // Zero is the main part. One to four camera stars come before it and weak pictures after it.
        var tiers: [Int: [PickRow<ID>]] = [:]
        for index in open {
            let all = pictures[index].burst.flatMap { members[$0] } ?? [index]
            let head = all.dropFirst().reduce(index) { isBetter(pictures[$1], than: pictures[$0]) ? $1 : $0 }
            let tier = pictures[head].cameraStars > 0 ? -min(4, pictures[head].cameraStars) : pictures[head].isWeak ? 1 : 0
            tiers[tier, default: []].append(PickRow(id: pictures[head].id,
                                                    members: [pictures[head].id] + all.filter { $0 != head }.map { pictures[$0].id }))
        }
        return tiers.keys.sorted().flatMap { tiers[$0] ?? [] }
    }

    /// `sorted` with the rows up to the picture in view, and the next few, where they were in `shown`.
    @specialized(where ID == Int)
    public static func steady<ID>(_ sorted: [PickRow<ID>], shown: [PickRow<ID>], current: ID?) -> [PickRow<ID>] {
        guard let current, let now = shown.firstIndex(where: { $0.members.contains(current) }) else { return sorted }

        let steady = shown[...min(shown.count - 1, now + steadyAhead)].map(\.id)
        // Works with places instead of copies, because this runs on every step through a whole shoot.
        var places: [ID: Int] = [:]
        places.reserveCapacity(sorted.count)
        for (place, row) in sorted.enumerated() { for member in row.members { places[member] = place } }
        var isPlaced = Array(repeating: false, count: sorted.count), result: [PickRow<ID>] = []
        result.reserveCapacity(sorted.count)
        for place in steady.lazy.compactMap({ places[$0] }) where !isPlaced[place] {
            isPlaced[place] = true
            result.append(sorted[place])
        }
        for place in sorted.indices where !isPlaced[place] { result.append(sorted[place]) }
        return result
    }

    /// Bursts with at least one five-star picture. The rest of such a burst needs no decision, and is not rejected.
    @specialized(where ID == Int)
    public static func settledBursts<ID>(_ pictures: [PickCandidate<ID>]) -> Set<String> {
        Set(pictures.lazy.filter { $0.mark == .pick }.compactMap(\.burst))
    }

    /// What a mark on `row` changes. Rejecting a burst that was not opened rejects all of it, because its best was on
    /// screen. Five stars and clearing always mean the one picture in view.
    public static func targets<ID>(_ mark: MediaMark, on row: PickRow<ID>, isOpen: Bool) -> [ID] {
        mark == .reject && !isOpen ? row.members : [row.id]
    }

    private static func isBetter<ID>(_ one: PickCandidate<ID>, than other: PickCandidate<ID>) -> Bool {
        if let a = one.momentScore, let b = other.momentScore, a != b { return a > b }
        if one.cameraStars != other.cameraStars { return one.cameraStars > other.cameraStars }
        if one.isWeak != other.isWeak { return other.isWeak }
        return (one.score ?? -1) > (other.score ?? -1)
    }
}
