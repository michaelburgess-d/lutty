import AppKit
import LuttyCore
import LuttyDesignSystem
import SwiftUI

// Picking a colour in the picture, for the colours that are changed by themselves in Adjustments › Colour.

/// Where the picked colour goes. It belongs to one file, so it ends by itself when another is opened.
struct ColourPick: Equatable {
    var asset: URL
    /// The local mask it is for. Nil is the whole picture.
    var layerID: UUID?
    /// The colour that a click picks again. Nil adds one.
    var changeID: UUID?
}

extension Workspace {
    /// The picture takes clicks for a colour.
    var colourPickOverlayActive: Bool {
        guard let pick = colourPick, page == .looks, pick.asset == selection, sourceSize.width > 0, sourceSize.height > 0,
              pick.layerID == stylesDrilledMaskID, depthSession.depthMaskPickLayerID == nil,
              !smartMaskSession.clickMaskEditing else { return false }
        return showsPictureAsEdited
    }

    private var showsPictureAsEdited: Bool {
        page == .looks && compareMode == nil && matchReferenceSession == nil && exportPreviewPlan == nil
            && !cropEditing && !retouchEditing && !brushEditing
    }

    func pickColour(for layerID: UUID?, replacing changeID: UUID? = nil) {
        guard let asset = selection else { return }
        if compareMode != nil { compareMode = nil }
        if isComparingMatchReference { endMatchReferenceComparison() }
        if styleBrush.enabled { styleBrush.enabled = false }
        if smartMaskSession.clickMaskEditing { setClickMaskEditing(false) }
        if isEditingTextOnCanvas { isEditingTextOnCanvas = false }
        TextInlineEditFocusBus.shared.clear()
        if let editor = previewWindow?.firstResponder as? TextCanvasEditor { editor.finish() }
        endPickingDepthMask()
        colourArea = nil
        colourPick = ColourPick(asset: asset, layerID: layerID, changeID: changeID)
        luttyAnnounce("Click a colour in the picture, or drag across it.")
    }

    func endPickingColour() {
        guard colourPick != nil else { return }
        colourPickTask?.cancel()
        colourPickTask = nil
        colourPick = nil
    }

    /// Takes the colour in `area`, a part of the source from 0 to 1 with its origin at the top left.
    func pickColour(in area: ColourSampleArea) {
        guard let pick = colourPick, colourPickOverlayActive else { return }
        if isVideo && showingTimelineGap {
            let message = ColourSampleError.outsidePicture.message
            reportWorkflowStatus(message)
            luttyAnnounce(message)
            return
        }
        colourPickTask?.cancel()
        let engine = previewEngine, grade = grade, time: Double? = isVideo ? playhead : nil
        colourPickTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try await engine.sampleColour(source: pick.asset, grade: grade, forLayer: pick.layerID, editedTime: time, area: area)
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, colourPick == pick, colourPickOverlayActive else { return }
            switch result {
            case .success(.success(let sample)):
                succeeded(doing: "pick the colour")
                take(sample, for: pick)
            case .success(.failure(let reason)):
                reportWorkflowStatus(reason.message)
                luttyAnnounce(reason.message)
            case .failure(let error):
                report(error, doing: "pick the colour", unaffected: "The picture is unchanged.")
            }
        }
    }

    private func take(_ sample: ColourSample, for pick: ColourPick) {
        var taken = pick.changeID
        changeColours(in: pick.layerID, "Pick Colour") { colours in
            if let index = colours.firstIndex(where: { $0.id == pick.changeID }) {
                colours[index].sample = sample
            } else if colours.count < ColourChange.maxCount {
                let new = ColourChange(sample: sample)
                colours.append(new)
                taken = new.id
            }
        }
        // Another click picks it again, rather than adding one for every try.
        colourPick?.changeID = taken
        selectedColour = taken
        luttyAnnounce("Picked \(sample.colourName.lowercased())")
    }

    func changeColours(in layerID: UUID?, _ label: String, _ change: (inout [ColourChange]) -> Void) {
        if let layerID {
            updateStyleLayer(layerID, label) { layer in
                var adjustments = layer.adjustments ?? PictureAdjustments()
                change(&adjustments.colours)
                layer.adjustments = adjustments
            }
        } else {
            var next = grade
            change(&next.picture.colours)
            if next.picture != grade.picture { edit(label, scope: .styles, grade: next) }
        }
    }

    /// The part of the picture that the colour being looked at changes, for the viewer.
    var viewerColourHighlight: ColourHighlightOverlay? {
        guard let area = heldColourArea ?? colourArea, area.asset == selection, area.layerID == stylesDrilledMaskID,
              showsPictureAsEdited else { return nil }
        let picture = area.layerID.map { id in grade.styleLayers.first { $0.id == id }?.adjustments } ?? grade.picture
        return picture?.colours.first { $0.id == area.changeID }.map { ColourHighlightOverlay(change: $0, layerID: area.layerID) }
    }
}

