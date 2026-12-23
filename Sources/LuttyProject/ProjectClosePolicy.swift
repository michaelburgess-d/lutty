import Foundation
import LuttySettings

/// The answer to "Do you want to save this project?" when a project that was never saved is closed.
public enum UnsavedProjectChoice: Equatable, Sendable {
    case save
    case dontSave
    case cancel
}

/// What happens to a project's files when it is closed.
public enum ProjectDisposal: Equatable, Sendable {
    /// The files stay where they are.
    case keep
    /// The person chose not to save, and Settings says to keep a copy. The files stay where the Project Hub finds them.
    case keepToRecover
    /// The person chose not to save. The files go to the Trash, so the choice can be taken back.
    case moveToTrash
    /// Nobody changed the project, so there is nothing to keep.
    case removeUntouched

    /// The project stays on disk, so everything it still has to save must be written.
    public var keepsFiles: Bool { self == .keep || self == .keepToRecover }
}

/// Decides what closing or quitting does to the open project.
public enum ProjectClosePolicy {
    /// - Parameters:
    ///   - isReadOnly: another copy of Lutty has the project, so its files are never touched.
    ///   - isPractice: a tutorial made the project and it holds only Lutty's samples. Nobody is asked about it, and it
    ///     goes to the Trash rather than waiting on the Project Hub as unsaved work.
    ///   - choice: the person's answer, or nil when they were not asked.
    ///   - dontSave: what the person wants Don’t Save to do.
    public static func disposal(
        neverSaved: Bool,
        hasUserChanges: Bool,
        isReadOnly: Bool = false,
        isCaptureSession: Bool = false,
        isPractice: Bool = false,
        choice: UnsavedProjectChoice? = nil,
        dontSave: DontSaveChoice = .standard
    ) -> ProjectDisposal {
        guard neverSaved, !isReadOnly else { return .keep }
        if isCaptureSession || !hasUserChanges { return .removeUntouched }
        if isPractice, choice == nil { return .moveToTrash }
        guard choice == .dontSave else { return .keep }
        switch dontSave {
        case .moveToTrash: return .moveToTrash
        case .keepCopy: return .keepToRecover
        }
    }
}

extension ProjectClosePolicy {
    /// Whether ending a tutorial closes the open project. Only its own practice project is closed: the person may
    /// have opened or created another one meanwhile.
    public static func tutorialCloses(openProject: UUID?, practiceProject: UUID?) -> Bool {
        openProject != nil && openProject == practiceProject
    }
}

/// Work that is using the open project's files. Copying or moving the project would leave some of it behind.
public enum ProjectRunningWork: Equatable, Sendable {
    case recording
    /// Already stopped; the files are still being written.
    case finishingRecording
    case onAir
    case exporting
    /// Its folder is still being read, or the files just chosen for it are still on their way.
    case loadingMedia

    /// What to wait for, or nil when nothing is in the way.
    /// - Parameter copiesMedia: the files are copied in as well. One that isn't in the project yet would be left out,
    ///   and a new Reel or Talk would start without it.
    public init?(
        isFinishingRecording: Bool = false, isRecording: Bool = false, isOnAir: Bool = false, isExporting: Bool = false,
        isLoadingMedia: Bool, copiesMedia: Bool
    ) {
        if isFinishingRecording { self = .finishingRecording }
        else if isRecording { self = .recording }
        else if isOnAir { self = .onAir }
        else if isExporting { self = .exporting }
        else if isLoadingMedia, copiesMedia { self = .loadingMedia }
        else { return nil }
    }

    /// Why the project can't be saved elsewhere, renamed, duplicated or filled with its media yet.
    public var reasonToWait: String {
        switch self {
        case .recording: "Stop recording first."
        case .finishingRecording: "Wait for the recording to finish saving."
        case .onAir: "Go off air first."
        case .exporting: "Wait for the export to finish, or cancel it first."
        case .loadingMedia: "Wait for the photos and videos to finish loading."
        }
    }
}

