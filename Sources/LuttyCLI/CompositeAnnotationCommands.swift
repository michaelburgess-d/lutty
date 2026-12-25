import Foundation
import LuttyComposite
import LuttyCore
import LuttyWorkflow

extension CompositeCommands {
    // MARK: - composite annotation list

    static func annotationList(_ command: Invocation) throws -> [String: Any] {
        let (project, url) = try loadProject(at: command.arguments[0])
        let items = try project.placedAnnotations().map(annotationPayload)
        return [
            "path": url.path,
            "count": items.count,
            "annotations": items,
        ]
    }

    // MARK: - composite annotation add

    static func annotationAdd(_ command: Invocation) throws -> [String: Any] {
        let (loaded, url) = try loadProject(at: command.arguments[0])
        guard let rawKind = command["kind"] else {
            throw CLIError.usage("--kind highlight|arrow|step is required.")
        }
        let kind = try parseAnnotationKind(rawKind)

        let id: String
        if let requestedID = command["id"] {
            let trimmed = requestedID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIError.usage("--id must not be empty.")
            }
            guard loaded.annotation(forID: trimmed) == nil else {
                throw CLIError.usage("An annotation with id '\(trimmed)' already exists.")
            }
            id = trimmed
        } else {
            id = loaded.nextAnnotationID(for: kind)
        }

        if command["end"] != nil && command["duration"] != nil {
            throw CLIError.usage("Use either --end or --duration, not both.")
        }
        let startSeconds = try command["start"].map { try command.number($0, in: 0...86_400, label: "start") } ?? 0.0
        let durationSeconds: Double
        if let rawEnd = command["end"] {
            let end = try command.number(rawEnd, in: 0...86_400, label: "end")
            try checkAnnotationLength(from: startSeconds, to: end)
            durationSeconds = end - startSeconds
        } else if let rawDuration = command["duration"] {
            durationSeconds = try command.number(rawDuration, in: CompositeAnnotation.minimumDurationSeconds...86_400, label: "duration")
        } else {
            durationSeconds = CompositeAnnotation.defaultDurationSeconds
        }

        let anchor = try resolveAnnotationAnchor(
            anchorArg: command["anchor"],
            sourceArg: command["source"],
            in: loaded,
            defaultTime: startSeconds
        )

        let fadeIn = try command["fade-in"].map { try command.number($0, in: 0...30, label: "fade-in") }
            ?? CompositeAnnotation.defaultFadeSeconds
        let fadeOut = try command["fade-out"].map { try command.number($0, in: 0...30, label: "fade-out") }
            ?? CompositeAnnotation.defaultFadeSeconds

        var style = CompositeAnnotationStyle.defaultStyle(for: kind)
        if let rawColor = command["color"] {
            style.colorHex = try parseCLIHexColor(rawColor, option: "color", command: command, withHash: true)
        }
        try checkStyleOptions(command, for: kind)
        if let rawStroke = command["stroke-width"] {
            style.strokeWidthFraction = try command.number(rawStroke, in: 0.001...0.25, label: "stroke-width")
        }
        if let rawFill = command["fill-opacity"] {
            style.fillOpacity = try command.number(rawFill, in: 0...1, label: "fill-opacity")
        }

