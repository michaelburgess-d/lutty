import AppKit
import LuttyCore
import LuttyRecord
import SwiftUI

/// One thing Record has to say, with what to do about it. The inspector, the stage and the menu bar all draw these,
/// so they can never disagree. What is said comes from the tested rules in `LuttyRecord`.
struct RecordNotice: Identifiable {
    /// Where the notices are shown. Each place gets only what matters there.
    enum Place {
        case capture
        case stream
        case menuBar
    }

    struct Action: Identifiable {
        let title: String
        var isProminent = false
        var tint: Color?
        var disabledReason: String?
        let perform: @MainActor () -> Void

        var id: String { title }
    }

    /// Brings Capture or Stream on screen, then does the rest. The menu bar passes its own, since its notices are
    /// read while Lutty is hidden.
    typealias ShowRecord = @MainActor (_ then: @escaping @MainActor () -> Void) -> Void

    let id: String
    let severity: CaptureNoticeSeverity
    var title: String?
    let message: String
    var symbol: String?
    /// Information that can wait behind "More Information". A failure or the answer to something the person did never
    /// sets it.
    var canFold = false
    var actions: [Action] = []
    /// Left out only while the problem still blocks the person and clears itself.
    var dismiss: (@MainActor () -> Void)?

    static func missingID(_ stream: RecordStreamKind) -> String { "missing-\(stream.rawValue)" }

    /// The broadcast ended by itself.
    @MainActor
    static func offAir(_ reason: UnexpectedOffAir, stream: StreamWorkspace) -> RecordNotice {
        RecordNotice(
            id: "offAir", severity: .error, title: UnexpectedOffAir.title, message: reason.message,
            symbol: "dot.radiowaves.left.and.right",
            actions: [.init(title: UnexpectedOffAir.actionTitle, isProminent: true) { [weak stream] in
                stream?.goOnAirAgain()
            }],
            dismiss: { [weak stream] in stream?.dismissOffAirNotice() })
    }

    /// The screen feed stopped while on air and could not recover on its own.
    @MainActor
    static func screenFeedStopped(
        _ notice: ScreenFeedNotice,
        stream: StreamWorkspace,
        showRecord: ShowRecord? = nil
    ) -> RecordNotice {
        RecordNotice(
            id: "screenFeedStopped", severity: .error, title: ScreenFeedNotice.title, message: notice.message,
            symbol: "display.trianglebadge.exclamationmark",
            actions: [
                .init(title: "Restart Screen", isProminent: true) { [weak stream] in
                    stream?.restartScreenFeed()
                },
                .init(title: "Choose Screen") { [weak stream] in
                    guard let stream else { return }
                    if let showRecord, stream.record?.permission(.screen) == .authorized {
                        showRecord { stream.perform(.chooseScreen) }
                    } else {
                        stream.perform(.chooseScreen)
                    }
                },
            ],
            dismiss: { [weak stream] in stream?.dismissScreenFeedNotice() })
    }

    /// The chosen camera disconnected or stopped while on air.
    @MainActor
    static func cameraFeedStopped(
        _ notice: CameraFeedNotice,
        stream: StreamWorkspace,
        showRecord: ShowRecord? = nil
    ) -> RecordNotice {
        RecordNotice(
            id: "cameraFeedStopped", severity: .error, title: CameraFeedNotice.title, message: notice.message,
            symbol: "video.slash",
            actions: [
                .init(title: "Choose Camera", isProminent: true, disabledReason: stream.record?.cameraSetupLockedReason) { [weak stream] in
                    guard let stream else { return }
                    if let showRecord {
                        showRecord { stream.perform(.chooseCamera) }
                    } else {
                        stream.perform(.chooseCamera)
                    }
                },
            ],
            dismiss: { [weak stream] in stream?.dismissCameraFeedNotice() })
    }

