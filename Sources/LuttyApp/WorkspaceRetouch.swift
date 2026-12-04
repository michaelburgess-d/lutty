import AppKit
import CoreImage
import LuttyCore
import SwiftUI

/// The settings the next Retouch spot is made with. Size is shown as a diameter, a fraction of the long edge;
/// `RetouchSpot` stores the radius.
struct RetouchBrush: Equatable {
    static let diameterRange: ClosedRange<Double> =
        (RetouchSpot.radiusRange.lowerBound * 2)...(RetouchSpot.radiusRange.upperBound * 2)
    static let defaultDiameter = 0.02

    var mode = RetouchSpot.Mode.heal
    var diameter = RetouchBrush.defaultDiameter
    var feather = 0.4
    var opacity = 1.0

    var radius: Double { min(RetouchSpot.radiusRange.upperBound, max(RetouchSpot.radiusRange.lowerBound, diameter / 2)) }

    /// One `[` or `]` press, or one scroll step: about 15% larger or smaller, inside the range.
    func resized(by steps: Int) -> Double {
        let scaled = diameter * pow(1.15, Double(steps))
        return min(Self.diameterRange.upperBound, max(Self.diameterRange.lowerBound, scaled))
    }
}

/// Transient Retouch state that changes with every pointer move. It is kept off `Workspace` so hovering and
/// dragging redraw only the Retouch canvas, not every view that observes the workspace.
@MainActor
final class RetouchSession: ObservableObject {
    struct DonorDrag: Equatable {
        let spot: UUID
        /// The proposed donor centre, in source fractions from the lower left.
        var donor: CGPoint
    }

    /// A press on the Retouch canvas, from mouse-down to mouse-up.
    enum Press {
        /// Dragging the selected spot's source circle. `grab` is the pointer's offset from the donor centre.
        case donor(spot: UUID, grab: CGPoint)
        case spot(UUID)
        /// A press on the picture away from any spot: a click adds a spot, a drag pans a zoomed view.
        case empty
    }

    /// Ranked donor offsets for one spot geometry, for Next Source.
    struct Candidates {
        let center: CGPoint
        let radius: Double
        let mode: RetouchSpot.Mode
        let offsets: [CGPoint]
        let otherSpots: [RetouchSpot]
    }

    /// The pointer over the canvas, in view points from the top left.
    @Published var hover: CGPoint?
    @Published var donorDrag: DonorDrag?
    /// The centre of a click whose source search is still running.
    @Published var pendingCenter: CGPoint?
    @Published var searching = false
    /// Bumped when the viewer pans, which `Workspace.pan` does not publish.
    @Published var revision = 0
    /// True while a Retouch slider is held, so the drag commits once on release.
    @Published var sliderActive = false

    var press: Press?
    var pressStart: CGPoint?
    var pressLast: CGPoint?
    var pressMoved = false
    var backingScale: CGFloat = 2
    var scrollDistance = 0.0
    var searchTask: Task<Void, Never>?
    var searchRequest = 0
    var candidates: [UUID: Candidates] = [:]
    var queuedSpots: [(center: CGPoint, brush: RetouchBrush)] = []

    func cancelPress() {
        press = nil
        pressStart = nil
        pressLast = nil
        pressMoved = false
        if donorDrag != nil { donorDrag = nil }
    }

    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchRequest += 1
        queuedSpots.removeAll()
        if searching { searching = false }
        if pendingCenter != nil { pendingCenter = nil }
    }

    func reset() {
        cancelSearch()
        cancelPress()
        candidates = [:]
        if hover != nil { hover = nil }
        if sliderActive { sliderActive = false }
        scrollDistance = 0
    }
}

/// Picture › Retouch: circular heal and clone spots on stills.
@MainActor
extension Workspace {
    /// Whether the selected media can be retouched now: a decoded still on the Picture tab.
    var canRetouch: Bool {
        page == .picture && retouchUnavailableReason == nil
    }

