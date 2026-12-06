import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Stream Stage

/// Main stage for `Record › Stream` (Plan 83):
/// - Top bar with live status badge, prominent On Air / Off Air toggle, and Safe Area guide toggle.
/// - Left narrow Sources card (Camera, Screen, Content 1 & 2 with play controls, Background, "Edit in Capture").
/// - Center aspect-locked Programme monitor showing exact `LiveCompositor` frames plus preview-only safe-area overlay.
/// - Bottom switching strip (numbered layouts 1–9, Focus [Tab], and Content triggers).
struct StreamStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var stream: StreamWorkspace

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            HStack(spacing: 0) {
                sourcesCard
                    .frame(width: 204)
                Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                programmeArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            switchingStrip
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

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Circle()
                    .fill(stream.isOnAir ? Color.red : LuttyTheme.secondary.opacity(0.45))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                if stream.isOnAir {
                    Text("ON AIR")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.red)
                    Text("·")
                        .foregroundStyle(LuttyTheme.secondary)
                    Text(stream.statusSummary)
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(stream.statusSummary)
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                stream.isOnAir ? Color.red.opacity(0.14) : LuttyTheme.inspector,
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(stream.isOnAir ? Color.red.opacity(0.45) : LuttyTheme.divider)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(stream.isOnAir ? "On Air, \(stream.statusSummary)" : stream.statusSummary)

            Spacer(minLength: 8)

            Toggle(isOn: $stream.showSafeArea) {
                Label("Safe Area", systemImage: "viewfinder")
                    .font(LuttyTheme.secondaryFont)
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .optionTooltip(
                "Safe Area Guide",
                detail: "Shows 5% and 10% preview-only margins on Programme so faces and titles stay clear of meeting-app chrome. Never drawn on the output display."
            )

            Button {
                stream.toggleOnAir()
            } label: {
                Label(
                    stream.isOnAir ? "Off Air" : "On Air",
                    systemImage: stream.isOnAir ? "stop.circle.fill" : "dot.radiowaves.left.and.right"
                )
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
            }
            .buttonStyle(.borderedProminent)
            .tint(stream.isOnAir ? .red : LuttyTheme.accent)
            .accessibilityIdentifier("lutty.stream.onAirToggle")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Left Sources Card

    private var sourcesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sources")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)

            VStack(alignment: .leading, spacing: 8) {
                sourceRow(
                    symbol: "video",
                    title: "Camera",
                    detail: record.selectedCamera?.name,
                    active: record.cameraID != nil
                )
                sourceRow(
                    symbol: "display",
                    title: "Screen",
                    detail: record.screen == .none ? nil : record.screenDisplayLabel,
                    active: record.screen != .none
                )
                contentSourceRow(index: 0, title: "Content 1", url: record.content1)
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        handleAttachmentDrop(providers, slot: .content1)
                    }
                contentSourceRow(index: 1, title: "Content 2", url: record.content2)
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        handleAttachmentDrop(providers, slot: .content2)
                    }
                sourceRow(
                    symbol: "photo",
                    title: "Background",
                    detail: record.background?.lastPathComponent,
                    active: record.background != nil
                )
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    handleAttachmentDrop(providers, slot: .background)
                }
            }

            Spacer(minLength: 8)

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

            Button {
                record.section = .capture
            } label: {
                Label("Edit in Capture", systemImage: "slider.horizontal.3")
                    .font(LuttyTheme.secondaryFont)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle())
            .accessibilityIdentifier("lutty.stream.editInCapture")
        }
        .padding(12)
        .background(LuttyTheme.inspector.opacity(0.65))
    }

    private func sourceRow(symbol: String, title: String, detail: String?, active: Bool) -> some View {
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

    private func contentSourceRow(index: Int, title: String, url: URL?) -> some View {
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

    // MARK: - Center Programme Monitor

    private var programmeArea: some View {
        VStack(spacing: 8) {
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
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(stream.isOnAir ? Color.red.opacity(0.6) : LuttyTheme.divider, lineWidth: stream.isOnAir ? 1.5 : 1)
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
        }
        .padding(16)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleAttachmentDrop(providers, slot: nil)
        }
    }

    private func handleAttachmentDrop(_ providers: [NSItemProvider], slot: RecordAttachmentSlot?) -> Bool {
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

    // MARK: - Bottom Switching Strip

    private var switchingStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(RecordWorkspace.layoutOptions) { option in
                    let selected = record.layoutID == option.id
                    Button {
                        stream.selectLayout(id: option.id)
                    } label: {
                        HStack(spacing: 5) {
                            Text("\(option.number)")
                                .font(.system(size: 11, weight: .bold).monospacedDigit())
                                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                            Text(option.name)
                                .font(LuttyTheme.captionFont.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? LuttyTheme.primary : LuttyTheme.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 6) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Layout \(option.number), \(option.name)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }

                Divider().frame(height: 18).padding(.horizontal, 4)

                Button {
                    stream.cycleFocus()
                } label: {
                    Label("Focus (Tab)", systemImage: "arrow.triangle.2.circlepath")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background { LuttyTheme.optionSurface(selected: stream.focusedRole != .focus, cornerRadius: 6) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cycle Focus")

                if record.content1 != nil {
                    contentStripButton(index: 0, label: "Content 1")
                }
                if record.content2 != nil {
                    contentStripButton(index: 1, label: "Content 2")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(LuttyTheme.inspector.opacity(0.5))
    }

    private func contentStripButton(index: Int, label: String) -> some View {
        let active = stream.activeContentIndex == index
        let playing = active && stream.isContentPlaying
        return Button {
            stream.toggleContentPlayback(index: index)
        } label: {
            Label(label, systemImage: playing ? "stop.fill" : "play.fill")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background { LuttyTheme.optionSurface(selected: active, cornerRadius: 6) }
        }
        .buttonStyle(.plain)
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
            systemImage: "speaker.wave.2"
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

            note("Nothing leaves your Mac except the display or window you explicitly share inside your meeting app.")
        }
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
                        "Secondary",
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
