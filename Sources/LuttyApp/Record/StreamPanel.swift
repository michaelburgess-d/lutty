import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyRecord

// MARK: - Stream Stage

/// Main stage for `Record › Stream` (Plan 83):
/// - Flat edge-to-edge `PreviewTopStripBar` with live status, Layout template picker (1–9), Focus (N) and Safe Area.
/// - Full-width aspect-locked Programme monitor showing exact `LiveCompositor` frames plus preview-only safe-area overlay.
/// Sources live in `StreamPanel`'s collapsible `Sources` inspector section (`record.stream.sources`).
struct StreamStage: View {
    let workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var stream: StreamWorkspace

    var body: some View {
        VStack(spacing: 0) {
            topBar
            programmeArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LuttyTheme.canvas)
        .onAppear {
            stream.setStreamStageVisible(true)
        }
        .onDisappear {
            stream.setStreamStageVisible(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.stream.stage")
    }

    // MARK: - Top Strip

    private var currentLayoutTitle: String {
        if !record.hasCustomizedActiveLayout,
           let option = RecordWorkspace.layoutOptions.first(where: { $0.id == record.layoutID }) {
            return "Layout: \(option.name)"
        }
        return "Layout: \(record.layoutName)"
    }

    private var topBar: some View {
        PreviewTopStripBar(compactProjectPill: true) {
            // On Air has its own pill in the strip, on every page. This is what the output is, or whether it's ready.
            HStack(spacing: 6) {
                if !stream.isOnAir {
                    let level = stream.readiness.level
                    Image(systemName: level == .ready ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(level == .ready ? LuttyTheme.success : LuttyTheme.warning)
                        .accessibilityHidden(true)
                }
                Text(stream.statusSummary)
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(stream.isOnAir ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(stream.isOnAir ? "On air, \(stream.statusSummary)" : "Off air, \(stream.statusSummary)")

            PreviewTopStripDivider()

            Menu {
                ForEach(RecordWorkspace.layoutOptions) { option in
                    Button {
                        stream.selectLayout(id: option.id)
                        workspace.tutorials.perform(.streamLayout)
                    } label: {
                        let title = "\(option.name) (\(option.number))"
                        if record.layoutID == option.id, !record.hasCustomizedActiveLayout {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            } label: {
                PreviewTopStripMenuLabel(title: currentLayoutTitle, systemImage: "rectangle.3.group")
                    .frame(maxWidth: 165, alignment: .leading)
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("Layout")
            .accessibilityValue(record.layoutName)
            .optionTooltip("Layout", detail: "Switch the Stream layout.", key: .fixed(.streamLayout))
            .tutorialTarget(.streamLayout)

            PreviewTopStripButton(
                "Focus",
                systemImage: "arrow.triangle.2.circlepath",
                isSelected: stream.focusedRole != .focus,
                accessibilityLabel: "Cycle Focus"
            ) {
                stream.cycleFocus()
                workspace.tutorials.perform(.streamFocus)
            }
            .fixedSize()
            .optionTooltip("Cycle Focus", detail: "Feature the next source.", key: .fixed(.streamNextFocus))
            .tutorialTarget(.streamFocus)
        } trailing: {
            PreviewTopStripButton(
                "Safe Area",
                systemImage: "viewfinder",
                isSelected: stream.showSafeArea
            ) {
                stream.showSafeArea.toggle()
                workspace.tutorials.perform(.streamSafeArea)
            }
            .fixedSize()
            .optionTooltip(
                "Safe Area Guide",
                detail: "Shows 5% and 10% preview-only margins on Programme so faces and titles stay clear of meeting-app chrome. Never drawn on the output display."
            )
            .tutorialTarget(.streamSafeArea)
        }
    }

    // MARK: - Programme Monitor

    private var programmeArea: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let aspect = CGFloat(max(0.1, stream.activeOutputDisplaySize.aspectRatio))
                let rawFit = CGSize.aspectFit(aspectRatio: aspect, in: geometry.size)
                let fitted = CGSize(width: max(1, rawFit.width), height: max(1, rawFit.height))

                ZStack {
                    LiveCompositorSurfaceView(hub: stream.compositor.programmeHub)
                        .frame(width: fitted.width, height: fitted.height)

                    if stream.showSafeArea {
                        StreamSafeAreaOverlay()
                            .frame(width: fitted.width, height: fitted.height)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: fitted.width, height: fitted.height)
                .overlay {
                    if stream.isOnAir {
                        Rectangle()
                            .strokeBorder(LuttyTheme.live.opacity(0.75), lineWidth: 1.5)
                            .allowsHitTesting(false)
                    }
                    if !stream.readiness.canGoOnAir {
                        emptyStage(stream.readiness)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }

            HStack(spacing: 10) {
                Text("Programme · \(stream.activeOutputDisplaySize.formatted) · \(stream.frameRate.title)")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                if stream.showSafeArea {
                    Text("· Safe area (preview only)")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.accent)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleStreamAttachmentDrop(record: record, providers: providers, slot: nil)
        }
    }

    /// Why the programme is black, with the button that fixes it. Drawn over the preview only, never on the output.
    private func emptyStage(_ readiness: StreamReadiness) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "video.slash")
                .font(LuttyTheme.emptyStateGlyphFont)
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text(readiness.message ?? "")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 360)
            HStack(spacing: LuttyTheme.rowSpacing) {
                ForEach(Self.fixes(readiness), id: \.self) { fix in
                    if fix == .chooseScreen, record.permission(.screen) == .authorized {
                        RecordScreenFixMenu(record: record, title: fix.title, prominent: fix == readiness.fix)
                    } else {
                        Button(fix.title) {
                            workspace.showLayoutRegion(.inspector)
                            stream.perform(fix)
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: fix == readiness.fix))
                    }
                }
            }
        }
        .padding(20)
        .background(LuttyTheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius))
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.stream.stage.empty")
    }

    /// The main fix, then the others the layout could use.
    private static func fixes(_ readiness: StreamReadiness) -> [StreamReadiness.Fix] {
        var fixes: [StreamReadiness.Fix] = []
        for fix in [readiness.fix] + readiness.items.map(\.fix) {
            if let fix, !fixes.contains(fix) { fixes.append(fix) }
        }
        return fixes
    }
}

@MainActor
private func handleStreamAttachmentDrop(
    record: RecordWorkspace,
    providers: [NSItemProvider],
    slot: RecordAttachmentSlot?
) -> Bool {
    guard record.canChangeSetup else { return false }
    let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
    guard let provider = matching.first else { return false }
    let rec = record
    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
        let url: URL?
        if let data = item as? Data {
            url = URL(dataRepresentation: data, relativeTo: nil)
        } else if let direct = item as? URL {
            url = direct
        } else {
            url = nil
        }
        guard let url, url.isFileURL else { return }
        let standardized = url.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDir),
              !isDir.boolValue else { return }
        let isStill = MediaFormats.isStill(standardized)
        let isVideo = MediaFormats.isVideo(standardized)
        guard isStill || isVideo else { return }
        if slot == .overlay && !isStill { return }
        Task { @MainActor in
            guard rec.canChangeSetup else { return }
            if let slot {
                rec.setAttachment(standardized, for: slot)
            } else if isStill && rec.background == nil {
                rec.setAttachment(standardized, for: .background)
            } else {
                rec.setContentAttachment(standardized)
            }
        }
    }
    return true
}

/// Preview-only 5% / 10% dashed safe-area guide overlaid strictly in `StreamStage` (never composited to OutputWindow).
private struct StreamSafeAreaOverlay: View {
    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width
            let h = geometry.size.height
            ZStack(alignment: .bottomTrailing) {
                Rectangle()
                    .strokeBorder(
                        Color.white.opacity(0.32),
                        style: StrokeStyle(lineWidth: 1, dash: [6, 4])
                    )
                    .padding(.horizontal, w * 0.05)
                    .padding(.vertical, h * 0.05)

                Rectangle()
                    .strokeBorder(
                        LuttyTheme.accent.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                    )
                    .padding(.horizontal, w * 0.10)
                    .padding(.vertical, h * 0.10)

                Text("Safe area (preview only)")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    .padding(max(8, min(w, h) * 0.06))
            }
        }
    }
}

