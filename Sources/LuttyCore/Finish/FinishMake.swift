import Foundation

// What Style & Send makes from the set: separate files, a carousel, a short Reel, or several of them in one press.

public enum FinishMake: String, CaseIterable, Identifiable, Sendable {
    /// A separate file for each photo and video.
    case files
    /// Numbered slides in one folder.
    case carousel
    /// One video of the whole set.
    case reel
    public var id: Self { self }

    public var title: String {
        switch self {
        case .files: "Files"
        case .carousel: "Carousel"
        case .reel: "Reel"
        }
    }

    public var detail: String {
        switch self {
        case .files: "A separate file for each photo and video."
        case .carousel: "Numbered slides in one folder, in the order of the grid."
        case .reel: "One video of the whole set, with your edits."
        }
    }

    /// With fewer files than this it cannot be made.
    public var minimum: Int { self == .files ? 1 : CarouselBatchPlan.minimumSlideCount }
}

/// What is switched on, and what that comes to for a set of a given size.
public struct FinishMakes: Equatable, Sendable {
    public private(set) var chosen: Set<FinishMake>

    public init(_ chosen: Set<FinishMake> = [.files]) { self.chosen = chosen.isEmpty ? [.files] : chosen }

    /// As it is remembered.
    public init(saved: [String]?) { self.init(Set((saved ?? []).compactMap(FinishMake.init(rawValue:)))) }
    public var saved: [String] { FinishMake.allCases.filter(chosen.contains).map(\.rawValue) }

    /// What a set of `count` files makes. One file is always sent as a file, whatever was chosen for the last set.
    public func made(from count: Int) -> [FinishMake] {
        let possible = FinishMake.allCases.filter { chosen.contains($0) && count >= $0.minimum }
        return possible.isEmpty ? [.files] : possible
    }

    /// False when it is the only one that would be made, which stays on.
    @discardableResult
    public mutating func toggle(_ make: FinishMake, count: Int) -> Bool {
        if made(from: count) == [make], chosen.contains(make) || make == .files { return false }
        if chosen.remove(make) == nil { chosen.insert(make) }
        return true
    }
}

public extension FinishWords {
    /// The solid button: "Export 12 + Carousel + Reel".
    static func export(_ makes: [FinishMake], count: Int) -> String {
        "Export " + makes.map { $0 == .files ? "\(count)" : $0.title }.joined(separator: " + ")
    }

    /// The same as a sentence says it: "12 files, a carousel and a Reel".
    static func things(_ makes: [FinishMake], count: Int, noun: FinishNoun) -> String {
        let things = makes.map { make in
            switch make {
            case .files: noun.counted(count)
            case .carousel: "a carousel"
            case .reel: "a Reel"
            }
        }
        guard things.count > 1, let last = things.last else { return things.first ?? "" }
        return things.dropLast().joined(separator: ", ") + " and " + last
    }
}
