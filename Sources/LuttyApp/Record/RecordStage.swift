import AVFoundation
import LuttyCore
import SwiftUI
import LuttyRecord
import LuttyComposite

/// The Record tab's left-hand column (plan 82): the active subtab's stage (Capture or Stream, chosen in the
/// inspector masthead). For Capture that is the chosen layout with the live camera in its slot while setting up,
/// the countdown, the recording's status while recording, and the take's player afterwards. Every control is in the inspector.
struct RecordStage: View {
    let workspace: Workspace
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        Group {
            switch record.section {
            case .capture:
                if record.phase == .review, let review = record.review {
                    RecordReviewStage(record: record, review: review)
                        .overlay(alignment: .topTrailing) { onAirIndicator }
                } else if record.phase == .recording || record.phase == .finalising {
                    RecordingStatusStage(record: record)
                        .overlay(alignment: .topTrailing) { onAirIndicator }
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

    /// These stages have no top strip, and they show the recording themselves.
    private var onAirIndicator: some View {
        LiveIndicators(workspace: workspace, showsRecording: false, margin: 12)
    }
}

/// Setting up: edge-to-edge preview top strip (template picker, Studio toggle / full Studio tools, Pause Preview),
/// then the clean borderless layout canvas and bottom guidance note.
private struct RecordSetupStage: View {
    let workspace: Workspace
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
                            .background(LuttyTheme.inspector.opacity(0.9), in: RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius))
                    }
                }
            if !record.hasCompletedTake || !record.hasAnySource {
                hint
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .sheet(isPresented: $studioPrompt.showingSaveSheet) {
            LuttySheet(
                title: "Save Layout As",
                primaryTitle: "Save",
                primaryDisabled: studioPrompt.draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                width: 320,
                onCancel: { studioPrompt.showingSaveSheet = false },
                onPrimary: commitSaveLayout
            ) {
                TextField("Layout name", text: $studioPrompt.draftName)
                    .onSubmit { commitSaveLayout() }
            }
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
            .accessibilityLabel("Layout")
            .accessibilityValue(record.layoutName)
            .optionTooltip("Layout", detail: "Choose where each source goes in the picture.")
            .luttyDisabled(reason: record.setupLockedReason)

            PreviewTopStripDivider()

            PreviewTopStripButton("Studio", systemImage: "slider.horizontal.below.rectangle") {
                record.enterLayoutStudio()
            }
            .fixedSize()
            .optionTooltip("Layout Studio", detail: "Move the sources, add words and pictures over them, and save your own layouts.")
            .luttyDisabled(reason: record.setupLockedReason)

            if record.phase == .idle, let selectedID = record.selectedStudioPartID {
                let studio = record.captureStudioAdapter()
                PreviewTopStripDivider()
                Text(studio.partName(for: selectedID))
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)

                PreviewTopStripButton(
                    systemImage: studio.isLocked(selectedID) ? "lock.fill" : "lock.open",
                    isSelected: studio.isLocked(selectedID),
                    accessibilityLabel: studio.isLocked(selectedID) ? "Unlock selected part" : "Lock selected part"
                ) {
                    studio.toggleLock(selectedID)
                }
                .fixedSize()
                .optionTooltip(studio.isLocked(selectedID) ? "Unlock" : "Lock",
                               detail: studio.isLocked(selectedID) ? "Let the selected part move again." : "Keep the selected part where it is.")
            }
        } trailing: {
            if record.phase == .idle && (record.canUndoLayout || record.canRedoLayout) {
                PreviewTopStripButton(
                    systemImage: "arrow.uturn.backward",
                    accessibilityLabel: record.undoLayoutTitle ?? "Undo Layout Change",
                    action: record.undoLayout
                )
                .fixedSize()
                .disabled(!record.canUndoLayout)
                .optionTooltip("Undo", detail: record.undoLayoutTitle ?? "Take back the last layout change.")

                PreviewTopStripButton(
                    systemImage: "arrow.uturn.forward",
                    accessibilityLabel: record.redoLayoutTitle ?? "Redo Layout Change",
                    action: record.redoLayout
                )
                .fixedSize()
                .disabled(!record.canRedoLayout)
                .optionTooltip("Redo", detail: record.redoLayoutTitle ?? "Put back the layout change you undid.")

                PreviewTopStripDivider()
            }

            if record.phase == .idle {
                PreviewTopStripButton(
                    record.previewPaused ? "Resume" : "Pause",
                    systemImage: record.previewPaused ? "play.fill" : "pause.fill",
                    isSelected: record.previewPaused,
                    action: record.togglePreviewPaused
                )
                .fixedSize()
                .optionTooltip(record.previewPaused ? "Resume Preview" : "Pause Preview",
                               detail: record.previewPaused
                                   ? "Show the camera, microphone and screen again."
                                   : "Stop showing the camera, microphone and screen. Your choices stay.")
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
                    Image(systemName: "pause.circle.fill").foregroundStyle(LuttyTheme.warning)
                    Text("Live preview paused")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                    Button("Resume") { record.setPreviewPaused(false) }
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(LuttyTheme.inspector.opacity(0.92), in: Capsule())
                .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
            } else if record.previewSuspendedByOcclusion {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash").foregroundStyle(LuttyTheme.warning)
                    Text("Window covered — live preview paused until visible")
                        .font(LuttyTheme.secondaryFont)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(LuttyTheme.inspector.opacity(0.92), in: Capsule())
                .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
                .allowsHitTesting(false)
            }
        }
    }

    private func countdown(_ count: Int) -> some View {
        VStack(spacing: 8) {
            Text("Starting…")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
            Text("\(count)")
                .font(LuttyTheme.countdownFont)
                .foregroundStyle(LuttyTheme.primary)
            if let notice = record.liveState.mutedRecordingNotice {
                LuttyBanner(severity: .warning, message: notice, systemImage: "mic.slash.fill",
                            actionTitle: "Unmute", action: { record.setMicrophoneMuted(false) },
                            dismissal: .whileTrue("Clears when the microphone is on."))
                    .frame(maxWidth: 380)
            }
            Button("Cancel", action: record.cancelCountdown)
                .buttonStyle(LuttyButtonStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityHint("Stops the countdown without recording.")
        }
        .padding(24)
        .background(LuttyTheme.inspector.opacity(0.88), in: RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Starting, recording starts in \(count)")
    }

    @ViewBuilder private var hint: some View {
        let keys = LuttySettings.shared.shortcuts.bindings(for: .startRecording).first?.display
        Text(record.hasAnySource
             ? "\(record.layoutName) layout · Records synced files separately for Composite · Press Record\(keys.map { " (\($0))" } ?? "") to start."
             : "Choose a camera, microphone or screen in Sources. Any of them can be None.")
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .multilineTextAlignment(.center)
    }
}

/// The chosen layout's slots and custom overlay parts on a 16:9 canvas with live camera + live `SCStream`
/// screen previews, alpha-cutout visual borders, and the interactive `RecordLayoutEditorCanvas` overlay.
struct RecordLayoutPreview: View {
    let workspace: Workspace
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
            let fitted = CGSize.aspectFit(aspectRatio: 16.0 / 9.0, in: geometry.size)
            let size = CGSize(width: max(1, fitted.width), height: max(1, fitted.height))
            let stageItems = record.stageLayers(in: size)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.black)

                ForEach(stageItems) { item in
                    switch item {
                    case let .slot(slot):
                        // While idle, `RecordLayoutEditorCanvas` owns pointer events across the stage; never render
                        // clickable-looking inline buttons inside the non-interactive layer stack.
                        slotView(slot, canvasSize: size, suppressInlineQuickAction: record.phase == .idle)
                            .frame(width: max(1, slot.rect.width), height: max(1, slot.rect.height))
                            .offset(x: slot.rect.minX, y: slot.rect.minY)
                    case let .part(part, rect):
                        overlayPartView(part, rect: rect, canvasSize: size)
                            .frame(width: max(1, rect.width), height: max(1, rect.height))
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
                .allowsHitTesting(record.phase != .idle)

                if record.phase == .idle {
                    RecordLayoutEditorCanvas(
                        studio: record.captureStudioAdapter(),
                        canvasSize: size,
                        onInspectPart: { partID in
                            record.selectedStudioPartID = partID
                            record.enterLayoutStudio()
                            record.revealAndHighlightSection("record.styles")
                            workspace.showLayoutRegion(.inspector)
                        }
                    )

                    ForEach(stageItems) { item in
                        if case let .slot(slot) = item,
                           record.selectedStudioPartID != slot.id,
                           let quickAction = slotQuickAction(for: slot),
                           canShowFloatingQuickAction(for: slot, in: stageItems) {
                            floatingQuickActionOverlay(quickAction, in: slot.rect)
                        }
                    }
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

    @ViewBuilder
    private func slotView(
        _ slot: RecordLayoutSlot,
        canvasSize: CGSize,
        suppressInlineQuickAction: Bool
    ) -> some View {
        let minCanvasDim = min(canvasSize.width, canvasSize.height)
        let resolvedShadow: CompositeSlotShadow? = slot.shadow ?? (
            slot.hasShadow ? CompositeSlotShadow(opacity: 0.35, blurFraction: 0.015, offsetYFraction: 0.008) : nil
        )
        let slotSize = CGSize(width: max(1, slot.rect.width), height: max(1, slot.rect.height))

        ZStack {
            // Clipped slot content + optional backdrop
            ZStack {
                backdropLayer(slot.backdropStyle)
                slotInnerContent(slot, suppressInlineQuickAction: suppressInlineQuickAction)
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

            // Filled-slot source caption shown only while Studio is open so idle preview stays calm.
            if record.phase == .idle, record.isLayoutStudioOpen, slot.filled, let caption = filledSlotCaption(for: slot) {
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Text(caption)
                            .font(LuttyTheme.captionFont.weight(.medium))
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

    private struct SlotQuickAction {
        let symbol: String
        let title: String
        let subtitle: String?
        let color: Color
        let isEmphasized: Bool
        let accessibilityID: String?
        let action: () -> Void
    }

    private func isStartingOrCountdownPhase() -> Bool {
        switch record.phase {
        case .countdown, .starting: true
        default: false
        }
    }

    private func slotQuickAction(for slot: RecordLayoutSlot) -> SlotQuickAction? {
        let showsCamera = slot.isCamera && record.cameraID != nil
        let showsScreen = slot.isScreen && record.screen != .none
        let isStartingOrCountdown = isStartingOrCountdownPhase()

        if showsCamera {
            guard !isStartingOrCountdown,
                  !record.previewPaused,
                  !record.previewSuspendedByOcclusion,
                  record.permission(.camera) != .authorized else {
                return nil
            }
            let status = record.permission(.camera)
            return SlotQuickAction(
                symbol: "video.slash",
                title: status == .notDetermined ? "Allow Camera…" : "Open Settings",
                subtitle: status == .notDetermined ? "Camera not yet allowed" : "Camera permission \(status.displayTitle.lowercased())",
                color: LuttyTheme.warning,
                isEmphasized: true,
                accessibilityID: nil
            ) {
                if status == .notDetermined {
                    record.requestPermission(.camera)
                } else {
                    record.openPrivacySettings(.camera)
                }
            }
        }

        if showsScreen {
            if isStartingOrCountdown && record.frozenScreenFrame != nil {
                return nil
            }
            let needsScreenPermission = record.screen != .picker && record.permission(.screen) != .authorized
            let missingPickerFilter = record.screen == .picker && record.pickerScreenFilter == nil
            if needsScreenPermission {
                if record.screenPermissionRequested && record.canRelaunchAppBundle {
                    return SlotQuickAction(
                        symbol: "arrow.clockwise.circle",
                        title: "Restart Lutty to Apply",
                        subtitle: "Screen Recording requires a restart",
                        color: LuttyTheme.warning,
                        isEmphasized: true,
                        accessibilityID: nil
                    ) {
                        record.relaunchAppForPermissions()
                    }
                }
                let status = record.permission(.screen)
                return SlotQuickAction(
                    symbol: "lock.shield",
                    title: status == .notDetermined ? "Allow Screen Recording…" : "Open Settings",
                    subtitle: "Or use Choose Screen… in Sources",
                    color: LuttyTheme.warning,
                    isEmphasized: true,
                    accessibilityID: nil
                ) {
                    if status == .notDetermined {
                        record.requestPermission(.screen)
                    } else {
                        record.openPrivacySettings(.screen)
                    }
                }
            }
            if missingPickerFilter {
                return SlotQuickAction(
                    symbol: "display",
                    title: "Choose Screen…",
                    subtitle: nil,
                    color: LuttyTheme.primary,
                    isEmphasized: true,
                    accessibilityID: nil
                ) {
                    record.presentScreenPicker()
                }
            }
            return nil
        }

        if let mediaURL = slot.mediaURL,
           MediaFormats.isStill(mediaURL),
           RecordStudioAssetCache.overlayImage(path: mediaURL.path) != nil {
            return nil
        }

        guard !slot.filled, record.phase == .idle, slot.role != .card else { return nil }
        let actionLabel: String = switch slot.role {
        case .camera: "Choose Camera…"
        case .focus: "Choose Screen…"
        case .secondary: "Add Video or Picture…"
        case .background: "Add Background…"
        case .card: "Title Card"
        }
        return SlotQuickAction(
            symbol: slot.symbol,
            title: actionLabel,
            subtitle: nil,
            color: LuttyTheme.primary,
            isEmphasized: false,
            accessibilityID: "lutty.record.stage.slot.\(slot.role.rawValue)"
        ) {
            triggerEmptySlotAction(for: slot)
        }
    }

    private func canShowFloatingQuickAction(
        for slot: RecordLayoutSlot,
        in items: [RecordStageLayerItem]
    ) -> Bool {
        guard slot.rect.width >= 130, slot.rect.height >= 64 else { return false }
        guard let index = items.firstIndex(where: { $0.id == slot.id }) else { return false }
        let center = CGPoint(x: slot.rect.midX, y: slot.rect.midY)
        for higher in items[(index + 1)...] {
            let higherRect: CGRect = switch higher {
            case let .slot(other): other.rect
            case let .part(_, rect): rect
            }
            if higherRect.contains(center) {
                return false
            }
        }
        return true
    }

    @ViewBuilder
    private func floatingQuickActionOverlay(_ quickAction: SlotQuickAction, in rect: CGRect) -> some View {
        let button = Button(action: quickAction.action) {
            Text(quickAction.title)
                .font(LuttyTheme.secondaryFont.weight(quickAction.isEmphasized ? .semibold : .medium))
                .foregroundStyle(quickAction.isEmphasized ? quickAction.color : LuttyTheme.primary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    quickAction.isEmphasized ? quickAction.color.opacity(0.14) : LuttyTheme.raised,
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        quickAction.isEmphasized ? quickAction.color.opacity(0.45) : LuttyTheme.divider
                    )
                }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(quickAction.title)

        VStack(spacing: 5) {
            Image(systemName: quickAction.symbol)
                .font(LuttyTheme.sectionFont)
                .foregroundStyle(quickAction.isEmphasized ? quickAction.color : LuttyTheme.secondary)
                .allowsHitTesting(false)
            if let accessibilityID = quickAction.accessibilityID {
                button.accessibilityIdentifier(accessibilityID)
            } else {
                button
            }
            if let subtitle = quickAction.subtitle {
                Text(subtitle)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: max(80, rect.width - 24))
                    .allowsHitTesting(false)
            }
        }
        .position(x: rect.midX, y: rect.midY)
    }

    @ViewBuilder
    private func slotInnerContent(
        _ slot: RecordLayoutSlot,
        suppressInlineQuickAction: Bool
    ) -> some View {
        let showsCamera = slot.isCamera && record.cameraID != nil
        let showsScreen = slot.isScreen && record.screen != .none
        let isStartingOrCountdown = isStartingOrCountdownPhase()

        if showsCamera {
            if isStartingOrCountdown, let frozen = record.frozenCameraFrame {
                Image(nsImage: frozen)
                    .resizable()
                    .aspectRatio(contentMode: slot.fit == .fill ? .fill : .fit)
                    .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
            } else if record.previewPaused {
                stateBadge(symbol: "pause.circle", title: "Camera Paused", color: LuttyTheme.warning)
            } else if record.previewSuspendedByOcclusion {
                stateBadge(symbol: "eye.slash", title: "The window is covered or minimised", color: LuttyTheme.warning)
            } else if record.permission(.camera) != .authorized {
                if suppressInlineQuickAction {
                    Rectangle().fill(LuttyTheme.inspector)
                } else {
                    let status = record.permission(.camera)
                    actionBadge(
                        symbol: "video.slash",
                        title: status == .notDetermined ? "Allow Camera…" : "Open Settings",
                        subtitle: status == .notDetermined ? "Camera not yet allowed" : "Camera permission \(status.displayTitle.lowercased())",
                        color: LuttyTheme.warning
                    ) {
                        if status == .notDetermined {
                            record.requestPermission(.camera)
                        } else {
                            record.openPrivacySettings(.camera)
                        }
                    }
                }
            } else if let failure = cameraPreview.failure {
                stateBadge(symbol: "video.slash", title: failure, color: LuttyTheme.warning)
            } else if cameraPreview.deviceID != nil {
                RecordCameraPreviewView(session: cameraPreview.session, fit: slot.fit)
                    .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
                    .allowsHitTesting(record.phase != .idle)
            } else {
                stateBadge(symbol: "video", title: "Starting Camera…", color: LuttyTheme.secondary)
            }
        } else if showsScreen {
            screenSlotContent(
                slot,
                isStartingOrCountdown: isStartingOrCountdown,
                suppressInlineQuickAction: suppressInlineQuickAction
            )
        } else if let mediaURL = slot.mediaURL,
                  MediaFormats.isStill(mediaURL),
                  let image = RecordStudioAssetCache.overlayImage(path: mediaURL.path) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: slot.fit == .fill ? .fill : .fit)
                .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
                .allowsHitTesting(record.phase != .idle)
        } else if !slot.filled && record.phase == .idle {
            if suppressInlineQuickAction {
                ZStack {
                    Rectangle().fill(LuttyTheme.inspector)
                    if slot.rect.width < 130 || slot.rect.height < 64 {
                        VStack(spacing: 3) {
                            Image(systemName: slot.symbol)
                                .font(LuttyTheme.secondaryFont)
                            if slot.rect.height >= 40 {
                                Text(slot.title)
                                    .font(LuttyTheme.captionFont)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        .foregroundStyle(LuttyTheme.secondary)
                        .padding(4)
                    }
                }
            } else {
                emptySlotActionView(slot)
            }
        } else {
            Rectangle().fill(slot.filled ? LuttyTheme.raised : LuttyTheme.inspector)
            VStack(spacing: 4) {
                Image(systemName: slot.symbol).font(LuttyTheme.sectionFont)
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
                    Image(systemName: slot.symbol).font(LuttyTheme.sectionFont)
                    Text(slot.title).font(LuttyTheme.secondaryFont)
                }
                .foregroundStyle(LuttyTheme.secondary)
            } else {
                Button {
                    triggerEmptySlotAction(for: slot)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: slot.symbol)
                            .font(LuttyTheme.sectionFont)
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
                record.chooseDevice(firstCam.id, for: .camera)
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
    private func screenSlotContent(
        _ slot: RecordLayoutSlot,
        isStartingOrCountdown: Bool,
        suppressInlineQuickAction: Bool
    ) -> some View {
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
                    .allowsHitTesting(record.phase != .idle)
            } else {
                Rectangle().fill(LuttyTheme.inspector)
            }

            if isStartingOrCountdown && record.frozenScreenFrame != nil {
                EmptyView()
            } else if needsScreenPermission {
                if suppressInlineQuickAction {
                    EmptyView()
                } else if record.screenPermissionRequested && record.canRelaunchAppBundle {
                    actionBadge(
                        symbol: "arrow.clockwise.circle",
                        title: "Restart Lutty to Apply",
                        subtitle: "Screen Recording requires a restart",
                        color: LuttyTheme.warning
                    ) {
                        record.relaunchAppForPermissions()
                    }
                } else {
                    let status = record.permission(.screen)
                    actionBadge(
                        symbol: "lock.shield",
                        title: status == .notDetermined ? "Allow Screen Recording…" : "Open Settings",
                        subtitle: "Or use Choose Screen… in Sources",
                        color: LuttyTheme.warning
                    ) {
                        if status == .notDetermined {
                            record.requestPermission(.screen)
                        } else {
                            record.openPrivacySettings(.screen)
                        }
                    }
                }
            } else if missingPickerFilter {
                if suppressInlineQuickAction {
                    EmptyView()
                } else {
                    actionBadge(
                        symbol: "display",
                        title: "Choose Screen…",
                        subtitle: nil,
                        color: LuttyTheme.primary
                    ) {
                        record.presentScreenPicker()
                    }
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
                    .background(LuttyTheme.inspector.opacity(0.85), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
                case .paused:
                    stateBadge(symbol: "pause.circle", title: "Screen Preview Paused", color: LuttyTheme.warning)
                case .occluded:
                    stateBadge(symbol: "eye.slash", title: "The window is covered or minimised", color: LuttyTheme.warning)
                case let .failed(message):
                    stateBadge(symbol: "display.trianglebadge.exclamationmark", title: message, color: LuttyTheme.warning)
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
                Image(systemName: symbol).font(LuttyTheme.sectionFont)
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
                        .font(LuttyTheme.sectionFont)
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
                    Image(systemName: "record.circle.fill").foregroundStyle(LuttyTheme.live).accessibilityHidden(true)
                    Text("Recording").font(LuttyTheme.sectionFont)
                }
            }
            RecordElapsedReadout(meters: record.meters)
            if record.microphoneID != nil {
                RecordMicLevelMeterLeaf(
                    meters: record.meters,
                    stereo: record.microphoneUsesStereoMeter,
                    onClearClip: record.clearMicClipLatch
                )
                .frame(maxWidth: 260)
            }
            if record.systemAudio && record.screen != .none {
                RecordSystemAudioLevelMeterLeaf(
                    meters: record.meters,
                    onClearClip: record.clearSystemAudioClipLatch
                )
                .frame(maxWidth: 260)
            }
            Text(sourcesText)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
            RecordMinutesLeftReadout(record: record, meters: record.meters)
            RecordNoticeList(notices: record.notices(in: .capture))
                .frame(maxWidth: 480)
            // Problems already answered with Keep Recording stay listed, so the take's state is never a surprise.
            ForEach(record.faults.filter { record.acknowledgedFaultIDs.contains($0.id) }) { fault in
                Label {
                    Text("\(LuttyTimeFormat.clock(fault.elapsed)): \(fault.message)")
                        .foregroundStyle(LuttyTheme.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LuttyTheme.warning)
                }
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

/// Isolated 1 Hz elapsed readout observing only `RecordMeterStore.elapsed`.
private struct RecordElapsedReadout: View {
    let meters: RecordMeterStore

    var body: some View {
        let text = RecordWorkspace.timeText(meters.elapsed)
        Text(text)
            .font(LuttyTheme.stageTimerFont)
            .accessibilityLabel("Elapsed")
            .accessibilityValue(text)
    }
}

/// Isolated 20 Hz microphone meter observing only `RecordMeterStore` mic properties.
private struct RecordMicLevelMeterLeaf: View {
    let meters: RecordMeterStore
    let stereo: Bool
    let onClearClip: () -> Void

    var body: some View {
        RecordLevelMeter(
            reading: meters.micLevel,
            ballistics: meters.micMeterBallistics,
            stereo: stereo,
            label: "Microphone",
            onClearClip: onClearClip
        )
    }
}

/// Isolated 20 Hz system audio meter observing only `RecordMeterStore` system audio properties.
private struct RecordSystemAudioLevelMeterLeaf: View {
    let meters: RecordMeterStore
    let onClearClip: () -> Void

    var body: some View {
        RecordLevelMeter(
            reading: meters.systemAudioLevel,
            ballistics: meters.systemAudioMeterBallistics,
            stereo: true,
            label: "Mac audio",
            onClearClip: onClearClip
        )
    }
}

/// Isolated disk-headroom text observing `RecordMeterStore` free-space and write-rate updates.
private struct RecordMinutesLeftReadout: View {
    let record: RecordWorkspace
    let meters: RecordMeterStore

    var body: some View {
        let _ = (meters.freeBytes, meters.observedBytesPerMinute)
        if let minutes = record.minutesLeftText {
            Text(minutes).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
        }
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
                            .font(LuttyTheme.microFont.weight(.bold))
                            .foregroundStyle(LuttyTheme.live)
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
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(isClipped ? LuttyTheme.live : LuttyTheme.inspector)
                        .frame(width: 10, height: stereo ? 14 : 8)
                        .overlay {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .strokeBorder(isClipped ? LuttyTheme.live.opacity(0.9) : LuttyTheme.divider, lineWidth: 1)
                        }
                        // The target is 24 pt; the mark and the row stay their own size.
                        .padding(8)
                        .frame(minWidth: 24, minHeight: 24)
                        .contentShape(Rectangle())
                        .padding(-8)
                }
                .buttonStyle(.plain)
                .disabled(!isClipped || onClearClip == nil)
                .optionTooltip(isClipped ? "Clear Clip Indicator" : "Clip Indicator", detail: clipTooltip)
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
                .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 10, alignment: .leading)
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
                    .fill(clipping ? LuttyTheme.live : (rms > 0.85 ? LuttyTheme.warning : LuttyTheme.success))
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