/// Asked before closing or quitting loses changes that couldn’t be saved. Without a project the changes are to the
/// library: styles, recent folders and profile order.
public struct LostChangesQuestion: Equatable, Sendable {
    public let title: String
    public let message: String
    public let keepTitle: String
    public let loseTitle: String

    public init(projectName: String?, quitting: Bool) {
        let ending = "If you \(quitting ? "quit" : "close it") now, those changes are lost."
        if let projectName {
            title = "Lutty couldn’t save your last changes to ‘\(projectName)’."
            message = "Keep the project open, check that its disk is connected and has space, then save again. " + ending
            keepTitle = "Keep Open"
        } else {
            title = "Lutty couldn’t save your last changes to the library."
            message = quitting
                ? "Check that your disk has space, then quit again. " + ending
                : "Check that your disk has space, then try again. If you go on now, those changes are lost."
            keepTitle = quitting ? "Don’t Quit" : "Cancel"
        }
        loseTitle = quitting ? "Quit Without Saving"
            : projectName == nil ? "Go On Without Saving" : "Close Without Saving"
    }
}

/// The question asked before closing, or quitting with, a project that was never saved. It says what Don’t Save
/// will do, so it always matches `ProjectClosePolicy`.
public struct UnsavedProjectQuestion: Equatable, Sendable {
    public let title: String
    public let message: String
    /// Don’t Save takes the project away from where Lutty finds it.
    public let dontSaveIsDestructive: Bool

    public init(projectName: String, quitting: Bool, dontSave: DontSaveChoice) {
        title = "Do you want to save ‘\(projectName)’\(quitting ? " before quitting" : "")?"
        let originals = "Your original photos and videos aren’t affected."
        switch dontSave {
        case .moveToTrash:
            message = "If you don’t save it, Lutty moves it to the Trash. \(originals)"
            dontSaveIsDestructive = true
        case .keepCopy:
            message = "If you don’t save it, Lutty keeps a copy that you can restore from the Project Hub. \(originals)"
            dontSaveIsDestructive = false
        }
    }
}

/// The question to ask before quitting or closing stops something live. One question covers everything that is
/// running, so the person is never asked twice in a row.
public struct LiveWorkQuestion: Equatable, Sendable {
    public enum Recording: Equatable, Sendable {
        case none
        case running
        /// Already stopped; the files are still being written.
        case finishing
    }

    public enum Action: Equatable, Sendable {
        case quit
        case closeProject
    }

    public let title: String
    public let message: String
    public let confirmTitle: String
    public let cancelTitle: String

    /// Asked before quitting stops originals being copied from a camera or card.
    public static let copyingFromCamera = LiveWorkQuestion(
        title: "Quit before all the pictures are copied?",
        message: "The ones copied so far stay on this Mac. The rest are still on the card.",
        confirmTitle: "Stop Copying and Quit",
        cancelTitle: "Keep Copying")

    private init(title: String, message: String, confirmTitle: String, cancelTitle: String) {
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancelTitle = cancelTitle
    }

