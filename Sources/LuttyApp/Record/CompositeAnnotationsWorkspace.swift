import CoreGraphics
import CoreMedia
import Foundation
import LuttyComposite
import LuttyCore

/// One annotation projected into display-point coordinates on the Composite stage overlay.
struct CompositeAnnotationCanvasItem: Identifiable {
    let placed: CompositePlacedAnnotation
    let displayRect: CGRect
    let displayArrowStart: CGPoint?
    let displayArrowEnd: CGPoint?
    let logicalCanvasSize: CGSize
    let slotPlacement: CompositeSlotPlacement?

    var annotation: CompositeAnnotation { placed.annotation }
    var id: String { placed.id }
}

extension CompositeWorkspace {
    var selectedAnnotation: CompositeAnnotation? {
        guard let selectedAnnotationID else { return nil }
        return project.annotation(forID: selectedAnnotationID)
    }

    /// The callouts in time order, where the timeline shows them.
    var placedAnnotations: [CompositePlacedAnnotation] {
        plan?.annotations ?? project.placedAnnotations()
    }

    func placedAnnotation(forID id: String) -> CompositePlacedAnnotation? {
        placedAnnotations.first { $0.id == id }
    }

    var selectedAnnotationIsVisible: Bool {
        selectedAnnotationID.flatMap(placedAnnotation(forID:))?.covers(masterSeconds: currentTime) == true
    }

    /// Moves or trims a callout during a drag. Times are on the master timeline. A move, with no end, keeps its length.
    func previewAnnotationTiming(id: String, start: Double? = nil, end: Double? = nil) {
        guard let annotation = project.annotation(forID: id) else { return }
        func own(_ seconds: Double) -> Double {
            let value = project.anchorSeconds(for: annotation.anchor, atMasterSeconds: max(0, seconds), clock: plan?.clock)
            return (value * 1000).rounded() / 1000
        }
        let shortest = CompositeAnnotation.minimumDurationSeconds
        previewAnnotation(id: id) { item in
            switch (start, end) {
            case let (start?, nil):
                item.startSeconds = own(start)
                item.endSeconds = item.startSeconds + max(shortest, annotation.durationSeconds)
            case let (nil, end?):
                item.endSeconds = max(annotation.startSeconds + shortest, own(end))
            case let (start?, _?):
                item.startSeconds = max(0, min(annotation.endSeconds - shortest, own(start)))
            case (nil, nil):
                break
            }
        }
    }

    /// Selects an annotation on the canvas/list and optionally moves the playhead so it is visible.
    func selectAnnotation(_ id: String?, seekToVisible: Bool = false) {
        if id == nil, annotationDragBaselineProject != nil {
            cancelPreviewedAnnotation()
        }
        selectedAnnotationID = id
        if id != nil {
            selectedStudioPartID = nil
        }
        guard seekToVisible, let id, let placed = placedAnnotation(forID: id), placed.isShown else { return }
        let start = placed.startSeconds
        let end = placed.endSeconds
        if currentTime < start - 1e-3 || currentTime >= end - 1e-3 {
            let clamped = duration > 0 ? min(max(0, start), max(0, duration - 1e-3)) : start
            seek(to: clamped)
        }
    }

    /// Places a new Highlight, Arrow, or Step annotation at the current playhead anchored to the active
    /// visual source (or the canvas when no visual source is on screen) and selects it immediately.
    func addAnnotation(kind: CompositeAnnotationKind) {
        if isPlaying {
            pause()
        }
        let id = project.nextAnnotationID(for: kind)
        let (anchor, anchorStart) = defaultAnnotationAnchorAndStart(at: currentTime)
        let remaining = duration > 0 ? max(0, duration - currentTime) : CompositeAnnotation.defaultDurationSeconds
        let defaultLength = remaining >= 0.5
            ? min(CompositeAnnotation.defaultDurationSeconds, remaining)
            : CompositeAnnotation.defaultDurationSeconds

        let created = CompositeAnnotation.makeDefault(
            id: id,
            kind: kind,
            anchor: anchor,
            startSeconds: anchorStart,
            durationSeconds: defaultLength
        )
        commitAnnotations("Add \(kind.title)") { proj in
            proj = proj.addingAnnotation(created)
        }
        selectedStudioPartID = nil
        selectedAnnotationID = id
        LuttySectionRegistry.open("record.composite.annotations")
    }