/// Takes a click or a dragged patch on the picture while a colour is picked.
struct ColourPickOverlay: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.displayScale) private var displayScale
    @GestureState private var patch: CGRect?

    var body: some View {
        if workspace.colourPickOverlayActive {
            GeometryReader { proxy in
                let mapping = workspace.smartMaskTransformStack(in: proxy.size, displayScale: displayScale)
                Canvas { canvas, _ in
                    guard let patch, !Self.isClick(patch) else { return }
                    canvas.stroke(Path(patch), with: .color(.black.opacity(0.75)), lineWidth: 3)
                    canvas.stroke(Path(patch), with: .color(.white), lineWidth: 1.5)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active = phase { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
                }
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($patch) { value, patch, _ in patch = Self.rectangle(value) }
                    .onEnded { value in
                        guard let mapping, let area = Self.area(Self.rectangle(value), mapping: mapping) else { return }
                        workspace.pickColour(in: area)
                    })
                // Native, not the shared tooltip: it covers the whole picture, where a floating bubble would hide it.
                .help("Click the colour to change, or drag across it. Esc finishes.")
                .accessibilityLabel("Colour picker")
                .accessibilityHint("Click the colour to change, or drag across it.")
                .accessibilityIdentifier("lutty.styles.colourPicker")
            }
            .onDisappear { NSCursor.arrow.set() }
        }
    }

    private static func rectangle(_ value: DragGesture.Value) -> CGRect {
        CGRect(x: min(value.startLocation.x, value.location.x), y: min(value.startLocation.y, value.location.y),
               width: abs(value.translation.width), height: abs(value.translation.height))
    }

    private static func isClick(_ patch: CGRect) -> Bool { hypot(patch.width, patch.height) < 6 }

    /// The same patch on the source, cut to the picture frame. Turned or moved pictures give the box around the overlap.
    private static func area(_ patch: CGRect, mapping: Workspace.SmartMaskViewportMapping) -> ColourSampleArea? {
        if isClick(patch) {
            return DepthFocusOverlay.viewportToSourcePoint(CGPoint(x: patch.midX, y: patch.midY), mapping: mapping)
                .map(ColourSampleArea.point)
        }
        guard let fit = mapping.stack.viewportFit, fit.frame.width > 0, fit.frame.height > 0 else { return nil }
        let pictureFrame = CGRect(
            x: fit.frame.minX / mapping.scaleX,
            y: (fit.viewSize.height - fit.frame.maxY) / mapping.scaleY,
            width: fit.frame.width / mapping.scaleX,
            height: fit.frame.height / mapping.scaleY
        )
        let minX = max(pictureFrame.minX, patch.minX)
        let maxX = min(pictureFrame.maxX, patch.maxX)
        let minY = max(pictureFrame.minY, patch.minY)
        let maxY = min(pictureFrame.maxY, patch.maxY)
        guard minX <= maxX, minY <= maxY else { return nil }
        let visible = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

        let rawCorners = [
            CGPoint(x: visible.minX, y: visible.minY),
            CGPoint(x: visible.maxX, y: visible.minY),
            CGPoint(x: visible.minX, y: visible.maxY),
            CGPoint(x: visible.maxX, y: visible.maxY),
        ]
        var mapped = rawCorners.compactMap { DepthFocusOverlay.viewportToSourcePoint($0, mapping: mapping) }
        if mapped.count < 4 {
            let stepsX = visible.width > 0 ? 8 : 0
            let stepsY = visible.height > 0 ? 8 : 0
            for iy in 0...stepsY {
                let y = stepsY == 0 ? visible.minY : visible.minY + (CGFloat(iy) / CGFloat(stepsY)) * visible.height
                for ix in 0...stepsX {
                    let x = stepsX == 0 ? visible.minX : visible.minX + (CGFloat(ix) / CGFloat(stepsX)) * visible.width
                    if let point = DepthFocusOverlay.viewportToSourcePoint(CGPoint(x: x, y: y), mapping: mapping) {
                        mapped.append(point)
                    }
                }
            }
        }
        guard let left = mapped.map(\.x).min(), let right = mapped.map(\.x).max(),
              let top = mapped.map(\.y).min(), let bottom = mapped.map(\.y).max() else { return nil }
        return .patch(CGRect(x: left, y: top, width: right - left, height: bottom - top))
    }
}