    /// Returns nil when nothing is live, so there is nothing to ask.
    public init?(action: Action, recording: Recording, isOnAir: Bool) {
        let quitting = action == .quit
        let then = quitting ? "Quit" : "Close"
        let ask = quitting ? "Quit Lutty?" : "Close this project?"
        let gerund = quitting ? "quitting" : "closing"
        let offAir = "People in your meeting will stop seeing your programme."
        let finishFiles = "Lutty will stop the recording and finish writing this take’s files before \(gerund). "
            + "Nothing recorded so far is lost."
        switch (recording, isOnAir) {
        case (.none, false):
            return nil
        case (.none, true):
            title = "You are on air. \(ask)"
            message = offAir
            confirmTitle = "Go Off Air and \(then)"
            cancelTitle = "Cancel"
        case (.running, false):
            title = quitting ? "Stop recording and quit?" : "Stop recording and close this project?"
            message = finishFiles
            confirmTitle = "Stop Recording and \(then)"
            cancelTitle = "Keep Recording"
        case (.running, true):
            title = "You are on air and recording. \(ask)"
            message = "\(offAir) \(finishFiles)"
            confirmTitle = "Stop Both and \(then)"
            cancelTitle = "Cancel"
        case (.finishing, false):
            title = "Lutty is finishing the recording…"
            message = "This take’s files are still being written. Lutty can \(then.lowercased()) as soon as they are done."
            confirmTitle = "\(then) When Finished"
            cancelTitle = quitting ? "Don’t Quit" : "Keep Project Open"
        case (.finishing, true):
            title = "You are on air. \(ask)"
            message = "\(offAir) Lutty will finish writing the last take’s files before \(gerund)."
            confirmTitle = "Go Off Air and \(then)"
            cancelTitle = "Cancel"
        }
    }
}

/// Chooses what an ordinary launch shows.
public enum ProjectStartupPolicy {
    public enum Destination: Equatable, Sendable {
        case hub
        case project(URL)
        /// The last project could not be opened. The message says why, for the Project Hub to show.
        case hubBecause(String)
    }

    /// The project used last: a saved one, or one that was never saved if it was changed more recently.
    ///
    /// - Parameters:
    ///   - skipsReopening: something else decides what opens, such as ⌥ held at launch or a file opened from Finder.
    ///   - lastAttemptFailed: Lutty stopped while reopening a project last time. Opening it again could trap the
    ///     person in the same crash.
    ///   - declined: unsaved projects the person answered Don’t Save for. They wait in the Project Hub instead.
    public static func destination(
        reopensLastProject: Bool,
        skipsReopening: Bool = false,
        lastAttemptFailed: Bool = false,
        recents: [ResolvedRecentProject],
        unsaved: [ScratchProjectSummary],
        declined: Set<UUID> = [],
        isOpenElsewhere: (URL) -> Bool = ProjectPackageStore.isLockedExclusively(at:)
    ) -> Destination {
        guard reopensLastProject, !skipsReopening else { return .hub }
        let recent = recents.max { $0.entry.lastOpenedAt < $1.entry.lastOpenedAt }
        let newestUnsaved = unsaved.filter { !declined.contains($0.id) }.max { $0.modifiedAt < $1.modifiedAt }
        let name: String
        let url: URL?
        if let newestUnsaved, newestUnsaved.modifiedAt > (recent?.entry.lastOpenedAt ?? .distantPast) {
            name = newestUnsaved.name
            url = newestUnsaved.packageURL
        } else if let recent {
            name = recent.entry.name
            if recent.isUnmountedVolume {
                return .hubBecause("Lutty couldn’t reopen ‘\(name)’ because its disk isn’t connected.")
            }
            url = recent.isAvailable ? recent.resolvedURL : nil
        } else {
            return .hub
        }
        if lastAttemptFailed {
            return .hubBecause("Lutty closed unexpectedly while reopening ‘\(name)’, so it wasn’t opened this time.")
        }
        guard let url else {
            return .hubBecause("Lutty couldn’t reopen ‘\(name)’ because it was moved or deleted.")
        }
        if isOpenElsewhere(url) {
            return .hubBecause("‘\(name)’ is already open in another copy of Lutty.")
        }
        return .project(url)
    }
}

extension ProjectKind {
    /// Window subtitle under a project's name. Says "Not saved yet" only once there is something to save, and
    /// leaves out the kind when the name already says it.
    public func windowSubtitle(
        projectName: String,
        neverSaved: Bool,
        hasUserChanges: Bool,
        isReadOnly: Bool = false
    ) -> String {
        [
            projectName == untitledName ? nil : displayName,
            isReadOnly ? "Read only" : (neverSaved && hasUserChanges ? "Not saved yet" : nil),
        ].compactMap { $0 }.joined(separator: " · ")
    }
}
