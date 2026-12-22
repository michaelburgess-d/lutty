import Foundation

/// Lets one thing at a time open, save, copy or close the project. A second one waits its turn, because each swaps
/// the open project underneath the other. A step inside a transition, such as the close inside Open, runs straight
/// through.
@MainActor
public final class ProjectTransitionGate {
    /// The task the running transition belongs to.
    private var running: Int?
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// Whether the calling task is inside the running transition. A new `Task` started from inside one isn't: it could
    /// be anything the person did meanwhile, such as opening a project from Finder while a question is on screen.
    public var isInside: Bool { running != nil && running == Self.currentTask }

    private static var currentTask: Int? { withUnsafeCurrentTask { $0?.hashValue } }

    public func run(_ operation: @MainActor () async -> Void) async {
        if isInside {
            await operation()
            return
        }
        while running != nil {
            await withCheckedContinuation { waiting.append($0) }
        }
        running = Self.currentTask
        defer {
            running = nil
            let next = waiting
            waiting = []
            for continuation in next { continuation.resume() }
        }
        await operation()
    }
}

/// Closing or quitting asks about everything first. Nothing is stopped, cancelled or saved until every question has
/// been answered, so a Cancel at the last one leaves everything running.
@MainActor
public enum ProjectCloseSequence {
    public typealias Question = @MainActor () async -> Bool
    public typealias Step = @MainActor () async -> Void

    /// Returns `false` when the person chose to stay, with none of `steps` run.
    public static func run(asking questions: [Question], then steps: [Step]) async -> Bool {
        for question in questions {
            guard await question() else { return false }
        }
        for step in steps { await step() }
        return true
    }
}