    /// Everything wrong with going on air, for the menu bar.
    @MainActor
    static func onAir(_ stream: StreamWorkspace, showRecord: @escaping ShowRecord) -> [RecordNotice] {
        var list: [RecordNotice] = []
        if let error = stream.goOnAirError {
            let readiness = stream.readiness
            var actions: [Action] = []
            if readiness.canGoOnAir {
                actions.append(Action(title: "Try Again", isProminent: true) { [weak stream] in stream?.goOnAir() })
            } else if let fix = readiness.fix {
                actions.append(Action(title: fix.title, isProminent: true) { [weak stream] in
                    switch fix {
                    case .chooseCamera, .chooseLayout, .chooseOutput: showRecord { stream?.perform(fix) }
                    case .chooseScreen where stream?.record?.permission(.screen) == .authorized:
                        showRecord { stream?.perform(fix) }
                    default: stream?.perform(fix)
                    }
                })
            }
            list.append(RecordNotice(
                id: "goOnAir", severity: .error, title: StreamWorkspace.notOnAirTitle, message: error,
                symbol: "exclamationmark.octagon.fill", actions: actions,
                dismiss: { [weak stream] in stream?.dismissError() }))
        }
        if let reason = stream.offAirNotice {
            list.append(.offAir(reason, stream: stream))
        }
        if let screenFailure = stream.screenFeedNotice {
            list.append(.screenFeedStopped(screenFailure, stream: stream, showRecord: showRecord))
        }
        if let cameraFailure = stream.cameraFeedNotice {
            list.append(.cameraFeedStopped(cameraFailure, stream: stream, showRecord: showRecord))
        }
        if let fallback = stream.fallbackNotice {
            list.append(RecordNotice(id: "fallback", severity: .warning, message: fallback, symbol: "info.circle",
                                     dismiss: { [weak stream] in stream?.dismissFallbackNotice() }))
        } else if stream.isOnAir, let message = stream.readiness.message {
            list.append(RecordNotice(id: "readiness", severity: .warning, message: message))
        }
        return list
    }

    /// The words a banner speaks when it appears. Announcing the same words from the model as well is heard once,
    /// because repeats are dropped.
    static func spoken(_ severity: CaptureNoticeSeverity, title: String? = nil, message: String) -> String {
        let text = [title, message].compactMap { $0 }.joined(separator: ". ")
        return switch severity {
        case .info: text
        case .warning: "Warning: \(text)"
        case .error: "Problem: \(text)"
        }
    }
}

// MARK: - What to say

extension RecordWorkspace {
    /// Everything to show now, most serious first.
    func notices(in place: RecordNotice.Place,
                 showRecord: @escaping RecordNotice.ShowRecord = { $0() }) -> [RecordNotice] {
        var list = failureNotices(showRecord: showRecord)
        list += takeNotices()
        list += microphoneNotices(in: place)
        list += deviceNotices(in: place, showRecord: showRecord)
        if place != .stream || stream.recordToo || phase == .recording {
            list += storageNotices(in: place, showRecord: showRecord)
        }
        if place == .capture { list += planNotices() }
        list += recoveryNotices(showRecord: showRecord)
        return CaptureNoticeOrder.sorted(list, severity: \.severity)
    }

    private func failureNotices(showRecord: @escaping RecordNotice.ShowRecord) -> [RecordNotice] {
        var list: [RecordNotice] = []
        if let failure = startFailure {
            let step = failure.nextStep
            list.append(RecordNotice(
                id: "startFailure", severity: .error, title: CaptureStartFailure.title, message: failure.fullMessage,
                symbol: "exclamationmark.octagon.fill",
                actions: [.init(title: step.title, isProminent: true) { [weak self] in
                    switch step {
                    case .chooseSources, .chooseSaveFolder: showRecord { self?.perform(step) }
                    case .openSystemSettings, .tryAgain: self?.perform(step)
                    }
                }],
                dismiss: { [weak self] in self?.dismissStartFailure() }))
        }
        if let relaunchError {
            list.append(RecordNotice(id: "relaunch", severity: .error, message: relaunchError,
                                     dismiss: { [weak self] in self?.dismissRelaunchError() }))
        }
        return list
    }