// MARK: - Stream Inspector Panel

/// Inspector sections for `Record › Stream` (Plan 83 / Plan 100): what to show, where it goes, and how the meeting
/// app picks it up. Everything the broadcast needs is here, since a Live Stream project has no Capture tab.
struct StreamPanel: View {
    let workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var stream: StreamWorkspace

    var body: some View {
        // section-inventory: header
        streamReadinessHeader

        LuttyDisclosure(
            "Output Display",
            id: "record.stream.display",
            systemImage: "display",
            detail: "\(stream.displaySize.formatted) · \(stream.frameRate.title)"
        ) {
            displaySection
        }
        .resetAction(title: "Reset Output Display Settings",
                     detail: stream.isOnAir
                         ? "Go off air to change this."
                         : "Restore 1080p, 30 fps, Automatic output mode, Pointer Guard on and Safe Area off.",
                     disabled: stream.isOnAir || stream.isDisplaySettingsDefault) {
            stream.resetDisplaySettings()
        }
        .overlay { highlight("record.stream.display") }

        LuttyDisclosure(
            "Sources",
            id: "record.stream.sources",
            systemImage: "rectangle.stack",
            detail: sourcesSummaryDetail,
            revealed: !stream.readiness.canGoOnAir
        ) {
            sourcesSection
        }
        .overlay { highlight("record.stream.sources") }

        LuttyDisclosure(
            "Connect to…",
            id: "record.stream.connect",
            systemImage: "video.bubble",
            detail: stream.selectedConnectApp.title
        ) {
            connectSection
        }

        LuttyDisclosure(
            "Layout & Recording",
            id: "record.stream",
            systemImage: "rectangle.3.group",
            detail: record.layoutName
        ) {
            streamSection
        }
        .paletteTarget(.recordStream)
        .overlay { highlight("record.stream") }

        LuttyDisclosure(
            "Sound",
            id: "record.stream.sound",
            systemImage: "speaker.wave.2",
            detail: "Voice: your meeting app"
        ) {
            soundSection
        }
    }

