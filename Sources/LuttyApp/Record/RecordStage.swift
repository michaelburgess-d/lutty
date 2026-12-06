import AVFoundation
import LuttyCore
import SwiftUI

/// The Record tab's left-hand column (plan 82): the Capture · Composite · Stream bar, then the subtab's stage. For
/// Capture that is the chosen layout with the live camera in its slot while setting up, the countdown, the
/// recording's status while recording, and the take's player afterwards. Every control is in the inspector.
struct RecordStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        VStack(spacing: 0) {
            RecordSubtabBar(record: record)
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            Group {
                switch record.section {
                case .capture:
                    if record.phase == .review, let review = record.review {
                        RecordReviewStage(record: record, review: review)
                    } else if record.phase == .recording || record.phase == .finalising {
                        RecordingStatusStage(record: record)
                    } else {
                        RecordSetupStage(record: record)
                    }
                case .composite:
                    CompositeStage(workspace: workspace, record: record, composite: record.composite)
                case .stream:
                    StreamStage(workspace: workspace, record: record, stream: record.stream)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LuttyTheme.canvas)
        .onAppear { record.setStageVisible(true) }
        .onDisappear { record.setStageVisible(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.record.stage")
    }
}

/// Capture · Composite · Stream. A red dot on Capture shows a recording running; a red dot on Stream shows On Air.
struct RecordSubtabBar: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(RecordSection.allCases) { section in
                let selected = record.section == section
                let active = (section == .capture && record.isRecording)
                    || (section == .stream && record.stream.isOnAir)
                let activeLabel = section == .stream ? ", on air" : ", recording"
                Button {
                    record.section = section
                } label: {
                    HStack(spacing: 6) {
                        Text(section.title)
                            .font(LuttyTheme.bodyFont.weight(selected ? .semibold : .regular))
                        if active {
                            Circle().fill(Color.red).frame(width: 7, height: 7).accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background { if selected { LuttyTheme.optionSurface(selected: true, cornerRadius: 6) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(section.title + (active ? activeLabel : ""))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("lutty.record.subtab.\(section.rawValue)")
                .optionTooltip(section.title, detail: section.detail, action: section.shortcut)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Record subtabs")
    }
}

/// Setting up: the compact Studio toolbar, interactive layout preview with live camera & screen feeds,
/// occlusion/pause status banner, and the countdown.
private struct RecordSetupStage: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        VStack(spacing: 10) {
            if record.phase == .idle {
                RecordLayoutStudioToolbar(
                    studio: record.captureStudioAdapter(),
                    previewPaused: record.previewPaused,
                    onTogglePreviewPaused: record.togglePreviewPaused
                )
            }
            RecordLayoutPreview(record: record)
                .overlay(alignment: .top) {
                    statusBanner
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
        }
        .padding(18)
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
        VStack(spacing: 10) {
            Text("\(count)")
                .font(.system(size: 96, weight: .bold).monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
            Button("Cancel", action: record.cancelCountdown)
                .keyboardShortcut(.cancelAction)
                .accessibilityHint("Stops the countdown without recording.")
        }
        .padding(24)
        .background(LuttyTheme.inspector.opacity(0.9), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording starts in \(count)")
    }

    @ViewBuilder private var hint: some View {
        let keys = LuttySettings.shared.shortcuts.bindings(for: .startRecording).first?.display
        Text(record.hasAnySource
             ? "\(record.layoutName) layout. Press Record\(keys.map { " (\($0))" } ?? "") to start after a "
                + "3-second countdown. Lutty’s own windows are left out of the screen recording."
             : "Choose a camera, microphone or screen in Sources. Any of them can be None.")
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The chosen layout's slots and custom overlay parts on a 16:9 canvas with live camera + live `SCStream`
/// screen previews, alpha-cutout visual borders, and the interactive `RecordLayoutEditorCanvas` overlay.
struct RecordLayoutPreview: View {
    @ObservedObject var record: RecordWorkspace
    @ObservedObject private var cameraPreview: RecordCameraPreview
    @ObservedObject private var screenPreview: RecordScreenPreview

    init(record: RecordWorkspace) {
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

                if record.phase == .idle {
                    RecordLayoutEditorCanvas(
                        studio: record.captureStudioAdapter(),
                        canvasSize: size
                    )
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(LuttyTheme.divider) }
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

            // Brief accent pulse when an attachment was just assigned to this slot from MediaSelector
            if record.highlightedDropSlotRole == slot.role {
                RecordSlotShape(shape: slot.shape)
                    .strokeBorder(LuttyTheme.accent, lineWidth: 2.5)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func slotInnerContent(_ slot: RecordLayoutSlot) -> some View {
        let showsCamera = slot.isCamera && record.cameraID != nil
        let showsScreen = slot.isScreen && record.screen != .none

        if showsCamera {
            if record.previewPaused {
                stateBadge(symbol: "pause.circle", title: "Camera Paused", color: .yellow)
            } else if record.previewSuspendedByOcclusion {
                stateBadge(symbol: "eye.slash", title: "Window Occluded", color: .yellow)
            } else if record.permission(.camera) != .authorized {
                stateBadge(symbol: "video.slash", title: "Camera Permission Needed", color: .yellow)
            } else if let failure = cameraPreview.failure {
                stateBadge(symbol: "video.slash", title: failure, color: .yellow)
            } else if cameraPreview.deviceID != nil {
                RecordCameraPreviewView(session: cameraPreview.session, fit: slot.fit)
                    .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
            } else {
                stateBadge(symbol: "video", title: "Starting Camera…", color: LuttyTheme.secondary)
            }
        } else if showsScreen {
            screenSlotContent(slot)
        } else if let mediaURL = slot.mediaURL,
                  MediaFormats.isStill(mediaURL),
                  let image = RecordStudioAssetCache.overlayImage(path: mediaURL.path) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: slot.fit == .fill ? .fill : .fit)
                .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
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
    private func screenSlotContent(_ slot: RecordLayoutSlot) -> some View {
        let needsScreenPermission = record.screen != .picker && record.permission(.screen) != .authorized
        let missingPickerFilter = record.screen == .picker && record.pickerScreenFilter == nil

        ZStack {
            if screenPreview.state == .running || screenPreview.state == .starting {
                RecordScreenPreviewView(preview: screenPreview, fit: slot.fit)
                    .scaleEffect(x: slot.isMirrored ? -1 : 1, y: 1)
            } else {
                Rectangle().fill(LuttyTheme.inspector)
            }

            if needsScreenPermission {
                stateBadge(
                    symbol: "lock.shield",
                    title: record.screenPermissionRequested
                        ? "Relaunch Lutty to Apply Screen Permission"
                        : "Screen Recording Permission Needed",
                    color: .yellow
                )
            } else if missingPickerFilter {
                stateBadge(symbol: "display", title: "Choose Screen…", color: LuttyTheme.secondary)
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
            if let level = record.micLevel {
                RecordLevelMeter(reading: level).frame(maxWidth: 260)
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

/// The microphone level: RMS as the bar, peak as a tick, red when clipping. VoiceOver reads the level in decibels.
struct RecordLevelMeter: View {
    let reading: RecordAudioMeterReading?
    private static let floor: Float = -60

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(LuttyTheme.inspector)
                Capsule()
                    .fill(clipping ? Color.red : (rms > 0.85 ? Color.yellow : Color.green))
                    .frame(width: width * CGFloat(rms))
                Rectangle()
                    .fill(LuttyTheme.primary)
                    .frame(width: 2)
                    .offset(x: max(0, width * CGFloat(peak) - 2))
                    .opacity(peak > 0 ? 1 : 0)
            }
        }
        .frame(height: 8)
        .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
        .animation(.linear(duration: 0.05), value: rms)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone level")
        .accessibilityValue(accessibilityValue)
    }

    private var clipping: Bool { reading?.isClipping ?? false }
    private var rms: Double { Self.fraction(reading?.rmsDBFS) }
    private var peak: Double { Self.fraction(reading?.peakDBFS) }

    private static func fraction(_ dbfs: Float?) -> Double {
        guard let dbfs, dbfs.isFinite else { return 0 }
        return Double(min(1, max(0, (dbfs - floor) / -floor)))
    }

    private var accessibilityValue: String {
        guard let reading, reading.peakDBFS > Self.floor else { return "Silent" }
        return "\(Int(reading.rmsDBFS.rounded())) decibels" + (clipping ? ", clipping" : "")
    }
}