    /// Why Retouch is unavailable, for the Picture panel, or nil when it can open.
    var retouchUnavailableReason: String? {
        guard let selection else { return "Select a photo to remove spots." }
        if isVideo || !GradeEngine.isStill(selection) { return "Spot removal works on photos. Video spots come later." }
        if sourceSize == .zero || stillImage == nil { return "Waiting for the photo to load." }
        return nil
    }

    var selectedRetouchSpotValue: RetouchSpot? {
        guard let id = selectedRetouchSpot else { return nil }
        return grade.retouch.first { $0.id == id }
    }

    func beginRetouch() {
        guard !retouchEditing, canRetouch else { return }
        // Retouch and crop editing share the viewer. Settle the crop draft the way leaving Picture does.
        if cropEditing { finishCrop() }
        retouchSession.reset()
        selectedRetouchSpot = nil
        retouchEditing = true
        reportRetouch(grade.retouch.isEmpty ? "Retouch: click a spot to remove it."
                      : "Retouch: click a spot to remove it, or select a circle to change it.")
    }

    /// Leaves Retouch, keeping every committed spot. `resumeCrop` returns the Picture tab to crop editing, as
    /// opening Picture does; leaving the tab or switching to a video does not.
    func endRetouch(resumeCrop: Bool) {
        retouchSession.reset()
        selectedRetouchSpot = nil
        guard retouchEditing else { return }
        retouchEditing = false
        if resumeCrop, page == .picture { beginCrop() }
    }

    /// Called when the selected media changes. Candidates, a pending search and the selected spot belong to the
    /// previous file. Retouch stays open across stills and closes for anything else.
    func retouchSelectionChanged() {
        retouchSession.reset()
        selectedRetouchSpot = nil
        if retouchEditing, selection.map({ GradeEngine.isVideo($0) || !GradeEngine.isStill($0) }) ?? true {
            retouchEditing = false
        }
    }

    // MARK: Spots

    /// Adds a spot at a picture position, in source fractions from the lower left, with a searched source.
    func addRetouchSpot(at center: CGPoint) {
        guard retouchEditing, canRetouch, (0...1).contains(center.x), (0...1).contains(center.y) else { return }
        let pending = retouchSession.queuedSpots.count + (retouchSession.searching ? 1 : 0)
        guard grade.retouch.count + pending < RetouchSpot.maximumCount else {
            reportRetouch("This photo has reached its limit of \(RetouchSpot.maximumCount) spots. Delete one to add another.")
            return
        }
        selectedRetouchSpot = nil
        if retouchSession.searching {
            retouchSession.queuedSpots.append((center, retouchBrush))
            return
        }
        findRetouchSource(at: center, brush: retouchBrush)
    }

    private func findRetouchSource(at center: CGPoint, brush: RetouchBrush) {
        guard retouchEditing, let asset = selection, let image = stillImage else { return }
        let radius = brush.radius
        let avoiding = grade.retouch
        searchRetouchSources(asset: asset, image: image, center: center, radius: radius, mode: brush.mode,
                             avoiding: avoiding) { [weak self] offsets in
            guard let self else { return }
            guard self.grade.retouch.count < RetouchSpot.maximumCount else {
                self.reportRetouch("This photo has reached its limit of \(RetouchSpot.maximumCount) spots.")
                return
            }
            for offset in offsets {
                guard let spot = try? RetouchSpot(mode: brush.mode, center: center, radius: radius,
                                                  feather: brush.feather, opacity: brush.opacity, sourceOffset: offset),
                      self.retouchSpotProblem(spot) == nil else { continue }
                var next = self.grade
                next.retouch.append(spot)
                self.edit("Add Retouch Spot", scope: .picture, grade: next)
                self.retouchSession.candidates[spot.id] = .init(center: center, radius: radius, mode: brush.mode,
                                                                 offsets: offsets, otherSpots: avoiding)
                if self.selectedRetouchSpot == nil, self.retouchBrush == brush, self.retouchSession.queuedSpots.isEmpty {
                    self.selectRetouchSpot(spot.id)
                }
                self.reportRetouch("Spot removed.")
                return
            }
            self.reportRetouch("No clean source was found nearby. Try a smaller size or a spot farther from the edge.")
        }
    }