    /// Commits a single annotation mutation (renumbering steps in the same Undo step).
    func updateAnnotation(
        id: String,
        label: String,
        joining key: String? = nil,
        _ mutate: (inout CompositeAnnotation) -> Void
    ) {
        guard project.annotation(forID: id) != nil else { return }
        commitAnnotations(label, joining: key) { proj in
            proj = proj.updatingAnnotation(id: id, mutate)
        }
    }

    /// Deletes one annotation and renumbers remaining Step annotations in the same Undo step.
    func deleteAnnotation(id: String) {
        guard let existing = project.annotation(forID: id) else { return }
        let previousIndex = placedAnnotations.firstIndex(where: { $0.id == id })
        commitAnnotations("Delete \(existing.kind.title)") { proj in
            proj = proj.removingAnnotation(id: id)
        }
        if selectedAnnotationID == id {
            let remaining = placedAnnotations
            if let previousIndex, !remaining.isEmpty {
                selectedAnnotationID = remaining[min(previousIndex, remaining.count - 1)].id
            } else {
                selectedAnnotationID = nil
            }
        }
    }

    /// Live-updates an annotation during a canvas or timeline drag without creating an Undo step per frame.
    func previewAnnotation(id: String, _ mutate: (inout CompositeAnnotation) -> Void) {
        guard project.annotation(forID: id) != nil else { return }
        if annotationDragBaselineProject == nil {
            annotationDragBaselineProject = project
        }
        let next = project.updatingAnnotation(id: id, mutate)
        guard next != project else { return }
        applyPreviewedAnnotationProject(next)
    }

    /// Cancels an active live annotation drag and restores the project to its pre-drag state.
    func cancelPreviewedAnnotation() {
        guard let baseline = annotationDragBaselineProject else { return }
        annotationDragBaselineProject = nil
        applyPreviewedAnnotationProject(baseline)
    }

    /// Commits a live annotation drag or resize as ONE Undo step and ONE Automation step.
    func commitPreviewedAnnotation(label: String) {
        guard let baseline = annotationDragBaselineProject else { return }
        annotationDragBaselineProject = nil
        guard project != baseline else { return }
        let current = project
        // The commit plans again, so only the stored project needs to go back.
        restoreAnnotationBaseline(baseline)
        commitAnnotations(label) { proj in
            proj = current
        }
    }

    /// Nudges the selected annotation by `(dxPixels, dyPixels)` in logical canvas top-left pixels.
    func nudgeSelectedAnnotation(dxPixels: Double, dyPixels: Double) {
        guard let annotation = selectedAnnotation else { return }
        let logicalSize = CGSize(
            width: CGFloat(max(2, project.output.width)),
            height: CGFloat(max(2, project.output.height))
        )
        let (dxNorm, dyNorm): (Double, Double)
        if case let .source(sourceID) = annotation.anchor,
           let placement = activeSlotPlacement(for: sourceID, at: currentTime, logicalCanvasSize: logicalSize) {
            let p0 = placement.sourceTopLeftPoint(forCanvasTopLeft: .zero, canvasHeight: logicalSize.height)
            let p1 = placement.sourceTopLeftPoint(
                forCanvasTopLeft: CGPoint(x: dxPixels, y: dyPixels),
                canvasHeight: logicalSize.height
            )
            dxNorm = p1.x - p0.x
            dyNorm = p1.y - p0.y
        } else {
            dxNorm = dxPixels / Double(logicalSize.width)
            dyNorm = dyPixels / Double(logicalSize.height)
        }

        updateAnnotation(
            id: annotation.id,
            label: "Move \(annotation.kind.title)",
            joining: "annotationNudge.\(annotation.id)"
        ) { item in
            Self.translateAnnotation(&item, dx: dxNorm, dy: dyNorm)
        }
    }

