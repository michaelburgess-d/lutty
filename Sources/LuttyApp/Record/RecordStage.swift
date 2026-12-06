import AVFoundation
import LuttyCore
import SwiftUI

/// The Record tab's left-hand column (plan 82): the active subtab's stage (Capture or Stream, chosen in the
/// inspector masthead). For Capture that is the chosen layout with the live camera in its slot while setting up,
/// the countdown, the recording's status while recording, and the take's player afterwards. Every control is in the inspector.
struct RecordStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        Group {
            switch record.section {
            case .capture:
                if record.phase == .review, let review = record.review {
                    RecordReviewStage(record: record, review: review)
                } else if record.phase == .recording || record.phase == .finalising {
                    RecordingStatusStage(record: record)
                } else {
                    RecordSetupStage(workspace: workspace, record: record)
                }
            case .composite:
                CompositeStage(workspace: workspace, record: record, composite: record.composite)
            case .stream:
                StreamStage(workspace: workspace, record: record, stream: record.stream)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LuttyTheme.canvas)
        .onAppear { record.setStageVisible(true) }
        .onDisappear { record.setStageVisible(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.record.stage")
    }
}

/// Setting up: edge-to-edge preview top strip (template picker, Studio toggle / full Studio tools, Pause Preview),
/// then the clean borderless layout canvas and bottom guidance note.
private struct RecordSetupStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @StateObject private var studioPrompt = StudioSaveLayoutPromptState()

    @MainActor private final class StudioSaveLayoutPromptState: ObservableObject {
        @Published var showingSaveSheet = false
        @Published var draftName = ""
    }