    /// Selects a spot and shows its settings in the Retouch controls, or clears the selection.
    func selectRetouchSpot(_ id: UUID?) {
        guard let id, let spot = grade.retouch.first(where: { $0.id == id }) else {
            selectedRetouchSpot = nil
            return
        }
        selectedRetouchSpot = id
        retouchBrush = RetouchBrush(mode: spot.mode, diameter: spot.radius * 2, feather: spot.feather,
                                    opacity: spot.opacity)
    }

    /// Commits a manually placed source: one edit for the whole drag.
    func moveRetouchSource(_ id: UUID, toDonor donor: CGPoint) {
        guard let spot = grade.retouch.first(where: { $0.id == id }) else { return }
        let offset = CGPoint(x: donor.x - spot.center.x, y: donor.y - spot.center.y)
        updateRetouchSpot(id, label: "Move Retouch Source") { $0.sourceOffset = offset }
    }

    /// Moves the selected spot's source to the next-best candidate, searching first if none are known.
    func nextRetouchSource() {
        guard retouchEditing, let spot = selectedRetouchSpotValue else {
            if retouchEditing { reportRetouch("Select a spot to try its next source.") }
            return
        }
        let avoiding = grade.retouch.filter { $0.id != spot.id }
        guard !retouchSession.searching else { return }
        if let known = retouchSession.candidates[spot.id], known.center == spot.center, known.radius == spot.radius,
           known.mode == spot.mode, known.otherSpots == avoiding {
            applyNextRetouchSource(spot, offsets: known.offsets)
            return
        }
        guard let asset = selection, let image = stillImage else { return }
        searchRetouchSources(asset: asset, image: image, center: spot.center, radius: spot.radius, mode: spot.mode,
                             avoiding: avoiding) { [weak self] offsets in
            guard let self, let current = self.grade.retouch.first(where: { $0.id == spot.id }),
                  current.center == spot.center, current.radius == spot.radius, current.mode == spot.mode else { return }
            self.retouchSession.candidates[spot.id] = .init(center: spot.center, radius: spot.radius, mode: spot.mode,
                                                             offsets: offsets, otherSpots: avoiding)
            self.applyNextRetouchSource(current, offsets: offsets)
        }
    }

    private func applyNextRetouchSource(_ spot: RetouchSpot, offsets: [CGPoint]) {
        guard !offsets.isEmpty else {
            reportRetouch("No other source was found nearby. Drag the dashed circle to choose one.")
            return
        }
        // Continue after the current source in the ranking; a hand-placed source starts from the best one.
        let current = offsets.firstIndex { abs($0.x - spot.sourceOffset.x) < 1e-9 && abs($0.y - spot.sourceOffset.y) < 1e-9 }
        let start = current.map { $0 + 1 } ?? 0
        for step in 0..<offsets.count {
            let offset = offsets[(start + step) % offsets.count]
            guard offset != spot.sourceOffset else { continue }
            var candidate = spot
            candidate.sourceOffset = offset
            guard retouchSpotProblem(candidate) == nil else { continue }
            updateRetouchSpot(spot.id, label: "Next Retouch Source") { $0.sourceOffset = offset }
            let rank = (start + step) % offsets.count + 1
            reportRetouch("Source \(rank) of \(offsets.count).")
            return
        }
        reportRetouch("No other source was found nearby. Drag the dashed circle to choose one.")
    }

    func deleteRetouchSpot(_ id: UUID) {
        guard let index = grade.retouch.firstIndex(where: { $0.id == id }) else { return }
        var next = grade
        next.retouch.remove(at: index)
        edit("Remove Retouch Spot", scope: .picture, grade: next)
        retouchSession.candidates[id] = nil
        if selectedRetouchSpot == id { selectedRetouchSpot = nil }
        reportRetouch(next.retouch.isEmpty ? "Removed the last spot." : "Removed the spot.")
    }

