import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Stream Stage

/// Main stage for `Record › Stream` (Plan 83):
/// - Flat edge-to-edge `PreviewTopStripBar` with live status, Layout template picker (1–9), Focus (Tab), Safe Area, and On Air toggle.
/// - Full-width aspect-locked Programme monitor showing exact `LiveCompositor` frames plus preview-only safe-area overlay.
/// Sources live in `StreamPanel`'s collapsible `Sources` inspector section (`record.stream.sources`).
struct StreamStage: View {
    @ObservedObject var workspace: Workspace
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
        PreviewTopStripBar {
            HStack(spacing: 6) {
                Circle()
                    .fill(stream.isOnAir ? Color.red : LuttyTheme.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                if stream.isOnAir {
                    Text("ON AIR")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.red)
                        .fixedSize()
                    Text("·")
                        .foregroundStyle(LuttyTheme.secondary)
                }
                Text(stream.statusSummary)
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(stream.isOnAir ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(-1)
            }
            .layoutPriority(-1)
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
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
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

            PreviewTopStripDivider()

            PreviewTopStripButton(
                stream.isOnAir ? "Off Air" : "On Air",
                systemImage: stream.isOnAir ? "stop.circle.fill" : "dot.radiowaves.left.and.right",
                isSelected: stream.isOnAir,
                isDestructive: stream.isOnAir,
                tint: stream.isOnAir ? .red : LuttyTheme.accent
            ) {
                stream.toggleOnAir()
            }
            .fixedSize()
            .accessibilityIdentifier("lutty.stream.onAirToggle")
        }
    }

    // MARK: - Programme Monitor

    private var programmeArea: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let aspect = CGFloat(max(0.1, stream.activeOutputDisplaySize.aspectRatio))
                let fitted = Self.fitSize(in: geometry.size, aspect: aspect)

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
                            .strokeBorder(Color.red.opacity(0.7), lineWidth: 1.5)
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
                        .foregroundStyle(.yellow)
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

    private static func fitSize(in available: CGSize, aspect: CGFloat) -> CGSize {
        guard available.width > 1, available.height > 1 else {
            return CGSize(width: 1, height: 1)
        }
        let widthByHeight = available.height * aspect
        if widthByHeight <= available.width {
            return CGSize(width: max(1, widthByHeight), height: max(1, available.height))
        } else {
            return CGSize(width: max(1, available.width), height: max(1, available.width / aspect))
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
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                    .padding(max(8, min(w, h) * 0.06))
            }
        }
    }
}

// MARK: - Stream Inspector Panel