    /// Switches an annotation between source-anchored and canvas-anchored while keeping its current
    /// on-screen position and timing aligned at the playhead when possible.
    func setAnnotationAnchor(id: String, to nextAnchor: CompositeAnnotationAnchor) {
        guard let existing = project.annotation(forID: id), existing.anchor != nextAnchor else { return }
        let logicalSize = CGSize(
            width: CGFloat(max(2, project.output.width)),
            height: CGFloat(max(2, project.output.height))
        )

        // 1. Convert current geometry to logical canvas top-left coordinates first.
        let canvasRect: CGRect
        let canvasArrowStart: CGPoint?
        let canvasArrowEnd: CGPoint?
        if case let .source(oldSourceID) = existing.anchor,
           let oldPlacement = activeSlotPlacement(for: oldSourceID, at: currentTime, logicalCanvasSize: logicalSize) {
            canvasRect = oldPlacement.canvasTopLeftRect(forSourceTopLeft: existing.rect, canvasHeight: logicalSize.height)
            canvasArrowStart = existing.kind == .arrow
                ? oldPlacement.canvasTopLeftPoint(forSourceTopLeft: existing.effectiveArrowStart, canvasHeight: logicalSize.height)
                : nil
            canvasArrowEnd = existing.kind == .arrow
                ? oldPlacement.canvasTopLeftPoint(forSourceTopLeft: existing.effectiveArrowEnd, canvasHeight: logicalSize.height)
                : nil
        } else {
            canvasRect = CGRect(
                x: CGFloat(existing.rect.x) * logicalSize.width,
                y: CGFloat(existing.rect.y) * logicalSize.height,
                width: CGFloat(existing.rect.width) * logicalSize.width,
                height: CGFloat(existing.rect.height) * logicalSize.height
            )
            canvasArrowStart = existing.kind == .arrow
                ? CGPoint(
                    x: CGFloat(existing.effectiveArrowStart.x) * logicalSize.width,
                    y: CGFloat(existing.effectiveArrowStart.y) * logicalSize.height
                )
                : nil
            canvasArrowEnd = existing.kind == .arrow
                ? CGPoint(
                    x: CGFloat(existing.effectiveArrowEnd.x) * logicalSize.width,
                    y: CGFloat(existing.effectiveArrowEnd.y) * logicalSize.height
                )
                : nil
        }

        // 2. Convert timing via master timeline so the annotation stays at the same moment.
        let placed = placedAnnotation(forID: id)
        let isShown = placed?.isShown == true
        let masterStart = placed?.startSeconds ?? existing.startSeconds
        let masterEnd = isShown ? placed!.endSeconds : masterStart + existing.durationSeconds
        let newStart = project.anchorSeconds(for: nextAnchor, atMasterSeconds: masterStart, clock: plan?.clock)
        let newEnd = max(
            newStart + CompositeAnnotation.minimumDurationSeconds,
            project.anchorSeconds(for: nextAnchor, atMasterSeconds: masterEnd, clock: plan?.clock)
        )

        // 3. Project geometry into destination anchor coordinate space.
        let newRect: CompositeRect
        var newArrowStart: CompositePoint?
        var newArrowEnd: CompositePoint?
        switch nextAnchor {
        case .canvas:
            newRect = CompositeAnnotation.clampedRect(CompositeRect(
                x: Double(canvasRect.minX / logicalSize.width),
                y: Double(canvasRect.minY / logicalSize.height),
                width: Double(canvasRect.width / logicalSize.width),
                height: Double(canvasRect.height / logicalSize.height)
            ))
            if let s = canvasArrowStart, let e = canvasArrowEnd {
                newArrowStart = CompositePoint(
                    x: Double(s.x / logicalSize.width),
                    y: Double(s.y / logicalSize.height)
                ).clampedToUnit()
                newArrowEnd = CompositePoint(
                    x: Double(e.x / logicalSize.width),
                    y: Double(e.y / logicalSize.height)
                ).clampedToUnit()
            }
        case let .source(newSourceID):
            if let newPlacement = activeSlotPlacement(for: newSourceID, at: currentTime, logicalCanvasSize: logicalSize) {
                newRect = CompositeAnnotation.clampedRect(
                    newPlacement.sourceTopLeftRect(forCanvasTopLeft: canvasRect, canvasHeight: logicalSize.height)
                )
                if let s = canvasArrowStart, let e = canvasArrowEnd {
                    newArrowStart = newPlacement.sourceTopLeftPoint(
                        forCanvasTopLeft: s,
                        canvasHeight: logicalSize.height
                    ).clampedToUnit()
                    newArrowEnd = newPlacement.sourceTopLeftPoint(
                        forCanvasTopLeft: e,
                        canvasHeight: logicalSize.height
                    ).clampedToUnit()
                }
            } else {
                newRect = existing.rect
                newArrowStart = existing.arrowStart
                newArrowEnd = existing.arrowEnd
            }
        }

        updateAnnotation(id: id, label: "Change Annotation Anchor") { item in
            item.anchor = nextAnchor
            item.startSeconds = newStart
            item.endSeconds = newEnd
            item.rect = newRect
            if item.kind == .arrow {
                item.arrowStart = newArrowStart
                item.arrowEnd = newArrowEnd
            }
        }
    }