    /// Problems with the take under way.
    private func takeNotices() -> [RecordNotice] {
        guard phase == .recording else { return [] }
        let open = Array(faults.reversed().filter { !acknowledgedFaultIDs.contains($0.id) })
        var list = open.enumerated().map { index, fault in
            // Keep Recording answers them all, so only the newest carries the buttons.
            RecordNotice(
                id: "fault-\(fault.id)", severity: .error, message: fault.message,
                symbol: "exclamationmark.triangle.fill",
                actions: index > 0 ? [] : [
                    .init(title: "Stop Recording", isProminent: true, tint: LuttyTheme.live) { [weak self] in
                        Task { await self?.stopRecording() }
                    },
                    .init(title: "Keep Recording") { [weak self] in self?.keepRecordingDespiteFaults() },
                ])
        }
        if let changedSourcesNotice {
            list.append(RecordNotice(id: "changedSources", severity: .warning, title: ChangedSourcesText.title,
                                     message: changedSourcesNotice,
                                     dismiss: { [weak self] in self?.dismissChangedSources() }))
        }
        if let globalHotKeyWarning, !dismissedNoticeIDs.contains("hotKey") {
            list.append(RecordNotice(id: "hotKey", severity: .warning, message: globalHotKeyWarning,
                                     symbol: "keyboard",
                                     dismiss: { [weak self] in self?.dismissNotice("hotKey") }))
        }
        return list
    }

    private func microphoneNotices(in place: RecordNotice.Place) -> [RecordNotice] {
        guard phase != .review, phase != .finalising, let message = liveState.mutedRecordingNotice else { return [] }
        // On Stream it matters only when something records.
        if place == .stream, phase == .idle, !stream.recordToo { return [] }
        return [RecordNotice(
            id: "muted", severity: .warning, title: isSpeakingWhileMuted ? "You’re muted" : nil, message: message,
            symbol: "mic.slash.fill",
            actions: [.init(title: "Unmute") { [weak self] in self?.setMicrophoneMuted(false) }])]
    }

    private func deviceNotices(in place: RecordNotice.Place,
                               showRecord: @escaping RecordNotice.ShowRecord) -> [RecordNotice] {
        guard phase == .idle else { return [] }
        return RecordStreamKind.allCases.compactMap { stream in
            if place == .stream, stream == .microphone, !self.stream.recordToo { return nil }
            if place != .capture, stream == .camera, self.stream.cameraFeedNotice != nil { return nil }
            let id = RecordNotice.missingID(stream)
            guard let message = stream == .screen ? missingScreenMessage : missingDevices[stream]?.message,
                  !dismissedNoticeIDs.contains(id) else { return nil }
            return RecordNotice(
                id: id, severity: .warning, message: message,
                symbol: stream == .camera ? "video.slash" : stream == .microphone ? "mic.slash" : "rectangle.slash",
                actions: [.init(title: "Choose \(stream.sourceTitle)") { [weak self] in
                    showRecord { self?.revealSources() }
                }],
                dismiss: { [weak self] in self?.dismissNotice(id) })
        }
    }

    private func storageNotices(in place: RecordNotice.Place,
                                showRecord: @escaping RecordNotice.ShowRecord) -> [RecordNotice] {
        var list: [RecordNotice] = []
        let chooseFolder = RecordNotice.Action(title: "Choose Folder") { [weak self] in
            showRecord { self?.perform(.chooseSaveFolder) }
        }
        if saveVolumeMissing, phase == .idle, place != .menuBar {
            list.append(RecordNotice(
                id: "volumeMissing", severity: .warning,
                message: "The disk for the Save To folder isn’t connected. Connect it or choose another folder.",
                symbol: "externaldrive.badge.xmark", actions: [chooseFolder]))
        }
        if let diskWarning, !dismissedNoticeIDs.contains("disk") {
            list.append(RecordNotice(id: "disk", severity: .warning, message: diskWarning,
                                     symbol: "externaldrive.badge.exclamationmark",
                                     dismiss: { [weak self] in self?.dismissNotice("disk") }))
        } else if phase == .idle, diskStatus == .warn, place != .menuBar, !dismissedNoticeIDs.contains("diskLow") {
            list.append(RecordNotice(
                id: "diskLow", severity: .warning,
                message: "Less than 10 minutes of disk space at this quality. Free some space or choose another folder.",
                symbol: "externaldrive.badge.exclamationmark", actions: [chooseFolder],
                dismiss: { [weak self] in self?.dismissNotice("diskLow") }))
        }
        return list
    }

    private func planNotices() -> [RecordNotice] {
        guard phase == .idle else { return [] }
        var list: [RecordNotice] = []
        if let planError {
            list.append(RecordNotice(id: "planError", severity: .warning, message: planError))
        }
        for text in plan?.warnings ?? [] {
            let id = "plan-\(text)"
            guard !dismissedNoticeIDs.contains(id) else { continue }
            list.append(RecordNotice(id: id, severity: .info, message: text, canFold: true,
                                     dismiss: { [weak self] in self?.dismissNotice(id) }))
        }
        return list
    }