    var body: some View {
        VStack(spacing: 0) {
            if record.phase == .idle && record.isLayoutStudioOpen {
                RecordLayoutStudioToolbar(
                    studio: record.captureStudioAdapter(),
                    previewPaused: record.previewPaused,
                    onTogglePreviewPaused: record.togglePreviewPaused,
                    onDoneStudio: { record.exitLayoutStudio() }
                )
            } else {
                simpleCaptureTopStrip
            }
            RecordLayoutPreview(workspace: workspace, record: record)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    VStack(spacing: 6) {
                        if record.phase == .idle && record.isLayoutStudioOpen {
                            CanvasModeBar(model: layoutStudioModeBarModel)
                        }
                        statusBanner
                    }
                    .padding(.top, 10)
                }
                .overlay {
                    if case .countdown(let count) = record.phase {
                        countdown(count)
                    } else if record.phase == .preparing || record.phase == .starting {
                        ProgressView(record.phase == .starting ? "Starting…" : "Checking permissions…")
                            .padding(16)
                            .background(LuttyTheme.inspector.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            hint
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .sheet(isPresented: $studioPrompt.showingSaveSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Save Layout As")
                    .font(LuttyTheme.sectionFont)
                TextField("Layout name", text: $studioPrompt.draftName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitSaveLayout() }
                HStack {
                    Spacer()
                    Button("Cancel") { studioPrompt.showingSaveSheet = false }
                    Button("Save") { commitSaveLayout() }
                        .buttonStyle(.borderedProminent)
                        .disabled(studioPrompt.draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
            .frame(width: 300)
        }
    }

    private var simpleCaptureTopStrip: some View {
        PreviewTopStripBar {
            Menu {
                Section("Built-in Layouts") {
                    ForEach(RecordWorkspace.layoutOptions) { option in
                        Button {
                            record.selectSimpleLayout(option.id)
                        } label: {
                            let label = "\(option.number)  \(option.name)"
                            if record.layoutID == option.id && !record.hasCustomizedActiveLayout {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }
                if !record.userLayouts.isEmpty {
                    Section("Saved Layouts") {
                        ForEach(record.userLayouts, id: \.id) { saved in
                            Button {
                                record.selectNamedLayout(saved)
                            } label: {
                                if record.activeLayout.id == saved.id {
                                    Label(saved.name, systemImage: "checkmark")
                                } else {
                                    Text(saved.name)
                                }
                            }
                        }
                    }
                }
            } label: {
                PreviewTopStripMenuLabel(title: record.layoutName, systemImage: "rectangle.3.group")
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(record.phase != .idle)
            .accessibilityLabel("Layout")
            .accessibilityValue(record.layoutName)
            .help("Choose a layout template.")

            PreviewTopStripDivider()

            PreviewTopStripButton("Studio", systemImage: "slider.horizontal.below.rectangle") {
                record.enterLayoutStudio()
            }
            .fixedSize()
            .disabled(record.phase != .idle)
            .help("Open Layout Studio to move, resize, and style parts directly on the canvas.")
        } trailing: {
            if record.phase == .idle {
                PreviewTopStripButton(
                    record.previewPaused ? "Resume" : "Pause",
                    systemImage: record.previewPaused ? "play.fill" : "pause.fill",
                    isSelected: record.previewPaused,
                    action: record.togglePreviewPaused
                )
                .fixedSize()
                .help(record.previewPaused
                      ? "Resume live camera, microphone, and screen preview."
                      : "Pause live preview monitors without changing your sources.")
            }
        }
    }

    private func commitSaveLayout() {
        let trimmed = studioPrompt.draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let saved = record.saveNamedLayout(name: trimmed) {
            record.selectNamedLayout(saved)
        }
        studioPrompt.showingSaveSheet = false
    }

    private var layoutStudioModeBarModel: CanvasModeBarModel {
        let partCount = record.activeLayout.unifiedLayerOrder().count
        return CanvasModeBarModel(
            kind: .layoutStudio,
            title: "Layout Studio",
            target: record.layoutName,
            state: "\(partCount) \(partCount == 1 ? "part" : "parts")",
            systemImage: "rectangle.3.group",
            secondaryAction: .init(
                "Save Layout As…",
                hint: "Save this customised layout as a reusable layout."
            ) {
                studioPrompt.draftName = "\(record.layoutName) Custom"
                studioPrompt.showingSaveSheet = true
            },
            doneAction: .init(
                "Done",
                systemImage: "checkmark",
                hint: "Leave Layout Studio and keep this layout active."
            ) {
                record.exitLayoutStudio()
            },
            keyHint: "Esc",
            onEscape: { record.exitLayoutStudio() }
        )
    }

    @ViewBuilder private var statusBanner: some View {
        if record.phase == .idle {
            if record.previewPaused {
                HStack(spacing: 8) {
                    Image(systemName: "pause.circle.fill").foregroundStyle(.yellow)
                    Text("Live preview paused")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                    Button("Resume") { record.setPreviewPaused(false) }
                        .font(.system(size: 11, weight: .semibold))
                        .buttonStyle(LuttyButtonStyle(prominent: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(LuttyTheme.inspector.opacity(0.92), in: Capsule())
                .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
            } else if record.previewSuspendedByOcclusion {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash").foregroundStyle(.yellow)
                    Text("Window covered — live preview paused until visible")
                        .font(LuttyTheme.secondaryFont)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(LuttyTheme.inspector.opacity(0.92), in: Capsule())
                .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
                .allowsHitTesting(false)
            } else if record.screenPermissionRequested && record.permission(.screen) != .authorized {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield").foregroundStyle(.yellow)
                    Text("Screen Recording permission requires relaunching Lutty")
                        .font(LuttyTheme.secondaryFont)
                    if record.canRelaunchAppBundle {
                        Button("Restart Lutty") { record.relaunchAppForPermissions() }
                            .font(.system(size: 11, weight: .semibold))
                            .buttonStyle(LuttyButtonStyle(prominent: true))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(LuttyTheme.inspector.opacity(0.94), in: Capsule())
                .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
            }
        }
    }

    private func countdown(_ count: Int) -> some View {
        VStack(spacing: 8) {
            Text("Starting…")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
            Text("\(count)")
                .font(.system(size: 96, weight: .bold).monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
            Button("Cancel", action: record.cancelCountdown)
                .keyboardShortcut(.cancelAction)
                .accessibilityHint("Stops the countdown without recording.")
        }
        .padding(24)
        .background(LuttyTheme.inspector.opacity(0.88), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Starting, recording starts in \(count)")
    }

    @ViewBuilder private var hint: some View {
        let keys = LuttySettings.shared.shortcuts.bindings(for: .startRecording).first?.display
        VStack(spacing: 4) {
            Text(record.hasAnySource
                 ? "\(record.layoutName) layout. Press Record\(keys.map { " (\($0))" } ?? "") to start after a "
                    + "3-second countdown. Lutty’s own windows are left out of the screen recording."
                 : "Choose a camera, microphone or screen in Sources. Any of them can be None.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if !record.isLayoutStudioOpen {
                Text("Records camera, microphone and screen as separate synced files. This layout is your starting point in Composite — nothing is baked in.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The chosen layout's slots and custom overlay parts on a 16:9 canvas with live camera + live `SCStream`
/// screen previews, alpha-cutout visual borders, and the interactive `RecordLayoutEditorCanvas` overlay.
struct RecordLayoutPreview: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject private var cameraPreview: RecordCameraPreview
    @ObservedObject private var screenPreview: RecordScreenPreview

    init(workspace: Workspace, record: RecordWorkspace) {
        self.workspace = workspace
        self.record = record
        _cameraPreview = ObservedObject(wrappedValue: record.cameraPreview)
        _screenPreview = ObservedObject(wrappedValue: record.screenPreview)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = Self.fit(geometry.size)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.black)

                ForEach(record.stageLayers(in: size)) { item in
                    switch item {
                    case let .slot(slot):
                        slotView(slot, canvasSize: size)
                            .frame(width: max(1, slot.rect.width), height: max(1, slot.rect.height))
                            .offset(x: slot.rect.minX, y: slot.rect.minY)
                    case let .part(part, rect):
                        overlayPartView(part, rect: rect, canvasSize: size)
                            .frame(width: max(1, rect.width), height: max(1, rect.height))
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }

                if record.phase == .idle && record.isLayoutStudioOpen {
                    RecordLayoutEditorCanvas(
                        studio: record.captureStudioAdapter(),
                        canvasSize: size,
                        onInspectPart: { partID in
                            record.selectedStudioPartID = partID
                            record.revealAndHighlightSection("record.styles")
                            workspace.showLayoutRegion(.inspector)
                        }
                    )
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Layout preview")
        .accessibilityValue("\(record.layoutName): " + record.layoutSlots(in: CGSize(width: 16, height: 9))
            .map { $0.filled ? $0.title : "\($0.title), empty" }.joined(separator: ", ")
            + (cameraPreview.failure.map { ". \($0)" } ?? ""))
    }

    private static func fit(_ size: CGSize) -> CGSize {
        let width = min(size.width, size.height * 16 / 9)
        return CGSize(width: max(1, width), height: max(1, width * 9 / 16))
    }

    @ViewBuilder
    private func slotView(_ slot: RecordLayoutSlot, canvasSize: CGSize) -> some View {
        let minCanvasDim = min(canvasSize.width, canvasSize.height)
        let resolvedShadow: CompositeSlotShadow? = slot.shadow ?? (
            slot.hasShadow ? CompositeSlotShadow(opacity: 0.35, blurFraction: 0.015, offsetYFraction: 0.008) : nil
        )
        let slotSize = CGSize(width: max(1, slot.rect.width), height: max(1, slot.rect.height))

        ZStack {
            // Clipped slot content + optional backdrop
            ZStack {
                backdropLayer(slot.backdropStyle)
                slotInnerContent(slot)
            }
            .frame(width: slotSize.width, height: slotSize.height)
            .clipShape(RecordSlotShape(shape: slot.shape))
            .opacity(slot.opacity)
            .shadow(
                color: Color.black.opacity(resolvedShadow?.opacity ?? 0),
                radius: CGFloat(resolvedShadow?.blurFraction ?? 0) * minCanvasDim,
                x: 0,
                y: CGFloat(resolvedShadow?.offsetYFraction ?? 0) * canvasSize.height
            )

            // Solid border stroke (or subtle guide stroke when no border/visualBorder)
            if let border = slot.border, border.widthFraction > 0 {
                RecordSlotShape(shape: slot.shape)
                    .strokeBorder(
                        RecordStudioAssetCache.color(fromHex: border.colorHex),
                        lineWidth: max(1, CGFloat(border.widthFraction) * minCanvasDim)
                    )
                    .opacity(slot.opacity)
            } else if slot.visualBorder == nil {
                RecordSlotShape(shape: slot.shape)
                    .strokeBorder(LuttyTheme.divider.opacity(0.65), lineWidth: 1)
            }

            // Alpha-cutout visual border composited strictly ABOVE clipped slot content
            if let visualBorder = slot.visualBorder, !visualBorder.isEmpty {
                visualBorderOverlay(visualBorder, in: slotSize, slotOpacity: slot.opacity)
            }

            // Filled-slot source caption so the stage reads as a setup summary at a glance (UX-112).
            if record.phase == .idle, slot.filled, let caption = filledSlotCaption(for: slot) {
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Text(caption)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.62), in: Capsule())
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                }
                .allowsHitTesting(false)
            }

            // Brief accent pulse when an attachment was just assigned to this slot from MediaSelector
            if record.highlightedDropSlotRole == slot.role {
                RecordSlotShape(shape: slot.shape)
                    .strokeBorder(LuttyTheme.accent, lineWidth: 2.5)
                    .allowsHitTesting(false)
            }
        }
    }

    private func filledSlotCaption(for slot: RecordLayoutSlot) -> String? {
        switch slot.role {
        case .camera:
            guard record.cameraID != nil, record.permission(.camera) == .authorized else { return nil }
            return record.selectedCamera?.name ?? "Camera"
        case .focus:
            if slot.isScreen {
                return record.screenDisplayLabel
            }
            return slot.mediaURL?.lastPathComponent
        case .secondary, .background:
            return slot.mediaURL?.lastPathComponent
        case .card:
            return nil
        }
    }

    @ViewBuilder
    private func slotInnerContent(_ slot: RecordLayoutSlot) -> some View {
        let showsCamera = slot.isCamera && record.cameraID != nil
        let showsScreen = slot.isScreen && record.screen != .none
        let isStartingOrCountdown: Bool = {
            switch record.phase {
            case .countdown, .starting: true
            default: false
            }
        }()

        if showsCamera {
            if isStartingOrCountdown, let frozen = record.frozenCameraFrame {
                Image(nsImage: frozen)
                    .resizable()
                    .aspectRatio(contentMode: slot.fit == .fill ? .fill : .fit)
                    .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
            } else if record.previewPaused {
                stateBadge(symbol: "pause.circle", title: "Camera Paused", color: .yellow)
            } else if record.previewSuspendedByOcclusion {
                stateBadge(symbol: "eye.slash", title: "Window Occluded", color: .yellow)
            } else if record.permission(.camera) != .authorized {
                let status = record.permission(.camera)
                actionBadge(
                    symbol: "video.slash",
                    title: status == .notDetermined ? "Allow Camera…" : "Open Settings",
                    subtitle: status == .notDetermined ? "Camera not yet allowed" : "Camera permission \(status.displayTitle.lowercased())",
                    color: .yellow
                ) {
                    if status == .notDetermined {
                        record.requestPermission(.camera)
                    } else {
                        record.openPrivacySettings(.camera)
                    }
                }
            } else if let failure = cameraPreview.failure {
                stateBadge(symbol: "video.slash", title: failure, color: .yellow)
            } else if cameraPreview.deviceID != nil {
                RecordCameraPreviewView(session: cameraPreview.session, fit: slot.fit)
                    .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
            } else {
                stateBadge(symbol: "video", title: "Starting Camera…", color: LuttyTheme.secondary)
            }
        } else if showsScreen {
            screenSlotContent(slot, isStartingOrCountdown: isStartingOrCountdown)
        } else if let mediaURL = slot.mediaURL,
                  MediaFormats.isStill(mediaURL),
                  let image = RecordStudioAssetCache.overlayImage(path: mediaURL.path) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: slot.fit == .fill ? .fill : .fit)
                .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
        } else if !slot.filled && record.phase == .idle {
            emptySlotActionView(slot)
        } else {
            Rectangle().fill(slot.filled ? LuttyTheme.raised : LuttyTheme.inspector)
            VStack(spacing: 4) {
                Image(systemName: slot.symbol).font(.system(size: 18))
                Text(slot.title).font(LuttyTheme.secondaryFont).lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(slot.filled ? LuttyTheme.primary : LuttyTheme.secondary)
            .padding(4)
        }
    }

    @ViewBuilder
    private func emptySlotActionView(_ slot: RecordLayoutSlot) -> some View {
        let actionLabel: String = switch slot.role {
        case .camera: "Choose Camera…"
        case .focus: "Choose Screen…"
        case .secondary: "Add Video or Picture…"
        case .background: "Add Background…"
        case .card: "Title Card"
        }

        ZStack {
            Rectangle().fill(LuttyTheme.inspector)
            if slot.role == .card {
                VStack(spacing: 4) {
                    Image(systemName: slot.symbol).font(.system(size: 18))
                    Text(slot.title).font(LuttyTheme.secondaryFont)
                }
                .foregroundStyle(LuttyTheme.secondary)
            } else {
                Button {
                    triggerEmptySlotAction(for: slot)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: slot.symbol)
                            .font(.system(size: 18))
                            .foregroundStyle(LuttyTheme.secondary)
                        Text(actionLabel)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(LuttyTheme.raised, in: Capsule())
                            .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(actionLabel)
                .accessibilityIdentifier("lutty.record.stage.slot.\(slot.role.rawValue)")
            }
        }
    }

    private func triggerEmptySlotAction(for slot: RecordLayoutSlot) {
        switch slot.role {
        case .camera:
            if let firstCam = record.cameras.first {
                record.cameraID = firstCam.id
            }
            record.revealAndHighlightSection("record.sources")
        case .focus:
            record.presentScreenPicker()
        case .secondary:
            if let url = Self.chooseAttachmentFile(title: "Content") {
                record.setContentAttachment(url)
            }
        case .background:
            if let url = Self.chooseAttachmentFile(title: "Background") {
                record.setAttachment(url, for: .background)
            }
        case .card:
            break
        }
    }

    private static func chooseAttachmentFile(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.message = "Choose a video or picture for \(title)"
        panel.allowedContentTypes = [.movie, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    @ViewBuilder
    private func screenSlotContent(_ slot: RecordLayoutSlot, isStartingOrCountdown: Bool) -> some View {
        let needsScreenPermission = record.screen != .picker && record.permission(.screen) != .authorized
        let missingPickerFilter = record.screen == .picker && record.pickerScreenFilter == nil

        ZStack {
            if isStartingOrCountdown, let frozen = record.frozenScreenFrame {
                Image(nsImage: frozen)
                    .resizable()
                    .aspectRatio(contentMode: slot.fit == .fill ? .fill : .fit)
                    .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
            } else if screenPreview.state == .running || screenPreview.state == .starting {
                RecordScreenPreviewView(preview: screenPreview, fit: slot.fit)
                    .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
            } else {
                Rectangle().fill(LuttyTheme.inspector)
            }

            if isStartingOrCountdown && record.frozenScreenFrame != nil {
                EmptyView()
            } else if needsScreenPermission {
                if record.screenPermissionRequested && record.canRelaunchAppBundle {
                    actionBadge(
                        symbol: "arrow.clockwise.circle",
                        title: "Restart Lutty to Apply",
                        subtitle: "Screen Recording requires a restart",
                        color: .yellow
                    ) {
                        record.relaunchAppForPermissions()
                    }
                } else {
                    let status = record.permission(.screen)
                    actionBadge(
                        symbol: "lock.shield",
                        title: status == .notDetermined ? "Allow Screen Recording…" : "Open Settings",
                        subtitle: "Or use Choose Screen… in Sources",
                        color: .yellow
                    ) {
                        if status == .notDetermined {
                            record.requestPermission(.screen)
                        } else {
                            record.openPrivacySettings(.screen)
                        }
                    }
                }
            } else if missingPickerFilter {
                actionBadge(
                    symbol: "display",
                    title: "Choose Screen…",
                    subtitle: nil,
                    color: LuttyTheme.primary
                ) {
                    record.presentScreenPicker()
                }
            } else {
                switch screenPreview.state {
                case .running:
                    EmptyView()
                case .starting:
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Connecting screen preview…")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.primary)
                    }
                    .padding(10)
                    .background(LuttyTheme.inspector.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                case .paused:
                    stateBadge(symbol: "pause.circle", title: "Screen Preview Paused", color: .yellow)
                case .occluded:
                    stateBadge(symbol: "eye.slash", title: "Window Occluded", color: .yellow)
                case let .failed(message):
                    stateBadge(symbol: "display.trianglebadge.exclamationmark", title: message, color: .yellow)
                case .idle, .stopped:
                    stateBadge(symbol: "display", title: slot.title, color: LuttyTheme.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func overlayPartView(_ part: CompositeOverlayPart, rect: CGRect, canvasSize: CGSize) -> some View {
        let minCanvasDim = min(canvasSize.width, canvasSize.height)
        let partSize = CGSize(width: max(1, rect.width), height: max(1, rect.height))
        let effectiveOpacity = part.opacity.isFinite ? min(1, max(0, part.opacity)) : 1.0

        ZStack {
            ZStack {
                backdropLayer(part.backdropStyle)
                switch part.content {
                case let .image(path, fit):
                    if let img = RecordStudioAssetCache.overlayImage(path: path) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: fit == .fill ? .fill : .fit)
                            .scaleEffect(x: part.isMirrored ? -1 : 1, y: 1)
                    } else {
                        stateBadge(symbol: "photo", title: part.name, color: LuttyTheme.secondary)
                    }
                case let .text(spec):
                    textOverlayContent(spec, in: partSize)
                        .scaleEffect(x: part.isMirrored ? -1 : 1, y: 1)
                }
            }
            .frame(width: partSize.width, height: partSize.height)
            .clipShape(RecordSlotShape(shape: part.shape))
            .opacity(effectiveOpacity)
            .shadow(
                color: Color.black.opacity(part.shadow?.opacity ?? 0),
                radius: CGFloat(part.shadow?.blurFraction ?? 0) * minCanvasDim,
                x: 0,
                y: CGFloat(part.shadow?.offsetYFraction ?? 0) * canvasSize.height
            )

            if let border = part.border, border.widthFraction > 0 {
                RecordSlotShape(shape: part.shape)
                    .strokeBorder(
                        RecordStudioAssetCache.color(fromHex: border.colorHex),
                        lineWidth: max(1, CGFloat(border.widthFraction) * minCanvasDim)
                    )
                    .opacity(effectiveOpacity)
            }

            if let visualBorder = part.visualBorder, !visualBorder.isEmpty {
                visualBorderOverlay(visualBorder, in: partSize, slotOpacity: effectiveOpacity)
            }
        }
    }

    @ViewBuilder
    private func textOverlayContent(_ spec: CompositeOverlayTextSpec, in size: CGSize) -> some View {
        let tokenContext = TextTokenContext(
            fileName: record.name,
            captureDate: Date(),
            camera: record.selectedCamera?.name,
            title: record.name
        )
        let pixelSize = CGSize(width: max(2, size.width * 2), height: max(2, size.height * 2))
        if let cgImage = RecordStudioAssetCache.textOverlayImage(
            spec: spec,
            pixelSize: pixelSize,
            tokenContext: tokenContext
        ) {
            Image(decorative: cgImage, scale: 2.0)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
        } else {
            Color.clear
                .frame(width: size.width, height: size.height)
        }
    }

    @ViewBuilder
    private func backdropLayer(_ style: CompositeBackdropStyle) -> some View {
        switch style {
        case .none:
            Color.clear
        case .frostedGlass:
            ZStack {
                Rectangle().fill(Color(red: 0.14, green: 0.16, blue: 0.22).opacity(0.42))
                Rectangle().fill(Color(red: 0.92, green: 0.95, blue: 1.0).opacity(0.18))
            }
        case .darkCard:
            Rectangle().fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.84))
        }
    }

    @ViewBuilder
    private func visualBorderOverlay(_ spec: VisualBorderSpec, in slotSize: CGSize, slotOpacity: Double) -> some View {
        let localRect = CGRect(origin: .zero, size: slotSize)
        let borderRect = CompositeRenderer.visualBorderRect(for: localRect, spec: spec)
        if borderRect.width > 1, borderRect.height > 1,
           let nsImage = RecordStudioAssetCache.visualBorderImage(
               for: spec,
               pixelSize: CGSize(width: borderRect.width * 2, height: borderRect.height * 2)
           ) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .frame(width: borderRect.width, height: borderRect.height)
                .position(x: borderRect.midX, y: borderRect.midY)
                .opacity(spec.opacity * slotOpacity)
                .allowsHitTesting(false)
        }
    }

    private func stateBadge(symbol: String, title: String, color: Color) -> some View {
        ZStack {
            Rectangle().fill(LuttyTheme.inspector)
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 18))
                Text(title)
                    .font(LuttyTheme.secondaryFont)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            .foregroundStyle(color)
            .padding(8)
        }
        .accessibilityElement(children: .combine)
    }

    private func actionBadge(
        symbol: String,
        title: String,
        subtitle: String?,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        ZStack {
            Rectangle().fill(LuttyTheme.inspector)
            Button(action: action) {
                VStack(spacing: 5) {
                    Image(systemName: symbol)
                        .font(.system(size: 18))
                        .foregroundStyle(color)
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(color)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(color.opacity(0.14), in: Capsule())
                        .overlay { Capsule().strokeBorder(color.opacity(0.45)) }
                    if let subtitle {
                        Text(subtitle)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
        }
    }
}

/// A layout slot's outline backed directly by `CompositeRenderer.shapePath(for:in:)` for exact parity
/// across all 6 `CompositeSlotShape` variants (rectangle, rounded, circle, squircle, ellipse, pill),
/// conforming to `InsettableShape` so `.strokeBorder(...)` draws strictly inset identically to `CompositeRenderer.makeBorder`.
struct RecordSlotShape: InsettableShape {
    let shape: CompositeSlotShape
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let insetRect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard insetRect.width > 0, insetRect.height > 0 else { return Path() }
        let adjustedShape: CompositeSlotShape
        if insetAmount != 0 {
            switch shape {
            case let .rounded(fraction):
                let outerMin = min(rect.width, rect.height)
                let innerMin = min(insetRect.width, insetRect.height)
                let outerR = CGFloat(fraction) * outerMin
                let nextFrac = innerMin > 0 ? max(0, Double((outerR - insetAmount) / innerMin)) : 0
                adjustedShape = .rounded(cornerFraction: nextFrac)
            case let .squircle(fraction):
                let outerMin = min(rect.width, rect.height)
                let innerMin = min(insetRect.width, insetRect.height)
                let outerR = CGFloat(fraction) * outerMin
                let nextFrac = innerMin > 0 ? max(0, Double((outerR - insetAmount) / innerMin)) : 0
                adjustedShape = .squircle(cornerFraction: nextFrac)
            default:
                adjustedShape = shape
            }
        } else {
            adjustedShape = shape
        }
        return Path(CompositeRenderer.shapePath(for: adjustedShape, in: insetRect))
    }
}

/// While recording: the time, the sources being recorded and any faults. The preview is off, since you are
/// presenting elsewhere; Stop and Mark are in the inspector, the floating strip and the menu bar.
private struct RecordingStatusStage: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                if record.phase == .finalising {
                    ProgressView().controlSize(.small)
                    Text("Finishing files…").font(LuttyTheme.sectionFont)
                } else {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
                    Text("Recording").font(LuttyTheme.sectionFont)
                }
            }
            Text(record.elapsedText)
                .font(.system(size: 54, weight: .semibold).monospacedDigit())
                .accessibilityLabel("Elapsed")
                .accessibilityValue(record.elapsedText)
            if record.microphoneID != nil {
                RecordLevelMeter(
                    reading: record.micLevel,
                    ballistics: record.micMeterBallistics,
                    stereo: record.microphoneUsesStereoMeter,
                    label: "Microphone",
                    onClearClip: record.clearMicClipLatch
                )
                .frame(maxWidth: 260)
            }
            if record.systemAudio && record.screen != .none {
                RecordLevelMeter(
                    reading: record.systemAudioLevel,
                    ballistics: record.systemAudioMeterBallistics,
                    stereo: true,
                    label: "Mac audio",
                    onClearClip: record.clearSystemAudioClipLatch
                )
                .frame(maxWidth: 260)
            }
            Text(sourcesText)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
            if let minutes = record.minutesLeftText {
                Text(minutes).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            }
            if let warning = record.diskWarning {
                Label(warning, systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.yellow)
                    .font(LuttyTheme.secondaryFont)
            }
            ForEach(record.faults) { fault in
                Label(fault.message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .font(LuttyTheme.secondaryFont)
            }
            if record.cueCount > 0 {
                let detail = record.lastCueFeedback.map { " · Last: \($0)" } ?? ""
                Text("\(record.cueCount) \(record.cueCount == 1 ? "cue" : "cues")\(detail)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            } else if !record.marks.isEmpty {
                Text("\(record.marks.count) \(record.marks.count == 1 ? "mark" : "marks")")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private var sourcesText: String {
        var parts: [String] = []
        if let camera = record.selectedCamera { parts.append("Camera: \(camera.name)") }
        if let microphone = record.selectedMicrophone { parts.append("Microphone: \(microphone.name)") }
        if record.screen != .none { parts.append(record.systemAudio ? "Screen with system audio" : "Screen") }
        return parts.joined(separator: " · ")
    }
}

/// Composite and Stream until plans 80 and 83 arrive. After a take, says where it is saved.
private struct RecordComingSoon: View {
    let symbol: String
    let title: String
    let message: String
    let take: RecordTakeSummary?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text(title).font(LuttyTheme.titleFont).accessibilityAddTraits(.isHeader)
            Text(message)
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
                .frame(maxWidth: 440)
            if let take {
                Text("Your latest recording, \(take.title) of “\(take.name)”, is saved in its session folder. It "
                     + "will open here already in sync.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: 440)
            }
        }
        .multilineTextAlignment(.center)
        .padding(22)
        .accessibilityElement(children: .combine)
    }
}

/// Honest audio level meter (UX-291, UX-290):
/// - Fast attack, ~300 ms release ballistics
/// - 1.5 s peak-hold tick
/// - Clickable red clip latch with `"Clipped at M:SS — lower the input level."` tooltip
/// - Splits into two L/R bars when `stereo == true`.
struct RecordLevelMeter: View {
    let reading: RecordAudioMeterReading?
    var ballistics: RecordAudioMeterBallistics? = nil
    var stereo: Bool = false
    var label: String? = nil
    var onClearClip: (() -> Void)? = nil

    private static let floor: Float = RecordAudioMeterBallistics.displayFloorDBFS

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let label {
                HStack(spacing: 6) {
                    Text(label)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 0)
                    if isClipped {
                        Text("CLIP")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.red)
                    }
                }
            }
            HStack(spacing: 5) {
                if stereo {
                    VStack(spacing: 2) {
                        channelBarRow(prefix: "L", rms: leftRMS, peak: leftPeak, clipping: isClipped)
                        channelBarRow(prefix: "R", rms: rightRMS, peak: rightPeak, clipping: isClipped)
                    }
                } else {
                    barTrack(rms: primaryRMS, peak: primaryPeak, clipping: isClipped)
                        .frame(height: 8)
                }

                // Clickable red clip latch (UX-291)
                Button {
                    onClearClip?()
                } label: {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(isClipped ? Color.red : LuttyTheme.inspector)
                        .frame(width: 10, height: stereo ? 14 : 8)
                        .overlay {
                            RoundedRectangle(cornerRadius: 2.5)
                                .strokeBorder(isClipped ? Color.red.opacity(0.9) : LuttyTheme.divider, lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .disabled(!isClipped || onClearClip == nil)
                .help(clipTooltip)
                .accessibilityLabel(isClipped ? "Clear clip indicator" : "Clip indicator")
                .accessibilityValue(isClipped ? clipTooltip : "Clean")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label ?? "Microphone level")
        .accessibilityValue(accessibilityValue)
    }

    private func channelBarRow(prefix: String, rms: Double, peak: Double, clipping: Bool) -> some View {
        HStack(spacing: 4) {
            Text(prefix)
                .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 9, alignment: .leading)
            barTrack(rms: rms, peak: peak, clipping: clipping)
                .frame(height: 6)
        }
    }

    private func barTrack(rms: Double, peak: Double, clipping: Bool) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(LuttyTheme.inspector)
                Capsule()
                    .fill(clipping ? Color.red : (rms > 0.85 ? Color.yellow : Color.green))
                    .frame(width: width * CGFloat(min(1, max(0, rms))))
                Rectangle()
                    .fill(LuttyTheme.primary)
                    .frame(width: 2)
                    .offset(x: max(0, min(width - 2, width * CGFloat(min(1, max(0, peak))) - 2)))
                    .opacity(peak > 0.01 ? 1 : 0)
            }
        }
        .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
        .animation(.linear(duration: 0.05), value: rms)
    }

    private var isClipped: Bool {
        (ballistics?.isClipped ?? false) || (reading?.isClipping ?? false)
    }

    private var clipTooltip: String {
        if let ballistics {
            return ballistics.clipTooltipText
        }
        return isClipped ? "Clipped — lower the input level." : "No clipping detected."
    }

    private var primaryRMS: Double {
        ballistics?.primary.displayRMSFraction ?? Self.fraction(reading?.rmsDBFS)
    }

    private var primaryPeak: Double {
        ballistics?.primary.peakHoldFraction ?? Self.fraction(reading?.peakDBFS)
    }

    private var leftRMS: Double {
        ballistics?.left.displayRMSFraction ?? Self.fraction(reading?.leftRMSDBFS ?? reading?.rmsDBFS)
    }

    private var leftPeak: Double {
        ballistics?.left.peakHoldFraction ?? Self.fraction(reading?.leftPeakDBFS ?? reading?.peakDBFS)
    }

    private var rightRMS: Double {
        ballistics?.right.displayRMSFraction ?? Self.fraction(reading?.rightRMSDBFS ?? reading?.rmsDBFS)
    }

    private var rightPeak: Double {
        ballistics?.right.peakHoldFraction ?? Self.fraction(reading?.rightPeakDBFS ?? reading?.peakDBFS)
    }

    private static func fraction(_ dbfs: Float?) -> Double {
        RecordAudioMeterBallistics.fraction(forDBFS: dbfs, floorDBFS: floor)
    }

    private var accessibilityValue: String {
        guard let reading, reading.peakDBFS > Self.floor else { return "Silent" }
        return "\(Int(reading.rmsDBFS.rounded())) decibels" + (isClipped ? ", clipping" : "")
    }
}