    /// Projects all annotations visible at `masterTimeSeconds` into display-space coordinates for direct manipulation.
    func annotationCanvasItems(
        at masterTimeSeconds: Double,
        displaySize: CGSize
    ) -> [CompositeAnnotationCanvasItem] {
        guard !project.annotations.isEmpty,
              displaySize.width > 0, displaySize.height > 0,
              let plan else {
            return []
        }
        let logicalSize = CGSize(
            width: CGFloat(max(2, project.output.width)),
            height: CGFloat(max(2, project.output.height))
        )
        let scaleX = displaySize.width / logicalSize.width
        let scaleY = displaySize.height / logicalSize.height
        let masterCMTime = TimelineEdits.roundedTime(masterTimeSeconds)
        guard let frameState = plan.frameState(at: masterCMTime),
              let renderContext = CompositeAnnotationRenderContext.make(
                  plan: plan,
                  slotSamples: frameState.slotSamples,
                  masterTime: masterCMTime
              ) else {
            return []
        }

        let placementsByRole = resolvedSlotPlacements(
            for: frameState.scene,
            slotSamples: frameState.slotSamples,
            logicalCanvasSize: logicalSize
        )

        var items: [CompositeAnnotationCanvasItem] = []
        for placed in renderContext.annotations {
            let annotation = placed.annotation
            switch annotation.anchor {
            case let .source(sourceID):
                guard let role = Self.slotOrder.first(where: {
                          renderContext.slotBindings[$0]?.sourceID == sourceID && placementsByRole[$0] != nil
                      }),
                      let sourceTime = renderContext.slotBindings[role]?.sourceTimeSeconds,
                      let placement = placementsByRole[role] else {
                    continue
                }
                let alpha = annotation.opacity(at: sourceTime, frameDurationSeconds: renderContext.frameDurationSeconds)
                guard alpha > 1e-4 else { continue }

                let logicalRect = placement.canvasTopLeftRect(
                    forSourceTopLeft: annotation.rect,
                    canvasHeight: logicalSize.height
                )
                let displayRect = CGRect(
                    x: logicalRect.minX * scaleX,
                    y: logicalRect.minY * scaleY,
                    width: logicalRect.width * scaleX,
                    height: logicalRect.height * scaleY
                )
                let displayStart: CGPoint?
                let displayEnd: CGPoint?
                if annotation.kind == .arrow {
                    let ls = placement.canvasTopLeftPoint(
                        forSourceTopLeft: annotation.effectiveArrowStart,
                        canvasHeight: logicalSize.height
                    )
                    let le = placement.canvasTopLeftPoint(
                        forSourceTopLeft: annotation.effectiveArrowEnd,
                        canvasHeight: logicalSize.height
                    )
                    displayStart = CGPoint(x: ls.x * scaleX, y: ls.y * scaleY)
                    displayEnd = CGPoint(x: le.x * scaleX, y: le.y * scaleY)
                } else {
                    displayStart = nil
                    displayEnd = nil
                }

                items.append(CompositeAnnotationCanvasItem(
                    placed: placed,
                    displayRect: displayRect,
                    displayArrowStart: displayStart,
                    displayArrowEnd: displayEnd,
                    logicalCanvasSize: logicalSize,
                    slotPlacement: placement
                ))

            case .canvas:
                let alpha = annotation.opacity(
                    at: renderContext.masterTimeSeconds,
                    frameDurationSeconds: renderContext.frameDurationSeconds
                )
                guard alpha > 1e-4 else { continue }
                let displayRect = CGRect(
                    x: CGFloat(annotation.rect.x) * displaySize.width,
                    y: CGFloat(annotation.rect.y) * displaySize.height,
                    width: CGFloat(annotation.rect.width) * displaySize.width,
                    height: CGFloat(annotation.rect.height) * displaySize.height
                )
                let displayStart: CGPoint?
                let displayEnd: CGPoint?
                if annotation.kind == .arrow {
                    let s = annotation.effectiveArrowStart
                    let e = annotation.effectiveArrowEnd
                    displayStart = CGPoint(x: CGFloat(s.x) * displaySize.width, y: CGFloat(s.y) * displaySize.height)
                    displayEnd = CGPoint(x: CGFloat(e.x) * displaySize.width, y: CGFloat(e.y) * displaySize.height)
                } else {
                    displayStart = nil
                    displayEnd = nil
                }
                items.append(CompositeAnnotationCanvasItem(
                    placed: placed,
                    displayRect: displayRect,
                    displayArrowStart: displayStart,
                    displayArrowEnd: displayEnd,
                    logicalCanvasSize: logicalSize,
                    slotPlacement: nil
                ))
            }
        }
        return items
    }