    /// Interrupted recordings, and how recovering one went. Also shown on the Project Hub.
    func recoveryNotices(showRecord: @escaping RecordNotice.ShowRecord) -> [RecordNotice] {
        guard phase == .idle else { return [] }
        var list: [RecordNotice] = []
        if let notice = recoveryNotice {
            let action: RecordNotice.Action = notice.canOpen
                ? .init(title: "Open Take", isProminent: true) { [weak self] in
                    showRecord { self?.openRecoveredTake() }
                }
                : .init(title: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([notice.takeDirectory])
                }
            list.append(RecordNotice(
                id: "recovery", severity: notice.severity, title: notice.title, message: notice.message,
                symbol: notice.canOpen ? "checkmark.circle" : nil, actions: [action],
                dismiss: { [weak self] in self?.dismissRecoveryNotice() }))
        }
        if !postponedUnfinishedTakes, let latest = latestUnfinishedTake {
            let isRecovering = recoveringTakePath != nil
            list.append(RecordNotice(
                id: "unfinished", severity: .warning, title: UnfinishedTakeText.title(count: unfinishedTakes.count),
                message: UnfinishedTakeText.message(name: latest.name, takeNumber: latest.takeNumber,
                                                    count: unfinishedTakes.count),
                symbol: "clock.arrow.circlepath",
                actions: [
                    .init(title: isRecovering ? "Recovering…" : "Recover", isProminent: true,
                          disabledReason: isRecovering ? "Lutty is recovering a take now." : nil) { [weak self] in
                        self?.recoverUnfinishedTake(latest)
                    },
                    .init(title: "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([latest.takeDirectory])
                    },
                    .init(title: "Not Now") { [weak self] in self?.postponeUnfinishedTakes() },
                ]))
        }
        return list
    }

    /// The take most likely to be missed.
    var latestUnfinishedTake: RecordUnfinishedTake? {
        unfinishedTakes.max { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
    }

    var canChangeSetup: Bool { setupLockedReason == nil }

    /// Why the setup can't be changed now. Nil while it can.
    var setupLockedReason: String? {
        switch phase {
        case .idle: nil
        // Stream has no review to leave, so the finished take doesn't hold up the next setup.
        case .review: section == .stream ? nil : "Choose Record Another Take first."
        case .finalising: "Wait until the recording is saved."
        case .preparing, .countdown, .starting, .recording: "Stop recording to change this."
        }
    }
}

// MARK: - Banners

/// Every warning and failure, one under the other. Only plan information folds away.
struct RecordNoticeList: View {
    let notices: [RecordNotice]

    var body: some View {
        let open = notices.filter { !$0.canFold }
        let folded = notices.filter(\.canFold)
        if !notices.isEmpty {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                ForEach(open) { RecordNoticeBanner(notice: $0) }
                if folded.count == 1 {
                    ForEach(folded) { RecordNoticeBanner(notice: $0) }
                } else if folded.count > 1 {
                    LuttyDisclosure("More Information", id: "record.capture.notices", detail: "\(folded.count)",
                                    level: .group) {
                        ForEach(folded) { RecordNoticeBanner(notice: $0) }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.record.notices")
        }
    }
}

struct RecordNoticeBanner: View {
    let notice: RecordNotice

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyBanner(
                severity: notice.severity.bannerSeverity,
                title: notice.title,
                message: notice.message,
                systemImage: notice.symbol,
                dismissal: notice.dismiss.map { dismiss in LuttyBannerDismissal.dismiss { dismiss() } }
                    ?? .whileTrue("Clears when the problem is fixed."))
            if !notice.actions.isEmpty {
                HStack(spacing: LuttyTheme.rowSpacing) {
                    ForEach(notice.actions) { action in
                        Button(action.title) { action.perform() }
                            .buttonStyle(LuttyButtonStyle(prominent: action.isProminent, compact: true,
                                                          tint: action.tint))
                            .luttyDisabled(reason: action.disabledReason)
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.record.notice.\(notice.id)")
    }
}

extension CaptureNoticeSeverity {
    var bannerSeverity: LuttyNoticeSeverity {
        switch self {
        case .info: .info
        case .warning: .warning
        case .error: .error
        }
    }
}