    func clearRetouchSpots() {
        guard !grade.retouch.isEmpty else { return }
        var next = grade
        next.retouch = []
        edit("Clear Retouch Spots", scope: .picture, grade: next)
        retouchSession.candidates = [:]
        selectedRetouchSpot = nil
        reportRetouch("Removed every spot.")
    }

    /// Applies one brush setting to the selected spot as a single edit. Without a selection it only sets the brush.
    func commitRetouchBrushToSelection(_ label: String) {
        guard let spot = selectedRetouchSpotValue else { return }
        let brush = retouchBrush
        updateRetouchSpot(spot.id, label: label) { spot in
            spot.mode = brush.mode
            spot.radius = brush.radius
            spot.feather = brush.feather
            spot.opacity = brush.opacity
        }
        // A refused change, such as a size whose source no longer fits, shows the spot's own values again.
        if let current = selectedRetouchSpotValue,
           current.mode != brush.mode || current.radius != brush.radius || current.feather != brush.feather ||
            current.opacity != brush.opacity {
            selectRetouchSpot(current.id)
        }
    }

    /// `[` and `]`: the selected spot's size as one edit per press, otherwise the brush size.
    func stepRetouchSize(by steps: Int) {
        retouchBrush.diameter = retouchBrush.resized(by: steps)
        if selectedRetouchSpotValue != nil { commitRetouchBrushToSelection("Resize Retouch Spot") }
    }

    private func updateRetouchSpot(_ id: UUID, label: String, _ change: (inout RetouchSpot) -> Void) {
        guard let index = grade.retouch.firstIndex(where: { $0.id == id }) else { return }
        var spot = grade.retouch[index]
        change(&spot)
        guard spot != grade.retouch[index] else { return }
        if let problem = retouchSpotProblem(spot) {
            reportRetouch(problem)
            return
        }
        var next = grade
        next.retouch[index] = spot
        edit(label, scope: .picture, grade: next)
    }