    /// Translates `annotation` by `(dx, dy)` in its own normalized `0...1` coordinate space, clamping cleanly inside bounds.
    static func translateAnnotation(_ annotation: inout CompositeAnnotation, dx: Double, dy: Double) {
        if annotation.kind == .arrow {
            let s = annotation.effectiveArrowStart
            let e = annotation.effectiveArrowEnd
            let minX = min(s.x, e.x)
            let maxX = max(s.x, e.x)
            let minY = min(s.y, e.y)
            let maxY = max(s.y, e.y)
            let clampedDX = min(1.0 - maxX, max(-minX, dx))
            let clampedDY = min(1.0 - maxY, max(-minY, dy))
            let nextStart = CompositePoint(x: s.x + clampedDX, y: s.y + clampedDY).clampedToUnit()
            let nextEnd = CompositePoint(x: e.x + clampedDX, y: e.y + clampedDY).clampedToUnit()
            annotation.arrowStart = nextStart
            annotation.arrowEnd = nextEnd
            annotation.rect = CompositeAnnotation.boundingRect(from: nextStart, to: nextEnd)
        } else {
            let nextX = min(1.0 - annotation.rect.width, max(0.0, annotation.rect.x + dx))
            let nextY = min(1.0 - annotation.rect.height, max(0.0, annotation.rect.y + dy))
            annotation.rect = CompositeRect(
                x: nextX,
                y: nextY,
                width: annotation.rect.width,
                height: annotation.rect.height
            )
        }
    }

    // MARK: - Private Projection Helpers

    /// A source in two slots is drawn in both. The first of these gets the handles.
    private static let slotOrder: [CompositeSlotRole] = [.focus, .secondary, .camera, .background]

