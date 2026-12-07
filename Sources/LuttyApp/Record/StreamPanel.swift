import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyRecord

// MARK: - Stream Stage

/// Main stage for `Record › Stream` (Plan 83):
/// - Flat edge-to-edge `PreviewTopStripBar` with live status, Layout template picker (1–9), Focus (Tab), Safe Area, and On Air toggle.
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
        .focusable(true)
        .focusEffectDisabled()
        .onKeyPress { press in
            handleStageKeyPress(press)
        }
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
        if let option = RecordWorkspace.layoutOptions.first(where: { $0.id == record.layoutID }) {
            return "\(option.number) \(option.name)"
        }
        return record.layoutName
    }

    private var topBar: some View {
        PreviewTopStripBar(compactProjectPill: true) {
            HStack(spacing: 6) {
                if stream.isOnAir {
                    LuttyStatusPill("ON AIR", icon: "dot.radiowaves.left.and.right", tint: LuttyTheme.live, style: .capsule)
                        .fixedSize()
                } else {
                    Circle()
                        .fill(LuttyTheme.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                Text(stream.statusSummary)
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(stream.isOnAir ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(stream.isOnAir ? "On Air, \(stream.statusSummary)" : stream.statusSummary)

            PreviewTopStripDivider()

            Menu {
                ForEach(RecordWorkspace.layoutOptions) { option in
                    Button {
                        stream.selectLayout(id: option.id)
                    } label: {
                        let title = "\(option.number)  \(option.name)"
                        if record.layoutID == option.id {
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
            .accessibilityValue(currentLayoutTitle)
            .help("Switch Stream layout (keys 1–9).")

            PreviewTopStripButton(
                "Focus",
                systemImage: "arrow.triangle.2.circlepath",
                isSelected: stream.focusedRole != .focus,
                accessibilityLabel: "Cycle Focus (Tab)"
            ) {
                stream.cycleFocus()
            }
            .fixedSize()
            .help("Cycle focus source (Tab).")
        } trailing: {
            PreviewTopStripButton(
                "Safe Area",
                systemImage: "viewfinder",
                isSelected: stream.showSafeArea
            ) {
                stream.showSafeArea.toggle()
            }
            .fixedSize()
            .optionTooltip(
                "Safe Area Guide",
                detail: "Shows 5% and 10% preview-only margins on Programme so faces and titles stay clear of meeting-app chrome. Never drawn on the output display."
            )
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
                if let notice = stream.fallbackNotice {
                    Text(notice)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleStreamAttachmentDrop(record: record, providers: providers, slot: nil)
        }
    }

    private func handleStageKeyPress(_ press: KeyPress) -> KeyPress.Result {
        if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
            return .ignored
        }
        guard press.modifiers.isEmpty else { return .ignored }
        if press.key == .tab {
            stream.cycleFocus()
            return .handled
        }
        if let ch = press.characters.first, let num = Int(String(ch)), (1...9).contains(num) {
            stream.selectLayout(number: num)
            return .handled
        }
        return .ignored
    }
}

@MainActor
private func handleStreamAttachmentDrop(
    record: RecordWorkspace,
    providers: [NSItemProvider],
    slot: RecordAttachmentSlot?
) -> Bool {
    guard record.phase == .idle else { return false }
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
            guard rec.phase == .idle else { return }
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

/// Inspector sections for `Record › Stream` (Plan 83 / Plan 100).
/// Ordered macro-to-micro: Display → Sources → Connect to… → Stream → Sound.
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
                     detail: "Restore 1080p, 30 fps, Automatic output mode, Pointer Guard on and Safe Area off.",
                     disabled: stream.isOnAir || stream.isDisplaySettingsDefault) {
            stream.resetDisplaySettings()
        }

        LuttyDisclosure(
            "Sources",
            id: "record.stream.sources",
            systemImage: "rectangle.stack",
            detail: sourcesSummaryDetail
        ) {
            sourcesSection
        }

        LuttyDisclosure(
            "Connect to…",
            id: "record.stream.connect",
            systemImage: "video.bubble",
            detail: stream.selectedConnectApp.title
        ) {
            connectSection
        }

        LuttyDisclosure(
            "Stream",
            id: "record.stream",
            systemImage: "dot.radiowaves.left.and.right",
            detail: record.layoutName
        ) {
            streamSection
        }
        .paletteTarget(.recordStream)

        LuttyDisclosure(
            "Sound",
            id: "record.stream.sound",
            systemImage: "speaker.wave.2",
            detail: soundSummaryDetail
        ) {
            soundSection
        }
    }

    // MARK: - Pinned Stream Readiness Header (Plan 100 / A4-01, A4-10, A4-18)

    private var streamReadinessHeader: some View {
        let consequence = stream.isOnAir
            ? "ON AIR · \(stream.onAirElapsedText) · \(stream.activeRoute?.summary ?? stream.currentShareTargetName)"
            : "Off Air · \(stream.currentShareTargetName) · \(stream.displaySize.formatted) · \(stream.frameRate.title)"

        return PrimaryActionHeader(
            title: stream.isOnAir ? "Off Air" : "On Air",
            systemImage: stream.isOnAir ? "stop.circle.fill" : "dot.radiowaves.left.and.right",
            consequence: consequence,
            identifier: "lutty.stream.inspector.onAir",
            prominentTint: stream.isOnAir ? LuttyTheme.live : nil,
            action: stream.toggleOnAir
        )
        .banner {
            if stream.hasPendingDisplayChange {
                pendingDisplayChangeBanner
            }
        }
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            LuttyDivider()
        }
        .accessibilityIdentifier("lutty.stream.readinessHeader")
    }

    private var pendingDisplayChangeBanner: some View {
        let nextSize = stream.pendingOnAirResize ?? stream.displaySize
        let nextRate = stream.pendingOnAirFrameRate ?? stream.frameRate
        let warningDetail: String = switch stream.activeRoute {
        case .virtualDisplay:
            "Changing to \(nextSize.formatted) · \(nextRate.title) while On Air will recreate the virtual display and briefly interrupt screen sharing."
        case .realDisplay:
            "Changing to \(nextSize.formatted) · \(nextRate.title) while On Air will update the composition canvas (secondary display stays at its native resolution)."
        case .outputWindow:
            "Changing to \(nextSize.formatted) · \(nextRate.title) while On Air will resize the Lutty Output window."
        case nil:
            "Changing to \(nextSize.formatted) · \(nextRate.title) while On Air will recreate the display and briefly interrupt screen sharing."
        }
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyBanner(
                severity: .warning,
                message: warningDetail,
                dismissAction: { stream.cancelPendingDisplayChange() }
            )
            HStack(spacing: LuttyTheme.rowSpacing) {
                Button("Apply & Recreate") {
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
            if let fallback = stream.fallbackNotice {
                LuttyBanner(severity: .warning, message: fallback, systemImage: "info.circle")
            }
            if let error = stream.errorMessage {
                LuttyBanner(severity: .error, message: error)
            }

            LuttyPicker(
                "Layout",
                selection: Binding(
                    get: { record.layoutID },
                    set: { stream.selectLayout(id: $0) }
                ),
                choices: RecordWorkspace.layoutOptions.map { option in
                    let key = record.cueKeyDisplay(forLayoutNumber: option.number)
                    return LuttyChoice(option.id, key.map { "\(option.name)  \($0)" } ?? "\(option.number)  \(option.name)")
                }
            )
            .optionTooltip("Layout", detail: "Switch the live Stream layout. Keys 1–9 also switch layouts on stage.")

            LuttyFormRow("Focus") {
                LuttyIconButton(
                    title: "Cycle Focus (Tab)",
                    systemImage: "arrow.triangle.2.circlepath",
                    detail: "Cycle which source is featured in the focus slot (Tab).",
                    prominent: stream.focusedRole != .focus,
                    showsTitle: true
                ) {
                    stream.cycleFocus()
                }
            }

            Toggle("Record too", isOn: $stream.recordToo)
                .disabled(stream.isOnAir)
                .optionTooltip(
                    "Record Too",
                    detail: "Save raw streams and cues alongside live streaming. Stops recording when you go Off Air."
                )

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
            streamSourceRow(
                symbol: "video",
                title: "Camera",
                detail: record.selectedCamera?.name,
                active: record.cameraID != nil
            )
            streamSourceRow(
                symbol: "display",
                title: "Screen",
                detail: record.screen == .none ? nil : record.screenDisplayLabel,
                active: record.screen != .none
            )
            streamContentSourceRow(index: 0, title: "Content 1", url: record.content1)
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    handleStreamAttachmentDrop(record: record, providers: providers, slot: .content1)
                }
            streamContentSourceRow(index: 1, title: "Content 2", url: record.content2)
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    handleStreamAttachmentDrop(record: record, providers: providers, slot: .content2)
                }
            streamSourceRow(
                symbol: "photo",
                title: "Background",
                detail: record.background?.lastPathComponent,
                active: record.background != nil
            )
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                handleStreamAttachmentDrop(record: record, providers: providers, slot: .background)
            }

            if let feedback = stream.lastCueFeedback {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.accent)
                    Text(feedback)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            LuttyIconButton(
                title: "Edit in Capture",
                systemImage: "slider.horizontal.3",
                detail: "Switch to Capture to change camera, microphone, screen, or attachments.",
                showsTitle: true
            ) {
                record.section = .capture
            }
            .accessibilityIdentifier("lutty.stream.editInCapture")
        }
    }

    private func streamSourceRow(symbol: String, title: String, detail: String?, active: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(title)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
            Spacer(minLength: 6)
            Text(detail ?? "None")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(active ? LuttyTheme.primary : LuttyTheme.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: active ? "checkmark.circle.fill" : "circle.dashed")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(active ? LuttyTheme.success : LuttyTheme.secondary.opacity(0.5))
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(detail ?? "None")")
    }

    private func streamContentSourceRow(index: Int, title: String, url: URL?) -> some View {
        let isSelected = stream.activeContentIndex == index
        let isPlaying = isSelected && stream.isContentPlaying
        let isVideo = url.map(MediaFormats.isVideo) ?? false

        return HStack(spacing: 8) {
            Image(systemName: isVideo ? "film" : "photo.on.rectangle")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(url != nil ? LuttyTheme.accent : LuttyTheme.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(title)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
            Spacer(minLength: 6)
            Text(url?.lastPathComponent ?? "None")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(url != nil ? LuttyTheme.primary : LuttyTheme.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if url != nil {
                Button {
                    stream.toggleContentPlayback(index: index)
                } label: {
                    Image(systemName: isPlaying ? "stop.fill" : (isSelected && !isVideo ? "checkmark.circle.fill" : "play.fill"))
                        .font(LuttyTheme.captionFont.weight(.semibold))
                }
                .buttonStyle(LuttyButtonStyle(prominent: isPlaying || isSelected, compact: true))
                .accessibilityLabel(isPlaying ? "Stop \(title)" : "Play \(title)")
                .optionTooltip(
                    isPlaying ? "Stop \(title)" : "Play \(title)",
                    detail: isPlaying
                        ? "Stop playing this content slot on the stream."
                        : "Show or play this content slot on the stream."
                )
            } else {
                Image(systemName: "circle.dashed")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary.opacity(0.5))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 2. Display

    private var displaySection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyPicker(
                "Preset",
                selection: $stream.selectedPreset,
                choices: StreamDisplayPreset.allCases.map { preset in
                    if let fixed = preset.fixedSize {
                        LuttyChoice(preset, "\(preset.title) (\(fixed.formatted))")
                    } else {
                        LuttyChoice(preset, preset.title)
                    }
                }
            )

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
                    LuttyBanner(severity: .error, message: sizeError)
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
                choices: StreamOutputModePreference.allCases.map { LuttyChoice($0, $0.title) }
            )
            .disabled(stream.isOnAir)

            if stream.outputModePreference == .realDisplay || !stream.secondaryRealDisplays.isEmpty {
                let secondary = stream.secondaryRealDisplays
                if secondary.isEmpty {
                    LuttyBanner(
                        severity: .warning,
                        message: "Connect a secondary monitor to use Secondary Display mode.",
                        systemImage: "display.trianglebadge.exclamationmark"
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
                        }
                    )
                    .disabled(stream.isOnAir)
                }
            }

            Toggle("Keep pointer out of virtual display", isOn: $stream.pointerGuardEnabled)
                .optionTooltip(
                    "Pointer Guard",
                    detail: "Clamps your cursor back onto your main display if it reaches Lutty's virtual Stream display."
                )

            Toggle("Show safe-area guide", isOn: $stream.showSafeArea)
                .optionTooltip(
                    "Safe-Area Guide",
                    detail: "Draws a translucent preview-only margin guide on the Programme monitor."
                )

            if !stream.virtualDisplaySupported {
                LuttyBanner(
                    severity: .info,
                    message: "macOS virtual display runtime is unavailable on this Mac. Automatic mode will use a secondary display or Output Window."
                )
            }
        }
    }

    // MARK: - 3. Sound (`Plan 113`)

    private var soundSummaryDetail: String {
        if let mic = record.selectedMicrophone {
            return mic.name
        }
        return "Shared via \(stream.selectedConnectApp.title)"
    }

    private var soundSection: some View {
        let mic = record.selectedMicrophone
        let contentVideos = [record.content1, record.content2]
            .compactMap { $0 }
            .filter(MediaFormats.isVideo)
        let contentAudioStatus: String = if contentVideos.isEmpty {
            "No content video attached"
        } else if stream.isContentPlaying {
            "Playing via system output"
        } else if contentVideos.count == 1 {
            "1 video ready (routes via \(stream.selectedConnectApp.title))"
        } else {
            "\(contentVideos.count) videos ready (route via \(stream.selectedConnectApp.title))"
        }

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            VStack(alignment: .leading, spacing: 6) {
                LuttyGroupLabel("Live Sound & Routing")

                streamSourceRow(
                    symbol: "mic.fill",
                    title: "Microphone",
                    detail: mic?.name ?? "None selected",
                    active: mic != nil
                )
                .accessibilityIdentifier("lutty.stream.sound.microphone")

                streamSourceRow(
                    symbol: "film",
                    title: "Content Audio",
                    detail: contentAudioStatus,
                    active: !contentVideos.isEmpty
                )
                .accessibilityIdentifier("lutty.stream.sound.contentAudio")

                streamSourceRow(
                    symbol: "video.bubble",
                    title: "Meeting App",
                    detail: stream.selectedConnectApp.title,
                    active: stream.isOnAir
                )
                .accessibilityIdentifier("lutty.stream.sound.meetingApp")

                LuttyIconButton(
                    title: "Configure Mic in Capture",
                    systemImage: "mic",
                    detail: "Switch to Capture to select a microphone input and verify live audio levels.",
                    showsTitle: true
                ) {
                    record.section = .capture
                    LuttySectionRegistry.open("record.sources")
                }
                .accessibilityIdentifier("lutty.stream.sound.configureMic")
            }
            .padding(LuttyTheme.rowSpacing)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.stream.sound.routingCard")

            LuttyGroupLabel("Share Sound Checklist")
            VStack(alignment: .leading, spacing: 5) {
                streamSoundChecklistItem(
                    "Select your microphone directly inside \(stream.selectedConnectApp.title) so your voice is not doubled."
                )
                streamSoundChecklistItem(
                    "Enable \"Share sound\" / \"Include sound\" inside \(stream.selectedConnectApp.title) when playing Content videos with audio."
                )
                if stream.recordToo {
                    streamSoundChecklistItem(
                        "Record Too is enabled: Lutty records your configured Capture microphone alongside the live stream."
                    )
                }
            }
            LuttyRowNote(StreamConnectGuide.sharedAudioNote, font: LuttyTheme.captionFont)
        }
    }

    private func streamSoundChecklistItem(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "checkmark.circle")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.accent)
                .padding(.top, 2)
                .accessibilityHidden(true)
            Text(text)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 4. Connect to…

    private var connectSection: some View {
        let guide = stream.activeConnectGuide
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyPicker(
                "App",
                selection: $stream.selectedConnectApp,
                choices: StreamConnectApp.allCases.map { LuttyChoice($0, $0.title) }
            )

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(guide.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 7) {
                        Text("\(index + 1).")
                            .font(LuttyTheme.secondaryFont.weight(.semibold).monospacedDigit())
                            .foregroundStyle(LuttyTheme.accent)
                            .frame(width: 16, alignment: .trailing)
                        Text(step)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            ForEach(guide.notes, id: \.self) { tip in
                LuttyBanner(severity: .info, message: tip)
            }

            LuttyBanner(severity: .info, message: guide.cameraTip, systemImage: "video.slash")
        }
    }
}