/// Inspector sections for `Record › Stream` (Plan 83).
/// Every top-level view in `body` is a `LuttyDisclosure` registered in `LuttySectionRegistry`.
struct StreamPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var stream: StreamWorkspace

    var body: some View {
        // section-inventory: header
        streamReadinessHeader

        LuttyDisclosure(
            "Stream",
            id: "record.stream",
            systemImage: "dot.radiowaves.left.and.right",
            detail: stream.isOnAir ? "On Air" : "Off Air",
            revealed: stream.isOnAir
        ) {
            streamSection
        }
        .paletteTarget(.recordStream)

        LuttyDisclosure(
            "Sources",
            id: "record.stream.sources",
            systemImage: "rectangle.stack",
            detail: sourcesSummaryDetail
        ) {
            sourcesSection
        }

        LuttyDisclosure(
            "Display",
            id: "record.stream.display",
            systemImage: "display",
            detail: "\(stream.displaySize.formatted) · \(stream.frameRate.title)"
        ) {
            displaySection
        }
        .resetAction(title: "Reset Display Settings",
                     detail: "Restore 1080p, 30 fps, Automatic output mode, Pointer Guard on and Safe Area off.",
                     disabled: stream.isOnAir || stream.isDisplaySettingsDefault) {
            stream.resetDisplaySettings()
        }

        LuttyDisclosure(
            "Sound",
            id: "record.stream.sound",
            systemImage: "speaker.wave.2",
            detail: "Shared via meeting app"
        ) {
            soundSection
        }

        LuttyDisclosure(
            "Connect to…",
            id: "record.stream.connect",
            systemImage: "video.bubble",
            detail: stream.selectedConnectApp.title
        ) {
            connectSection
        }
    }

    // MARK: - Pinned Stream Readiness Header (UX-109)

    private var streamReadinessHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                stream.toggleOnAir()
            } label: {
                Label(
                    stream.isOnAir ? "Off Air" : "On Air",
                    systemImage: stream.isOnAir ? "stop.circle.fill" : "dot.radiowaves.left.and.right"
                )
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
            }
            .buttonStyle(.borderedProminent)
            .tint(stream.isOnAir ? .red : LuttyTheme.accent)
            .accessibilityIdentifier("lutty.stream.inspector.onAir")

            Text(stream.isOnAir
                 ? "ON AIR · \(stream.onAirElapsedText) · \(stream.activeRoute?.summary ?? stream.currentShareTargetName)"
                 : "Off Air · \(stream.currentShareTargetName) · \(stream.displaySize.formatted) · \(stream.frameRate.title)")
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(stream.isOnAir ? .red : LuttyTheme.secondary)
                .lineLimit(2)
        }
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.stream.readinessHeader")
    }

    // MARK: - 1. Stream

    private var streamSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let route = stream.activeRoute {
                LuttyValueRow("Output", value: route.summary)
                LuttyValueRow("Elapsed", value: stream.onAirElapsedText)
            } else {
                LuttyValueRow("Target", value: "\(stream.currentShareTargetName) · \(stream.displaySize.formatted)")
            }

            if let fallback = stream.fallbackNotice {
                callout(fallback, symbol: "info.circle", color: .yellow)
            }
            if let error = stream.errorMessage {
                callout(error, symbol: "exclamationmark.octagon", color: .red)
            }

            Toggle("Record too", isOn: $stream.recordToo)
                .disabled(stream.isOnAir)
                .optionTooltip(
                    "Record Too",
                    detail: "Save raw streams and cues alongside live streaming. Stops recording when you go Off Air."
                )

            VStack(alignment: .leading, spacing: 6) {
                Text("Layout")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                    ForEach(RecordWorkspace.layoutOptions) { option in
                        let selected = record.layoutID == option.id
                        Button {
                            stream.selectLayout(id: option.id)
                        } label: {
                            HStack(spacing: 4) {
                                Text("\(option.number)")
                                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                                Text(option.name)
                                    .font(LuttyTheme.captionFont.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? LuttyTheme.primary : LuttyTheme.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 5) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Layout \(option.number), \(option.name)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    Button {
                        stream.cycleFocus()
                    } label: {
                        Label("Focus (Tab)", systemImage: "arrow.triangle.2.circlepath")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(stream.focusedRole != .focus ? LuttyTheme.accent : LuttyTheme.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background { LuttyTheme.optionSurface(selected: stream.focusedRole != .focus, cornerRadius: 5) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cycle Focus")
                }
            }

            note("Nothing leaves your Mac except the display or window you explicitly share inside your meeting app.")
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
        VStack(alignment: .leading, spacing: 8) {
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
                        .font(.system(size: 10))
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
                .font(.system(size: 12))
                .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                Text(detail ?? "None")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Image(systemName: active ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 11))
                .foregroundStyle(active ? Color.green : LuttyTheme.secondary.opacity(0.5))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(detail ?? "None")")
    }

    private func streamContentSourceRow(index: Int, title: String, url: URL?) -> some View {
        let isSelected = stream.activeContentIndex == index
        let isPlaying = isSelected && stream.isContentPlaying
        let isVideo = url.map(MediaFormats.isVideo) ?? false

        return HStack(spacing: 8) {
            Image(systemName: isVideo ? "film" : "photo.on.rectangle")
                .font(.system(size: 12))
                .foregroundStyle(url != nil ? LuttyTheme.accent : LuttyTheme.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                Text(url?.lastPathComponent ?? "None")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if url != nil {
                Button {
                    stream.toggleContentPlayback(index: index)
                } label: {
                    Image(systemName: isPlaying ? "stop.fill" : (isSelected && !isVideo ? "checkmark.circle.fill" : "play.fill"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isPlaying || isSelected ? LuttyTheme.accent : LuttyTheme.primary)
                        .frame(width: 22, height: 22)
                        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "Stop \(title)" : "Play \(title)")
            } else {
                Image(systemName: "circle.dashed")
                    .font(.system(size: 11))
                    .foregroundStyle(LuttyTheme.secondary.opacity(0.5))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background { LuttyTheme.optionSurface(selected: isSelected, cornerRadius: 6) }
    }

    // MARK: - 2. Display

    private var displaySection: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                LuttyFormRow("Custom size", field: true) {
                    HStack(spacing: 6) {
                        TextField("Width", text: $stream.customWidthText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { stream.applyCustomDimensions() }
                            .accessibilityLabel("Stream width pixels")
                        Text("×")
                            .foregroundStyle(LuttyTheme.secondary)
                        TextField("Height", text: $stream.customHeightText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { stream.applyCustomDimensions() }
                            .accessibilityLabel("Stream height pixels")
                        Button("Apply") {
                            stream.applyCustomDimensions()
                        }
                        .controlSize(.small)
                    }
                }
                if let sizeError = stream.customSizeError {
                    callout(sizeError, symbol: "exclamationmark.triangle", color: .red)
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

            if stream.hasPendingDisplayChange {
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
                VStack(alignment: .leading, spacing: 8) {
                    callout(
                        warningDetail,
                        symbol: "exclamationmark.triangle",
                        color: .yellow
                    )
                    HStack(spacing: 8) {
                        Button("Apply & Recreate") {
                            stream.confirmPendingDisplayChange()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button("Cancel") {
                            stream.cancelPendingDisplayChange()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(8)
                .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 7))
            }

            LuttyPicker(
                "Output mode",
                selection: $stream.outputModePreference,
                choices: StreamOutputModePreference.allCases.map { LuttyChoice($0, $0.title) }
            )
            .disabled(stream.isOnAir)

            if stream.outputModePreference == .realDisplay || !stream.secondaryRealDisplays.isEmpty {
                let secondary = stream.secondaryRealDisplays
                if secondary.isEmpty {
                    callout("Connect a secondary monitor to use Secondary Display mode.", symbol: "display.trianglebadge.exclamationmark", color: .yellow)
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
                callout(
                    "macOS virtual display runtime is unavailable on this Mac. Automatic mode will use a secondary display or Output Window.",
                    symbol: "info.circle",
                    color: LuttyTheme.secondary
                )
            }
        }
    }

    // MARK: - 3. Sound

    private var soundSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            note(StreamConnectGuide.sharedAudioNote)
            note("Enable \"Share sound\" / \"Include sound\" inside your meeting app when playing Content videos with audio.")
        }
    }

    // MARK: - 4. Connect to…

    private var connectSection: some View {
        let guide = stream.activeConnectGuide
        return VStack(alignment: .leading, spacing: 10) {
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
                callout(tip, symbol: "info.circle", color: LuttyTheme.secondary)
            }

            callout(guide.cameraTip, symbol: "video.slash", color: LuttyTheme.accent)
        }
    }

    // MARK: - Helpers

    private func note(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func callout(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
