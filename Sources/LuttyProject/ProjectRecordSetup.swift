import Foundation
import LuttyComposite

/// What a person sets up in Record that belongs to the project: the layout and what is attached to it.
/// Takes aren't part of it, because Lutty finds those by itself.
public struct ProjectRecordSetup: Equatable, Sendable {
    public var layout: CompositeLayout
    public var background: URL?
    public var content1: URL?
    public var content2: URL?
    public var displayPreset: String?
    public var recordsStream: Bool

    public init(
        layout: CompositeLayout,
        background: URL? = nil,
        content1: URL? = nil,
        content2: URL? = nil,
        displayPreset: String? = nil,
        recordsStream: Bool = false
    ) {
        self.layout = layout
        self.background = background
        self.content1 = content1
        self.content2 = content2
        self.displayPreset = displayPreset
        self.recordsStream = recordsStream
    }
}

/// Tells a person's changes to the Record setup from those Lutty makes when it opens or closes a project.
public struct ProjectRecordSetupWatch: Equatable, Sendable {
    private var known: ProjectRecordSetup?

    public init() {}

    /// A project has opened, or Lutty has applied a remembered setup. None of it is the person's change.
    public mutating func opened(with setup: ProjectRecordSetup) { known = setup }

    /// Lutty has changed the layout to suit the chosen sources. Anything else that has changed is still the person's.
    public mutating func matchedLayout(_ layout: CompositeLayout) { known?.layout = layout }

    /// The project is closing, so what is cleared after this isn't the person's change either.
    public mutating func closed() { known = nil }

    /// Whether the person has changed the setup since it was last looked at.
    public mutating func isChanged(by setup: ProjectRecordSetup) -> Bool {
        guard let before = known, before != setup else { return false }
        known = setup
        return true
    }
}
