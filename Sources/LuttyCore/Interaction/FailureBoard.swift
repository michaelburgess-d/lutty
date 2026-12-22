import Foundation

/// A failure the person hasn't dealt with yet.
package struct FailureNotice: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let failure: FailureText
    /// It stopped something the person asked to see, so it shows over Full Screen Preview too.
    package let blocksViewing: Bool
    /// How many times in a row the same thing failed the same way.
    package fileprivate(set) var count = 1

    package init(id: UUID = UUID(), failure: FailureText, blocksViewing: Bool = false) {
        self.id = id
        self.failure = failure
        self.blocksViewing = blocksViewing
    }
}

/// The failures waiting to be read. Each stays until it is dismissed or the same action succeeds. An action has one
/// entry at most: failing again replaces it, and failing in the same words only counts up.
package struct FailureBoard: Equatable, Sendable {
    /// More than this is a list nobody reads. The oldest go first; Activity keeps their details.
    package static let limit = 5

    /// Newest first.
    package private(set) var notices: [FailureNotice] = []

    package init() {}

    package var current: FailureNotice? { notices.first }

    /// Adds a failure and returns its entry. A repeat keeps its identity, so an open popover stays open.
    @discardableResult
    package mutating func post(_ notice: FailureNotice) -> FailureNotice {
        if let index = notices.firstIndex(where: {
            $0.failure.doing == notice.failure.doing && $0.failure.text == notice.failure.text
        }) {
            var repeated = notices.remove(at: index)
            repeated.count += 1
            notices.insert(repeated, at: 0)
            return repeated
        }
        notices.removeAll { $0.failure.doing == notice.failure.doing }
        notices.insert(notice, at: 0)
        if notices.count > Self.limit { notices.removeLast(notices.count - Self.limit) }
        return notice
    }

    /// The action worked, so its earlier failure no longer matters. Returns false when there was none.
    @discardableResult
    package mutating func resolve(_ doing: String) -> Bool {
        let before = notices.count
        notices.removeAll { $0.failure.doing == doing }
        return notices.count != before
    }
}

/// A row in Activity that may have failed.
package protocol RecordedFailure {
    /// What failed, in the words given to `FailureText(doing:)`. Nil for a row that names no action.
    var failedAction: String? { get }
    /// The row only keeps the reason for a failure. It isn't work that ran.
    var isProblem: Bool { get }
    /// The action has worked since, or the person dismissed the failure, so the row no longer asks for attention.
    var isSettled: Bool { get set }
}

extension Array where Element: RecordedFailure {
    /// Call when `doing` works or its failure is dismissed. Rows that only kept its reason go. Work that ran stays in
    /// the history but stops counting as a problem.
    package mutating func settleFailure(doing: String) {
        removeAll { $0.isProblem && $0.failedAction == doing }
        for index in indices where self[index].failedAction == doing { self[index].isSettled = true }
    }
}

/// Which status messages are results worth a line in the status bar. File names, counts, progress and tool
/// instructions are not: the bar, Activity and the tool's own section already show them.
package enum StatusLine {
    package static let idle = "Open a folder or drop files to start."

    package static func result(_ status: String, isToolHint: Bool = false) -> String? {
        let status = status.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isToolHint, status != idle, let last = status.last, last != "…" else { return nil }
        if ".!?".contains(last), status.contains(" ") { return status }
        let openings = ["Queued ", "Exported ", "Exporting ", "Download ", "Cancelled "]
        return openings.contains(where: status.hasPrefix) ? status : nil
    }
}