    @ViewBuilder private func highlight(_ sectionID: String) -> some View {
        if record.highlightedSectionID == sectionID {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .strokeBorder(LuttyTheme.accent, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Pinned Stream Readiness Header (Plan 100 / A4-01, A4-10, A4-18)

    private var streamReadinessHeader: some View {
        let readiness = stream.readiness
        let consequence = stream.isOnAir
            ? "On air · \(stream.onAirElapsedText) · \(stream.activeRoute?.summary ?? stream.currentShareTargetName)"
            : "Off air · \(stream.currentShareTargetName) · \(stream.displaySize.formatted) · \(stream.frameRate.title)"
        let blocked: PrimaryActionHeader.BlockedReason? = stream.isOnAir || readiness.canGoOnAir ? nil : .init(
            message: readiness.message ?? "Nothing would show.",
            detail: readiness.fix.map { "\($0.title) to go on air." },
            openFixingSection: readiness.fix.map { fix in { stream.perform(fix) } })

        return PrimaryActionHeader(
            title: stream.isOnAir ? "Go Off Air" : "Go On Air",
            systemImage: stream.isOnAir ? "stop.circle.fill" : "dot.radiowaves.left.and.right",
            consequence: consequence,
            blockedReason: blocked,
            identifier: "lutty.stream.inspector.onAir",
            prominentTint: stream.isOnAir ? LuttyTheme.live : nil,
            action: { stream.toggleOnAir() }
        )
        .topAccessory { broadcastNotices }
        .banner { readinessDetails(readiness) }
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            LuttyDivider()
        }
        .accessibilityIdentifier("lutty.stream.readinessHeader")
    }

    /// Failures and changes, above the button and outside every section, so nothing goes wrong out of sight.
    @ViewBuilder private var broadcastNotices: some View {
        if let error = stream.goOnAirError {
            LuttyBanner(severity: .error, title: StreamWorkspace.notOnAirTitle, message: error,
                        dismissal: .dismiss { stream.dismissError() })
        }
        if let offAir = stream.offAirNotice {
            RecordNoticeBanner(notice: .offAir(offAir, stream: stream))
        }
        if let screenFailure = stream.screenFeedNotice {
            RecordNoticeBanner(notice: .screenFeedStopped(screenFailure, stream: stream))
        }
        if let cameraFailure = stream.cameraFeedNotice {
            RecordNoticeBanner(notice: .cameraFeedStopped(cameraFailure, stream: stream))
        }
        if stream.hasPendingDisplayChange {
            pendingDisplayChangeBanner
        }
        if let fallback = stream.fallbackNotice {
            LuttyBanner(severity: .warning, message: fallback, systemImage: "info.circle",
                        dismissal: .dismiss { stream.dismissFallbackNotice() })
        }
        RecordNoticeList(notices: record.notices(in: .stream))
        if record.phase == .review, let take = record.review {
            savedTakeNotice(take)
        }
    }

    private func savedTakeNotice(_ take: RecordTakeSummary) -> some View {
        var actions: [RecordNotice.Action] = []
        if let directory = take.takeDirectory {
            actions = [
                .init(title: "Edit This Take", isProminent: !stream.isOnAir) {
                    Task { await workspace.spawnCompositeProjectFromTake(take) }
                },
                .init(title: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([directory])
                },
            ]
        }
        return RecordNoticeBanner(notice: RecordNotice(
            id: "saved", severity: .info, title: "Recording finished", message: take.title,
            symbol: "checkmark.circle", actions: actions, dismiss: { record.recordAnotherTake() }))
    }

    /// What the current layout needs and whether it's there, plus whole-display privacy advice.
    @ViewBuilder private func readinessDetails(_ readiness: StreamReadiness) -> some View {
        let showAdvice = stream.showsWholeDisplayAdvice
        if readiness.level != .ready || showAdvice {
            VStack(alignment: .leading, spacing: 4) {
                if readiness.level != .ready {
                    if readiness.level == .partial || stream.isOnAir, let message = readiness.message {
                        LuttyBanner(severity: .warning, message: message,
                                    dismissal: .whileTrue("Clears when everything is ready."))
                    }
                    ForEach(readiness.items) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.isReady ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(item.isReady ? LuttyTheme.success : LuttyTheme.warning)
                                .accessibilityHidden(true)
                            Text(item.title)
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                            Spacer(minLength: 6)
                            Text(item.value)
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let fix = item.fix {
                                if fix == .chooseScreen, record.permission(.screen) == .authorized {
                                    RecordScreenFixMenu(record: record, title: fix.title, compact: true)
                                } else {
                                    Button(fix.title) { stream.perform(fix) }
                                        .buttonStyle(LuttyButtonStyle(compact: true))
                                        .fixedSize()
                                }
                            }
                        }
                        .frame(minHeight: 28)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("\(item.title), \(item.isReady ? "ready" : "not ready")")
                    }
                }
                if showAdvice {
                    wholeDisplayAdviceBanner
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.stream.readiness")
        }
    }

    private var wholeDisplayAdviceBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyBanner(
                severity: .info,
                message: WholeDisplayAdvice.message,
                systemImage: "bell.badge",
                dismissal: .dismiss { stream.dismissWholeDisplayAdvice() },
                announces: false
            )
            HStack(spacing: LuttyTheme.rowSpacing) {
                if record.permission(.screen) == .authorized {
                    RecordScreenFixMenu(record: record, title: WholeDisplayAdvice.actionTitle, compact: true)
                } else {
                    Button(WholeDisplayAdvice.actionTitle) {
                        record.presentScreenPicker()
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .luttyDisabled(reason: record.screenSetupLockedReason)
                    .fixedSize()
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.stream.readiness.wholeDisplayAdvice")
    }

    private var pendingDisplayChangeBanner: some View {
        let nextSize = stream.pendingOnAirResize ?? stream.displaySize
        let nextRate = stream.pendingOnAirFrameRate ?? stream.frameRate
        let warningDetail: String = switch stream.activeRoute {
        case .virtualDisplay:
            "Changing to \(nextSize.formatted) · \(nextRate.title) while on air restarts the display Lutty adds, so sharing stops for a moment."
        case .realDisplay:
            "Changing to \(nextSize.formatted) · \(nextRate.title) while on air will update the composition canvas (secondary display stays at its native resolution)."
        case .outputWindow:
            "Changing to \(nextSize.formatted) · \(nextRate.title) while on air will resize the Lutty Output window."
        case nil:
            "Changing to \(nextSize.formatted) · \(nextRate.title) while on air will recreate the display and briefly interrupt screen sharing."
        }
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyBanner(severity: .warning, message: warningDetail,
                        dismissal: .whileTrue("Clears when you apply or cancel the change."))
            HStack(spacing: LuttyTheme.rowSpacing) {
                Button("Apply and Reopen") {
                    stream.confirmPendingDisplayChange()
                }
                .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                Button("Cancel") {
                    stream.cancelPendingDisplayChange()
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - 1. Stream (Layout & Recording)

    private var streamSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyPicker(
                "Layout",
                selection: Binding(
                    get: { record.layoutID },
                    set: {
                        stream.selectLayout(id: $0)
                        workspace.tutorials.perform(.streamLayout)
                    }
                ),
                choices: RecordWorkspace.layoutOptions.map { option in
                    let key = record.cueKeyDisplay(forLayoutNumber: option.number)
                    return LuttyChoice(option.id, key.map { "\(option.name)  \($0)" } ?? option.name)
                }
            )
            .optionTooltip("Layout", detail: "Switch the Stream layout.", key: .fixed(.streamLayout))

            LuttyFormRow("Focus") {
                LuttyIconButton(
                    title: "Cycle Focus",
                    systemImage: "arrow.triangle.2.circlepath",
                    detail: "Feature the next source.",
                    key: .fixed(.streamNextFocus),
                    prominent: stream.focusedRole != .focus,
                    showsTitle: true
                ) {
                    stream.cycleFocus()
                    workspace.tutorials.perform(.streamFocus)
                }
            }

            Toggle(RecordWhileOnAirRule.title, isOn: Binding(
                get: { stream.recordToo },
                set: {
                    stream.recordToo = $0
                    workspace.tutorials.perform(.streamRecordToo)
                }
            ))
                .optionTooltip(
                    "Record While On Air",
                    detail: "Going on air also starts a recording, with each source in its own file. Going off air stops it."
                )
                .luttyDisabled(reason: RecordWhileOnAirRule.disabledReason(isOnAir: stream.isOnAir))
                .tutorialTarget(.streamRecordToo)
            if stream.recordToo {
                RecordDevicePicker(record: record, device: .microphone, title: "Recording mic")
                RecordSaveFolderRow(record: record)
                    .luttyDisabled(reason: record.setupLockedReason)
            }

            LuttyRowNote(
                "Nothing leaves your Mac except the display or window you explicitly share inside your meeting app.",
                font: LuttyTheme.captionFont
            )
        }
    }

    // MARK: - 1b. Sources

    private var sourcesSummaryDetail: String {
        var parts: [String] = []
        if record.cameraID != nil { parts.append("Camera") }
        if record.screen != .none { parts.append("Screen") }
        let contentCount = [record.content1, record.content2].compactMap { $0 }.count
        if contentCount > 0 { parts.append("\(contentCount) content") }
        return parts.isEmpty ? "None" : parts.joined(separator: " · ")
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            // The header and the stage have the button that allows the camera.
            RecordDevicePicker(record: record, device: .camera, asksForAccess: false)
            RecordScreenPicker(record: record)
            contentRow(index: 0, slot: .content1, url: record.content1)
            contentRow(index: 1, slot: .content2, url: record.content2)
            RecordAttachmentRow(workspace: workspace, record: record, slot: .background)
                .luttyDisabled(reason: record.setupLockedReason)
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    handleStreamAttachmentDrop(record: record, providers: providers, slot: .background)
                }
            RecordArmedAttachmentHint(record: record)

            if let feedback = stream.lastCueFeedback {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)
                    Text(feedback)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    /// A content file with the button that shows or plays it on the stream.
    private func contentRow(index: Int, slot: RecordAttachmentSlot, url: URL?) -> some View {
        let isSelected = stream.activeContentIndex == index
        let isPlaying = isSelected && stream.isContentPlaying
        let isVideo = url.map(MediaFormats.isVideo) ?? false
        let verb = isPlaying ? "Stop" : (isVideo ? "Play" : (isSelected ? "Hide" : "Show"))
        return VStack(alignment: .trailing, spacing: 4) {
            RecordAttachmentRow(workspace: workspace, record: record, slot: slot)
                .luttyDisabled(reason: record.setupLockedReason)
            if url != nil {
                Button("\(verb) \(slot.title)", systemImage: isPlaying ? "stop.fill" : (isVideo ? "play.fill" : "photo")) {
                    stream.toggleContentPlayback(index: index)
                }
                .buttonStyle(LuttyButtonStyle(prominent: isPlaying || isSelected, compact: true))
                .optionTooltip(
                    "\(verb) \(slot.title)",
                    detail: isPlaying
                        ? "Stop playing this file on the stream."
                        : (isVideo ? "Play this video on the stream." : "Choose whether this picture leads on the stream."))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleStreamAttachmentDrop(record: record, providers: providers, slot: slot)
        }
    }

    // MARK: - 2. Display

    private var outputLockedReason: String? {
        stream.isOnAir ? "Go off air to change this." : nil
    }

    private var displaySection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyPicker(
                "Preset",
                selection: Binding(
                    get: { stream.selectedPreset },
                    set: {
                        stream.selectedPreset = $0
                        workspace.tutorials.perform(.streamDisplayPreset)
                    }
                ),
                choices: StreamDisplayPreset.allCases.map { preset in
                    if let fixed = preset.fixedSize {
                        LuttyChoice(preset, "\(preset.title) (\(fixed.formatted))")
                    } else {
                        LuttyChoice(preset, preset.title)
                    }
                }
            )
            .tutorialTarget(.streamDisplayPreset)

            if stream.selectedPreset == .custom || stream.customSizeError != nil {
                LuttyFormRow("Width", field: true) {
                    TextField("Width (px)", text: $stream.customWidthText)
                        .onSubmit { stream.applyCustomDimensions() }
                        .accessibilityLabel("Stream width pixels")
                }
                LuttyFormRow("Height", field: true) {
                    TextField("Height (px)", text: $stream.customHeightText)
                        .onSubmit { stream.applyCustomDimensions() }
                        .accessibilityLabel("Stream height pixels")
                }
                HStack {
                    Spacer(minLength: 0)
                    Button("Apply Custom Size") {
                        stream.applyCustomDimensions()
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                }
                if let sizeError = stream.customSizeError {
                    LuttyBanner(severity: .error, message: sizeError,
                                dismissal: .whileTrue("Clears when the size is valid."))
                }
            }

            LuttyPicker(
                "Frame rate",
                selection: Binding(
                    get: { stream.pendingOnAirFrameRate ?? stream.frameRate },
                    set: { stream.requestFrameRate($0) }
                ),
                choices: StreamFrameRate.allCases.map { LuttyChoice($0, $0.title) }
            )

            LuttyPicker(
                "Output mode",
                selection: $stream.outputModePreference,
                choices: StreamOutputModePreference.allCases.map { LuttyChoice($0, $0.title) },
                disabledReason: outputLockedReason
            )

            if stream.outputModePreference == .realDisplay || !stream.secondaryRealDisplays.isEmpty {
                let secondary = stream.secondaryRealDisplays
                if secondary.isEmpty {
                    LuttyBanner(
                        severity: .warning,
                        message: "Connect a secondary monitor to use Secondary Display mode.",
                        systemImage: "display.trianglebadge.exclamationmark",
                        dismissal: .whileTrue("Clears when a second display is connected.")
                    )
                } else {
                    LuttyPicker(
                        "Monitor",
                        selection: Binding(
                            get: { stream.preferredRealDisplayID ?? secondary.first?.displayID ?? 0 },
                            set: { stream.preferredRealDisplayID = $0 }
                        ),
                        choices: secondary.map { display in
                            LuttyChoice(display.displayID, "\(display.name) (\(display.resolvedStreamSize.formatted))")
                        },
                        disabledReason: outputLockedReason
                    )
                }
            }

            Toggle("Keep pointer out of virtual display", isOn: $stream.pointerGuardEnabled)
                .optionTooltip(
                    "Pointer Guard",
                    detail: "Clamps your cursor back onto your main display if it reaches Lutty's virtual Stream display."
                )

            Toggle("Show safe-area guide", isOn: Binding(
                get: { stream.showSafeArea },
                set: {
                    stream.showSafeArea = $0
                    workspace.tutorials.perform(.streamSafeArea)
                }
            ))
                .optionTooltip(
                    "Safe-Area Guide",
                    detail: "Draws a translucent preview-only margin guide on the Programme monitor."
                )

            if !stream.virtualDisplaySupported {
                LuttyBanner(
                    severity: .info,
                    message: "Lutty can’t add its own display on this Mac. Automatic uses a second display or the Output Window instead.",
                    dismissal: .whileTrue("Shown on every Mac without virtual displays.")
                )
            }
        }
    }

    // MARK: - 3. Sound (`Plan 113`)

    private var soundSection: some View {
        let app = stream.selectedConnectApp == .other ? "your meeting app" : stream.selectedConnectApp.title
        let hasContentVideo = [record.content1, record.content2].contains { $0.map(MediaFormats.isVideo) ?? false }
        let steps = [
            "Choose your microphone in \(app). It alone sends your voice.",
            hasContentVideo
                ? "Turn on sound sharing in \(app), so people hear your content video."
                : "Turn on sound sharing in \(app) if you play a video with sound.",
        ]
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyBanner(severity: .info,
                        message: "Lutty sends the picture, not your voice. Mute yourself in \(app).",
                        systemImage: "mic",
                        dismissal: .whileTrue("Shown while this guide is open."))
                .accessibilityIdentifier("lutty.stream.sound.meetingApp")
            LuttyGroupLabel("To share sound")
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    numberedStep(index + 1, step)
                }
            }
            if stream.recordToo {
                LuttyRowNote(
                    record.selectedMicrophone.map { "Your recording uses \($0.name). Muting it in Lutty changes the recording only." }
                        ?? "Your recording has no microphone. Choose one in Stream, under \(RecordWhileOnAirRule.title).",
                    font: LuttyTheme.captionFont)
                    .accessibilityIdentifier("lutty.stream.sound.microphone")
            }
            LuttyRowNote(StreamConnectGuide.sharedAudioNote, font: LuttyTheme.captionFont)
        }
    }

    private func numberedStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text("\(number).")
                .font(LuttyTheme.secondaryFont.weight(.semibold).monospacedDigit())
                .foregroundStyle(LuttyTheme.accent)
                .frame(width: 16, alignment: .trailing)
            Text(text)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - 4. Connect to…

    private var connectSection: some View {
        let guide = stream.activeConnectGuide
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyPicker(
                "App",
                selection: Binding(
                    get: { stream.selectedConnectApp },
                    set: {
                        stream.selectedConnectApp = $0
                        workspace.tutorials.perform(.streamConnectApp)
                    }
                ),
                choices: StreamConnectApp.allCases.map { LuttyChoice($0, $0.title) }
            )
            .tutorialTarget(.streamConnectApp)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(guide.steps.enumerated()), id: \.offset) { index, step in
                    numberedStep(index + 1, step)
                }
            }

            ForEach(guide.notes, id: \.self) { tip in
                LuttyBanner(severity: .info, message: tip, dismissal: .whileTrue("Shown while this guide is open."))
            }

            LuttyBanner(severity: .info, message: guide.cameraTip, systemImage: "video.slash",
                        dismissal: .whileTrue("Shown while this guide is open."))

            TutorialStartLink(guide: .teachLive, workspace: workspace)
        }
    }
}