    /// Checks a spot and its source footprint against the images the viewer renders it on, or nil when it is valid.
    private func retouchSpotProblem(_ spot: RetouchSpot) -> String? {
        do {
            try spot.validate()
            var images: [CIImage] = []
            if let stillImage { images.append(stillImage) }
            if let full = fullResolutionStill, full.url == selection { images.append(full.image) }
            for image in images { try previewEngine.validateRetouchDonor(spot, in: image) }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Ranks source offsets away from the main thread. One search runs at a time, on the active source revision.
    private func searchRetouchSources(asset: URL, image: CIImage, center: CGPoint, radius: Double,
                                      mode: RetouchSpot.Mode, avoiding: [RetouchSpot],
                                      then finish: @escaping @MainActor ([CGPoint]) -> Void) {
        let session = retouchSession
        guard !session.searching else { return }
        guard let revision = UnifyFileFingerprint.resolved(asset) else {
            session.cancelSearch()
            reportRetouch("The source image is unavailable.")
            return
        }
        let spots = grade.retouch
        let request = session.searchRequest
        let engine = previewEngine
        session.searching = true
        session.pendingCenter = center
        session.searchTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try engine.retouchSourceOffsets(in: image, center: center, radius: radius, mode: mode, avoiding: avoiding)
            }
            let outcome: Result<[CGPoint], Error>
            do {
                outcome = .success(try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() })
            } catch {
                outcome = .failure(error)
            }
            guard let self, !Task.isCancelled, session.searchRequest == request else { return }
            session.searchTask = nil
            session.searching = false
            session.pendingCenter = nil
            guard self.retouchEditing, self.selection == asset, self.stillImage === image,
                  self.grade.retouch == spots, UnifyFileFingerprint.resolved(asset) == revision else {
                session.cancelSearch()
                self.reportRetouch("Retouch stopped because the image or its spots changed.")
                return
            }
            switch outcome {
            case .success(let offsets): finish(offsets)
            case .failure(let error):
                if !(error is CancellationError) { self.reportRetouch(error.localizedDescription) }
            }
            if !session.queuedSpots.isEmpty {
                let next = session.queuedSpots.removeFirst()
                self.findRetouchSource(at: next.center, brush: next.brush)
            }
        }
    }

    func reportRetouch(_ message: String) {
        status = message
        AccessibilityNotification.Announcement(message).post()
    }

    // MARK: Pointer

    /// Scroll over the Retouch canvas. Command-scroll zooms and a trackpad pans a zoomed view, as in the viewer.
    /// Option-scroll, a mouse wheel, or any scroll at fit sizes the brush for the next spot.
    func retouchScroll(_ event: NSEvent) {
        let session = retouchSession
        let delta = Double(event.scrollingDeltaY)
        if event.modifierFlags.contains(.command) {
            zoom = min(8, max(1, zoom * exp(delta / 150)))
            return
        }
        if !event.modifierFlags.contains(.option), zoom > 1, event.hasPreciseScrollingDeltas {
            let scale = session.backingScale
            pan.width += event.scrollingDeltaX * scale
            pan.height -= event.scrollingDeltaY * scale
            session.revision &+= 1
            requestViewerRedraw()
            return
        }
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .began { session.scrollDistance = 0 }
        var steps = 0
        if event.hasPreciseScrollingDeltas {
            session.scrollDistance += delta
            steps = Int(session.scrollDistance / 12)
            session.scrollDistance -= Double(steps) * 12
        } else if delta != 0 {
            steps = delta > 0 ? 1 : -1
        }
        if event.phase == .ended || event.phase == .cancelled { session.scrollDistance = 0 }
        guard steps != 0 else { return }
        // Scrolling sizes the next spot; a selected spot keeps its size and is resized with [ and ] instead.
        if selectedRetouchSpot != nil { selectedRetouchSpot = nil }
        retouchBrush.diameter = retouchBrush.resized(by: steps)
    }

    func retouchMagnify(_ event: NSEvent) {
        zoom = min(8, max(1, zoom * (1 + event.magnification)))
    }

    func retouchPan(by delta: CGSize) {
        guard zoom > 1 else { return }
        let scale = retouchSession.backingScale
        pan.width += delta.width * scale
        pan.height -= delta.height * scale
        retouchSession.revision &+= 1
        requestViewerRedraw()
    }

    // MARK: Keys

    /// The editor handles Return, Escape and Delete while its canvas is active.
    /// Text input and focused controls keep their normal key handling.
    func handleRetouchEditorKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, page == .picture, retouchEditing,
              !LuttySettings.shared.isRecordingShortcut, let window = event.window, window.isKeyWindow,
              !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil else {
            return false
        }
        let textual = window.firstResponder as? NSTextView
        if textual?.isEditable == true || textual?.isFieldEditor == true || textual?.hasMarkedText() == true {
            return false
        }
        // Command, Control and Option chords stay with menus and the shortcut registry.
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let shifted = event.modifierFlags.contains(.shift)
        let focusedControl = window.firstResponder is NSControl

        switch event.keyCode {
        case 53: // Escape
            guard !shifted else { return false }
            if !event.isARepeat { stepBackInRetouch() }
            return true
        case 36, 76: // Return, Enter
            guard !shifted, !focusedControl else { return false }
            if !event.isARepeat { endRetouch(resumeCrop: true) }
            return true
        case 51, 117: // Delete, Forward Delete
            guard !shifted, let id = selectedRetouchSpot else { return false }
            if !event.isARepeat { deleteRetouchSpot(id) }
            return true
        default:
            return false
        }
    }

    /// Escape in Retouch: cancel a source drag, then a pending search, then the selection, then leave Retouch.
    func stepBackInRetouch() {
        let session = retouchSession
        if session.press != nil || session.donorDrag != nil {
            session.cancelPress()
        } else if session.searching {
            session.cancelSearch()
            reportRetouch("Cancelled the pending retouch search.")
        } else if selectedRetouchSpot != nil {
            selectedRetouchSpot = nil
        } else {
            endRetouch(resumeCrop: true)
        }
    }
}