    private func defaultAnnotationAnchorAndStart(at masterTimeSeconds: Double) -> (CompositeAnnotationAnchor, Double) {
        let masterCMTime = TimelineEdits.roundedTime(masterTimeSeconds)
        if let plan, let frameState = plan.frameState(at: masterCMTime) {
            for role in Self.slotOrder {
                guard let sample = frameState.slotSamples[role],
                      !sample.sampleTime.isHeld,
                      let source = project.source(forID: sample.sourceID) else {
                    continue
                }
                let localTime: Double
                if source.isStillImage {
                    localTime = sample.sampleTime.localEditedTime.isNumeric
                        ? max(0, sample.sampleTime.localEditedTime.seconds)
                        : max(0, CompositeProject.nativeTime(for: source, atMasterSeconds: masterTimeSeconds))
                } else {
                    localTime = sample.sampleTime.sourceTime.isNumeric
                        ? max(0, sample.sampleTime.sourceTime.seconds)
                        : max(0, CompositeProject.nativeTime(for: source, atMasterSeconds: masterTimeSeconds))
                }
                return (.source(sourceID: source.id), localTime)
            }
        }
        if let defaultID = project.defaultFocusSourceID(at: masterTimeSeconds),
           let source = project.source(forID: defaultID) {
            let native = max(0, CompositeProject.nativeTime(for: source, atMasterSeconds: masterTimeSeconds))
            return (.source(sourceID: source.id), native)
        }
        return (.canvas, max(0, masterTimeSeconds))
    }

    private func activeSlotPlacement(
        for sourceID: String,
        at masterTimeSeconds: Double,
        logicalCanvasSize: CGSize
    ) -> CompositeSlotPlacement? {
        guard let plan else { return nil }
        let masterCMTime = TimelineEdits.roundedTime(masterTimeSeconds)
        guard let frameState = plan.frameState(at: masterCMTime) else { return nil }
        let placements = resolvedSlotPlacements(
            for: frameState.scene,
            slotSamples: frameState.slotSamples,
            logicalCanvasSize: logicalCanvasSize
        )
        for role in Self.slotOrder where frameState.slotSamples[role]?.sourceID == sourceID {
            if let placement = placements[role] {
                return placement
            }
        }
        return nil
    }

    private func resolvedSlotPlacements(
        for scene: CompositePlannedScene,
        slotSamples: [CompositeSlotRole: CompositeSlotSample],
        logicalCanvasSize: CGSize
    ) -> [CompositeSlotRole: CompositeSlotPlacement] {
        var result: [CompositeSlotRole: CompositeSlotPlacement] = [:]
        let activeSlots = scene.layout.slots(
            for: Double(logicalCanvasSize.width),
            canvasHeight: Double(logicalCanvasSize.height)
        )
        let focusRegions = scene.focusRegionsByRole
        for slot in activeSlots where !slot.isHidden {
            guard let sample = slotSamples[slot.role],
                  let source = project.source(forID: sample.sourceID) else {
                continue
            }
            let baseSize = sourceSizes[source.id] ?? logicalCanvasSize
            let effectiveSize: CGSize
            if let drawn = playback.visualSizes[source.id] {
                effectiveSize = drawn
            } else if let region = source.region {
                effectiveSize = CGSize(
                    width: max(1, baseSize.width * CGFloat(region.rect.width)),
                    height: max(1, baseSize.height * CGFloat(region.rect.height))
                )
            } else {
                effectiveSize = baseSize
            }
            let rawSourceExtent = CGRect(origin: .zero, size: effectiveSize)
            let slotRect = CompositeLayout.resolveRect(
                slot.frame,
                shape: slot.shape,
                canvasWidth: Double(logicalCanvasSize.width),
                canvasHeight: Double(logicalCanvasSize.height),
                origin: .bottomLeft,
                snapToPixels: true
            )
            if let placement = CompositeSlotPlacement.resolve(
                rawSourceExtent: rawSourceExtent,
                slotRect: slotRect,
                fit: slot.fit,
                anchor: slot.anchor,
                focusRegion: focusRegions[slot.role],
                isMirrored: slot.isMirrored,
                shape: slot.shape
            ) {
                result[slot.role] = placement
            }
        }
        return result
    }
}