        let labelText = command["text"].flatMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : raw
        }

        var created = CompositeAnnotation.makeDefault(
            id: id,
            kind: kind,
            anchor: anchor,
            startSeconds: startSeconds,
            durationSeconds: durationSeconds,
            label: labelText,
            fadeInSeconds: fadeIn,
            fadeOutSeconds: fadeOut,
            style: style
        )

        if let rawRect = command["rect"] {
            let parsedRect = try parseNormalizedRect(rawRect, label: "rect")
            try checkAnnotationRect(parsedRect, command)
            created.rect = parsedRect
            if kind == .arrow {
                created.arrowStart = CompositePoint(x: parsedRect.x, y: parsedRect.y + parsedRect.height)
                created.arrowEnd = CompositePoint(x: parsedRect.x + parsedRect.width, y: parsedRect.y)
            }
        }
        if let rawFrom = command["from"] {
            guard kind == .arrow else {
                throw CLIError.usage("--from is only valid for --kind arrow.")
            }
            created.arrowStart = try parseNormalizedPoint(rawFrom, label: "from")
        }
        if let rawTo = command["to"] {
            guard kind == .arrow else {
                throw CLIError.usage("--to is only valid for --kind arrow.")
            }
            created.arrowEnd = try parseNormalizedPoint(rawTo, label: "to")
        }
        if kind == .arrow {
            try checkArrowLength(created)
            created.rect = CompositeAnnotation.boundingRect(
                from: created.effectiveArrowStart,
                to: created.effectiveArrowEnd
            )
        }

        let updated = loaded.addingAnnotation(created)
        try saveProject(updated, to: url)

        let workflowPath = try command["emit-workflow"].map {
            try emitCompositeWorkflowStep(
                AutomationCompositeStep(title: "Add \(kind.title) \(id)", change: .annotations(updated.annotations)),
                to: $0
            )
        }

        guard let stored = updated.placedAnnotations().first(where: { $0.id == id }) else {
            throw CLIError.failed("E_COMPOSITE", "Added annotation '\(id)' could not be read back.")
        }
        let ordered = try updated.placedAnnotations().map(annotationPayload)
        var response: [String: Any] = [
            "path": url.path,
            "id": stored.id,
            "annotation": try annotationPayload(stored),
            "annotations": ordered,
            "project": try json(updated),
        ]
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    // MARK: - composite annotation edit

    static func annotationEdit(_ command: Invocation) throws -> [String: Any] {
        let (loaded, url) = try loadProject(at: command.arguments[0])
        let id = command.arguments[1]
        guard let existing = loaded.annotation(forID: id) else {
            throw CLIError.usage("Unknown annotation id '\(id)'.")
        }

        if command["end"] != nil && command["duration"] != nil {
            throw CLIError.usage("Use either --end or --duration, not both.")
        }
        if command["text"] != nil && command["clear-text"] != nil {
            throw CLIError.usage("Use either --text or --clear-text, not both.")
        }

        let nextAnchor: CompositeAnnotationAnchor?
        if command["anchor"] != nil || command["source"] != nil {
            nextAnchor = try resolveAnnotationAnchor(
                anchorArg: command["anchor"] ?? (command["source"] != nil ? "source" : nil),
                sourceArg: command["source"],
                in: loaded,
                defaultTime: loaded.placedAnnotations().first { $0.id == id }?.startSeconds ?? 0
            )
        } else {
            nextAnchor = nil
        }

        let nextStart = try command["start"].map { try command.number($0, in: 0...86_400, label: "start") }
        let nextEndExplicit = try command["end"].map { try command.number($0, in: 0...86_400, label: "end") }
        let nextDuration = try command["duration"].map {
            try command.number($0, in: CompositeAnnotation.minimumDurationSeconds...86_400, label: "duration")
        }

        let resolvedStart = nextStart ?? existing.startSeconds
        let resolvedEnd: Double
        if let nextEndExplicit {
            try checkAnnotationLength(from: resolvedStart, to: nextEndExplicit)
            resolvedEnd = nextEndExplicit
        } else if let nextDuration {
            resolvedEnd = resolvedStart + nextDuration
        } else if let nextStart {
            resolvedEnd = nextStart + max(CompositeAnnotation.minimumDurationSeconds, existing.durationSeconds)
        } else {
            resolvedEnd = existing.endSeconds
        }

        let nextFadeIn = try command["fade-in"].map { try command.number($0, in: 0...30, label: "fade-in") }
        let nextFadeOut = try command["fade-out"].map { try command.number($0, in: 0...30, label: "fade-out") }
        let nextColor = try command["color"].map {
            try parseCLIHexColor($0, option: "color", command: command, withHash: true)
        }
        try checkStyleOptions(command, for: existing.kind)
        let nextStroke = try command["stroke-width"].map {
            try command.number($0, in: 0.001...0.25, label: "stroke-width")
        }
        let nextFill = try command["fill-opacity"].map {
            try command.number($0, in: 0...1, label: "fill-opacity")
        }

        let nextRect: CompositeRect?
        if let rawRect = command["rect"] {
            let parsed = try parseNormalizedRect(rawRect, label: "rect")
            try checkAnnotationRect(parsed, command)
            nextRect = parsed
        } else {
            nextRect = nil
        }
        let nextFrom = try command["from"].map { raw -> CompositePoint in
            guard existing.kind == .arrow else {
                throw CLIError.usage("--from is only valid for arrow annotations.")
            }
            return try parseNormalizedPoint(raw, label: "from")
        }
        let nextTo = try command["to"].map { raw -> CompositePoint in
            guard existing.kind == .arrow else {
                throw CLIError.usage("--to is only valid for arrow annotations.")
            }
            return try parseNormalizedPoint(raw, label: "to")
        }

        let updated = loaded.updatingAnnotation(id: id) { item in
            if let nextAnchor { item.anchor = nextAnchor }
            item.startSeconds = resolvedStart
            item.endSeconds = resolvedEnd
            if let nextFadeIn { item.fadeInSeconds = nextFadeIn }
            if let nextFadeOut { item.fadeOutSeconds = nextFadeOut }
            if command["clear-text"] != nil {
                item.label = nil
            } else if let rawText = command["text"] {
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                item.label = trimmed.isEmpty ? nil : rawText
            }
            if let nextRect {
                item.rect = nextRect
                if item.kind == .arrow {
                    item.arrowStart = CompositePoint(x: nextRect.x, y: nextRect.y + nextRect.height)
                    item.arrowEnd = CompositePoint(x: nextRect.x + nextRect.width, y: nextRect.y)
                }
            }
            if let nextFrom { item.arrowStart = nextFrom }
            if let nextTo { item.arrowEnd = nextTo }
            if let nextColor { item.style.colorHex = nextColor }
            if let nextStroke { item.style.strokeWidthFraction = nextStroke }
            if let nextFill { item.style.fillOpacity = nextFill }
            if item.style != existing.style { item.style.revision += 1 }
        }

        guard updated != loaded else {
            throw CLIError.usage("Nothing to change. Pass at least one option with a new value.")
        }
        if let changed = updated.annotation(forID: id), changed.kind == .arrow { try checkArrowLength(changed) }
        try saveProject(updated, to: url)

        let workflowPath = try command["emit-workflow"].map {
            try emitCompositeWorkflowStep(
                AutomationCompositeStep(title: "Edit \(existing.kind.title) \(id)", change: .annotations(updated.annotations)),
                to: $0
            )
        }

        guard let stored = updated.placedAnnotations().first(where: { $0.id == id }) else {
            throw CLIError.failed("E_COMPOSITE", "Updated annotation '\(id)' could not be read back.")
        }
        let ordered = try updated.placedAnnotations().map(annotationPayload)
        var response: [String: Any] = [
            "path": url.path,
            "id": stored.id,
            "annotation": try annotationPayload(stored),
            "annotations": ordered,
            "project": try json(updated),
        ]
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    // MARK: - composite annotation remove

    static func annotationRemove(_ command: Invocation) throws -> [String: Any] {
        let (loaded, url) = try loadProject(at: command.arguments[0])
        let id = command.arguments[1]
        guard let existing = loaded.annotation(forID: id) else {
            throw CLIError.usage("Unknown annotation id '\(id)'.")
        }

        let updated = loaded.removingAnnotation(id: id)
        try saveProject(updated, to: url)

        let workflowPath = try command["emit-workflow"].map {
            try emitCompositeWorkflowStep(
                AutomationCompositeStep(title: "Remove \(existing.kind.title) \(id)", change: .annotations(updated.annotations)),
                to: $0
            )
        }

        let ordered = try updated.placedAnnotations().map(annotationPayload)
        var response: [String: Any] = [
            "path": url.path,
            "removedID": id,
            "annotations": ordered,
            "project": try json(updated),
        ]
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    // MARK: - Parsing & Formatting Helpers

    private static func checkStyleOptions(_ command: Invocation, for kind: CompositeAnnotationKind) throws {
        if command["fill-opacity"] != nil, kind != .highlight {
            throw CLIError.usage("--fill-opacity is only valid for highlight annotations.")
        }
        if command["stroke-width"] != nil, kind == .step {
            throw CLIError.usage("--stroke-width is not used by step annotations.")
        }
    }

    private static func checkAnnotationLength(from start: Double, to end: Double) throws {
        let shortest = CompositeAnnotation.minimumDurationSeconds
        guard end - start >= shortest - 1e-9 else {
            throw CLIError.usage("--end (\(end)) must be at least \(shortest) seconds after the start (\(start)).")
        }
    }

    private static func checkAnnotationRect(_ rect: CompositeRect, _ command: Invocation) throws {
        guard command["from"] == nil, command["to"] == nil else {
            throw CLIError.usage("Use either --rect or --from and --to, not both.")
        }
        let smallest = CompositeAnnotation.minimumSizeFraction
        guard CompositeProject.isValidNormalizedRect(rect), rect.width >= smallest, rect.height >= smallest else {
            throw CLIError.usage("--rect must be X,Y,W,H within 0...1, with W and H at least \(smallest) (X+W <= 1, Y+H <= 1).")
        }
    }

    private static func checkArrowLength(_ arrow: CompositeAnnotation) throws {
        let from = arrow.effectiveArrowStart, to = arrow.effectiveArrowEnd
        guard abs(from.x - to.x) > 1e-6 || abs(from.y - to.y) > 1e-6 else {
            throw CLIError.usage("An arrow's --from and --to must be different points.")
        }
    }

    private static func parseAnnotationKind(_ raw: String) throws -> CompositeAnnotationKind {
        guard let kind = CompositeAnnotationKind(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
            throw CLIError.usage("--kind must be one of highlight, arrow, step.")
        }
        return kind
    }

    private static func parseNormalizedPoint(_ raw: String, label: String) throws -> CompositePoint {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2,
              let x = Double(parts[0]), x.isFinite, (0.0...1.0).contains(x),
              let y = Double(parts[1]), y.isFinite, (0.0...1.0).contains(y) else {
            throw CLIError.usage("--\(label) must be X,Y with finite numbers within 0...1.")
        }
        return CompositePoint(x: x, y: y)
    }

    private static func resolveAnnotationAnchor(
        anchorArg: String?,
        sourceArg: String?,
        in project: CompositeProject,
        defaultTime: Double
    ) throws -> CompositeAnnotationAnchor {
        let mode = anchorArg?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let mode, mode != "source", mode != "canvas" {
            throw CLIError.usage("--anchor must be source or canvas.")
        }
        if mode == "canvas" {
            if sourceArg != nil {
                throw CLIError.usage("--source cannot be combined with --anchor canvas.")
            }
            return .canvas
        }
        if let sourceID = sourceArg {
            guard let source = project.source(forID: sourceID) else {
                throw CLIError.usage("Unknown source id '\(sourceID)'.")
            }
            guard source.role.isVisual else {
                throw CLIError.usage("Source '\(sourceID)' is audio-only and cannot anchor a visual annotation.")
            }
            return .source(sourceID: sourceID)
        }
        if let defaultSource = project.defaultFocusSourceID(at: defaultTime)
            ?? project.sources.first(where: \.role.isVisual)?.id {
            return .source(sourceID: defaultSource)
        }
        if mode == "source" {
            throw CLIError.usage("Project has no visual sources to anchor to; pass --anchor canvas or add a visual source.")
        }
        return .canvas
    }

    private static func annotationPayload(_ placed: CompositePlacedAnnotation) throws -> [String: Any] {
        let annotation = placed.annotation
        let anchorObject: [String: Any]
        switch annotation.anchor {
        case .canvas:
            anchorObject = ["kind": "canvas"]
        case let .source(sourceID):
            anchorObject = ["kind": "source", "sourceID": sourceID]
        }

        let timingObject: [String: Any] = [
            "startSeconds": annotation.startSeconds,
            "endSeconds": annotation.endSeconds,
            "durationSeconds": annotation.durationSeconds,
            "masterStartSeconds": placed.startSeconds,
            "masterEndSeconds": placed.endSeconds,
            "fadeInSeconds": annotation.fadeInSeconds,
            "fadeOutSeconds": annotation.fadeOutSeconds,
        ]

        let styleObject: [String: Any] = [
            "colorHex": annotation.style.colorHex,
            "strokeWidthFraction": annotation.style.strokeWidthFraction,
            "fillOpacity": annotation.style.fillOpacity,
            "revision": annotation.style.revision,
        ]

        var row: [String: Any] = [
            "id": annotation.id,
            "kind": annotation.kind.rawValue,
            "timing": timingObject,
            "anchor": anchorObject,
            "rect": try json(annotation.rect),
            "text": annotation.trimmedLabel ?? NSNull(),
            "style": styleObject,
            "shown": placed.isShown,
        ]
        if let stepNumber = placed.stepNumber {
            row["stepNumber"] = stepNumber
        }
        if annotation.kind == .arrow {
            row["arrowStart"] = try json(annotation.effectiveArrowStart)
            row["arrowEnd"] = try json(annotation.effectiveArrowEnd)
        }
        return row
    }
}
