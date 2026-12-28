import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import Darwin
import Foundation
import ImageIO
import LuttyCore
import UniformTypeIdentifiers
import LuttyComposite
import LuttyProject
import LuttyWorkflow

enum CompositeCommands {
    static func run(_ command: Invocation, workspace: String?) async throws -> Any {
        switch command.command.id {
        case "composite layouts":
            return try layouts(command)
        case "composite layout inspect":
            return try layoutInspect(command)
        case "composite layout slot set":
            return try layoutSlotSet(command)
        case "composite layout order":
            return try layoutOrder(command)
        case "composite layout part add":
            return try layoutPartAdd(command)
        case "composite layout part remove":
            return try layoutPartRemove(command)
        case "composite layout style list":
            return try layoutStyleList(command)
        case "composite layout style apply":
            return try layoutStyleApply(command)
        case "composite theme list":
            return try CompositeThemeCommands.list()
        case "composite theme show":
            return try CompositeThemeCommands.show(command)
        case "composite theme save":
            return try CompositeThemeCommands.save(command, workspace: workspace)
        case "composite theme rename":
            return try CompositeThemeCommands.rename(command)
        case "composite theme remove":
            return try CompositeThemeCommands.remove(command)
        case "composite theme apply":
            return try await CompositeThemeCommands.apply(command, workspace: workspace)
        case "composite regions detect":
            return try await regionsDetect(command)
        case "composite regions list":
            return try await regionsList(command)
        case "composite cover set":
            return try await setCovers(command, workspace: workspace)
        case "composite regions set":
            return try await regionsSet(command)
        case "composite annotation list":
            return try annotationList(command)
        case "composite annotation add":
            return try annotationAdd(command)
        case "composite annotation edit":
            return try annotationEdit(command)
        case "composite annotation remove":
            return try annotationRemove(command)
        case "composite chapter list":
            return try await chapterList(command, workspace: workspace)
        case "composite chapter add":
            return try await chapterAdd(command, workspace: workspace)
        case "composite chapter rename":
            return try await chapterRename(command, workspace: workspace)
        case "composite chapter remove":
            return try await chapterRemove(command, workspace: workspace)
        case "composite new":
            return try await newProject(command)
        case "composite draft":
            return try await draftProject(command)
        case "composite source":
            return try await mutateSource(command)
        case "composite sources add-selection":
            return try await sourcesAddSelection(command, workspace: workspace)
        case "composite scene":
            return try await mutateScene(command, workspace: workspace)
        case "composite audio":
            return try mutateAudio(command)
        case "composite output":
            return try mutateOutput(command)
        case "composite plan":
            return try await plan(command, workspace: workspace)
        case "composite frame":
            return try await frame(command, workspace: workspace)
        case "composite run":
            return try await runExport(command, workspace: workspace)
        default:
            throw CLIError.usage("Unknown composite command: \(command.command.id).")
        }
    }

    // MARK: - composite layouts

    private static func layouts(_ command: Invocation) throws -> [String: Any] {
        guard let rawProject = command["project"] else {
            return ["layouts": try json(CompositeLayout.builtIn)]
        }
        let project = try loadProject(at: rawProject).project
        var merged: [CompositeLayout] = []
        var customByID: [String: CompositeLayout] = [:]
        for custom in project.customLayouts {
            customByID[custom.id] = custom
        }
        var seen: Set<String> = []
        for builtIn in CompositeLayout.builtIn {
            if let override = customByID[builtIn.id] {
                merged.append(override)
            } else {
                merged.append(builtIn)
            }
            seen.insert(builtIn.id)
        }
        for custom in project.customLayouts where !seen.contains(custom.id) {
            merged.append(custom)
        }
        return ["layouts": try json(merged)]
    }

    // MARK: - composite layout studio commands

    private enum LayoutTarget {
        case projectScene(project: CompositeProject, url: URL, sceneIndex: Int, layout: CompositeLayout)
        case projectNamedLayout(project: CompositeProject, url: URL, layoutID: String, layout: CompositeLayout)
        case standalone(url: URL, layout: CompositeLayout)
        case builtIn(CompositeLayout)

        var layout: CompositeLayout {
            switch self {
            case let .projectScene(_, _, _, layout),
                 let .projectNamedLayout(_, _, _, layout),
                 let .standalone(_, layout),
                 let .builtIn(layout):
                return layout
            }
        }

        var path: String? {
            switch self {
            case let .projectScene(_, url, _, _),
                 let .projectNamedLayout(_, url, _, _),
                 let .standalone(url, _):
                return url.path
            case .builtIn:
                return nil
            }
        }

        var targetKind: String {
            switch self {
            case .projectScene: "project-scene"
            case .projectNamedLayout: "project-layout"
            case .standalone: "layout-file"
            case .builtIn: "built-in"
            }
        }

        var canvasSize: CGSize {
            switch self {
            case let .projectScene(project, _, _, _),
                 let .projectNamedLayout(project, _, _, _):
                return project.output.canvasSize
            case .standalone, .builtIn:
                return CGSize(width: 1920, height: 1080)
            }
        }

        var sceneID: String? {
            switch self {
            case let .projectScene(project, _, sceneIndex, _):
                return project.scenes.indices.contains(sceneIndex) ? project.scenes[sceneIndex].id : nil
            case .projectNamedLayout, .standalone, .builtIn:
                return nil
            }
        }
    }

    private static func layoutInspect(_ command: Invocation) throws -> [String: Any] {
        let aspect = try parseOptionalAspectClass(command["aspect"])
        let target = try loadLayoutTarget(
            rawPath: command.arguments[0],
            sceneID: command["scene"],
            layoutID: command["layout"],
            allowBuiltInFallback: true
        )
        let layout = target.layout
        let activeSlots: [CompositeSlot]
        if let aspect, let variant = layout.aspectVariants?[aspect], !variant.isEmpty {
            activeSlots = variant
        } else {
            activeSlots = layout.slots
        }
        var response: [String: Any] = [
            "targetKind": target.targetKind,
            "layoutID": layout.id,
            "layout": try json(layout),
            "slots": try json(activeSlots),
            "customParts": try json(layout.customParts ?? []),
            "unifiedLayerOrder": layout.unifiedLayerOrder(aspectClass: aspect),
        ]
        if let path = target.path { response["path"] = path }
        if case let .projectScene(project, _, sceneIndex, _) = target {
            response["sceneID"] = project.scenes[sceneIndex].id
        }
        if let aspect { response["aspect"] = aspect.rawValue }
        return response
    }

    private static func layoutSlotSet(_ command: Invocation) throws -> [String: Any] {
        let target = try loadLayoutTarget(
            rawPath: command.arguments[0],
            sceneID: command["scene"],
            layoutID: command["layout"],
            allowBuiltInFallback: false
        )
        let aspect = try parseOptionalAspectClass(command["aspect"])
        var layout = target.layout
        let partID = resolvedSlotOrPartID(command.arguments[1], in: layout, aspectClass: aspect)

        let isSlot = layout.slot(id: partID, aspectClass: aspect) != nil
        let isCustomPart = layout.customPart(id: partID) != nil
        guard isSlot || isCustomPart else {
            let knownSlots = layout.unifiedLayerOrder(aspectClass: aspect).joined(separator: ", ")
            throw CLIError.usage("Unknown slot or part id '\(partID)'. Available parts: \(knownSlots).")
        }

        let currentFrame: CompositeRect = if let slot = layout.slot(id: partID, aspectClass: aspect) {
            slot.frame
        } else {
            layout.customPart(id: partID)!.frame
        }
        let currentShape: CompositeSlotShape = if let slot = layout.slot(id: partID, aspectClass: aspect) {
            slot.shape
        } else {
            layout.customPart(id: partID)!.shape
        }
        let currentBorder: CompositeSlotBorder? = if let slot = layout.slot(id: partID, aspectClass: aspect) {
            slot.border
        } else {
            layout.customPart(id: partID)!.border
        }
        let currentShadow: CompositeSlotShadow? = if let slot = layout.slot(id: partID, aspectClass: aspect) {
            slot.shadow
        } else {
            layout.customPart(id: partID)!.shadow
        }
        let currentVisualBorder: VisualBorderSpec? = if let slot = layout.slot(id: partID, aspectClass: aspect) {
            slot.visualBorder
        } else {
            layout.customPart(id: partID)!.visualBorder
        }

        if command["rect"] != nil && command["quick-resize"] != nil {
            throw CLIError.usage("Use either --rect or --quick-resize, not both.")
        }
        let nextFrame: CompositeRect?
        if let rawRect = command["rect"] {
            nextFrame = try parseNormalizedRect(rawRect, label: "rect")
        } else if let rawPreset = command["quick-resize"] {
            let preset = try parseQuickResizePreset(rawPreset)
            nextFrame = CompositeLayoutGeometry.rect(
                for: preset,
                currentFrame: currentFrame,
                canvasSize: target.canvasSize
            )
        } else {
            nextFrame = nil
        }

        let nextShape = try parseOptionalShape(command, existing: currentShape)
        let nextFit = try command["fit"].map(parseSlotFit)
        let nextOpacity = try command["opacity"].map { try command.number($0, in: 0...1, label: "opacity") }
        let nextBackdrop = try command["backdrop"].map(parseBackdropStyle)
        let borderUpdate = try parseSolidBorderUpdate(command, existing: currentBorder)
        let shadowUpdate = try parseShadowUpdate(command, existing: currentShadow)
        let visualBorderUpdate = try parseVisualBorderUpdate(command, existing: currentVisualBorder)
        let nextMirror = try command["mirror"].map { try parseCLIBool($0, option: "mirror", command: command) }
        let nextZIndex = try command["z-index"].map { try command.integer($0, in: -10_000...10_000, label: "z-index") }
        let nextOrder = try command["order"].map { try command.choice($0.lowercased(), from: ["front", "forward", "backward", "back"], label: "order") }
        let nextLock = try command["lock"].map { try parseCLIBool($0, option: "lock", command: command) }
        let nextHide = try command["hide"].map { try parseCLIBool($0, option: "hide", command: command) }

        let clearsStyleID = nextShape != nil
            || nextOpacity != nil
            || nextBackdrop != nil
            || borderUpdate != nil
            || shadowUpdate != nil
            || visualBorderUpdate != nil

        if isSlot {
            layout = layout.updatingSlot(id: partID, aspectClass: aspect) { slot in
                if let nextFrame { slot.frame = nextFrame }
                if let nextShape { slot.shape = nextShape }
                if let nextFit { slot.fit = nextFit }
                if let nextOpacity { slot.opacity = nextOpacity }
                if let nextBackdrop { slot.backdropStyle = nextBackdrop }
                if let borderUpdate { slot.border = borderUpdate.value }
                if let shadowUpdate {
                    slot.shadow = shadowUpdate.value
                    slot.hasShadow = shadowUpdate.value != nil
                }
                if let visualBorderUpdate { slot.visualBorder = visualBorderUpdate.value }
                if clearsStyleID { slot.styleID = nil }
                if let nextMirror { slot.isMirrored = nextMirror }
                if let nextZIndex { slot.zOrder = nextZIndex }
                if let nextLock { slot.isLocked = nextLock }
                if let nextHide { slot.isHidden = nextHide }
            }
        } else {
            layout = layout.updatingCustomPart(id: partID) { part in
                if let nextFrame { part.frame = nextFrame }
                if let nextShape { part.shape = nextShape }
                if let nextFit { part.fit = nextFit }
                if let nextOpacity { part.opacity = nextOpacity }
                if let nextBackdrop { part.backdropStyle = nextBackdrop }
                if let borderUpdate { part.border = borderUpdate.value }
                if let shadowUpdate { part.shadow = shadowUpdate.value }
                if let visualBorderUpdate { part.visualBorder = visualBorderUpdate.value }
                if clearsStyleID { part.styleID = nil }
                if let nextMirror { part.isMirrored = nextMirror }
                if let nextZIndex { part.zOrder = nextZIndex }
                if let nextLock { part.isLocked = nextLock }
                if let nextHide { part.isHidden = nextHide }
            }
        }

        if let nextOrder {
            layout = applyLayerOrderAction(nextOrder, to: partID, in: layout, aspectClass: aspect)
        }

        let updatedProject = try saveLayoutTarget(target, updated: layout)
        let workflowPath = try command["emit-workflow"].map {
            try emitCompositeWorkflowStep(
                AutomationCompositeStep(title: "Edit Layout Part \(partID)", change: .layoutStudio(layout, sceneID: target.sceneID)),
                to: $0
            )
        }

        var response: [String: Any] = [
            "path": target.path ?? "",
            "targetKind": target.targetKind,
            "partID": partID,
            "layout": try json(layout),
            "unifiedLayerOrder": layout.unifiedLayerOrder(aspectClass: aspect),
        ]
        if let updatedSlot = layout.slot(id: partID, aspectClass: aspect) {
            response["slot"] = try json(updatedSlot)
        } else if let updatedPart = layout.customPart(id: partID) {
            response["part"] = try json(updatedPart)
        }
        if let updatedProject { response["project"] = try json(updatedProject) }
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    private static func layoutOrder(_ command: Invocation) throws -> [String: Any] {
        let target = try loadLayoutTarget(
            rawPath: command.arguments[0],
            sceneID: command["scene"],
            layoutID: command["layout"],
            allowBuiltInFallback: false
        )
        let action = try command.choice(
            command.arguments[2].lowercased(),
            from: ["front", "forward", "backward", "back"],
            label: "order"
        )
        let aspect = try parseOptionalAspectClass(command["aspect"])
        var layout = target.layout
        let partID = resolvedSlotOrPartID(command.arguments[1], in: layout, aspectClass: aspect)

        guard layout.slot(id: partID, aspectClass: aspect) != nil || layout.customPart(id: partID) != nil else {
            let known = layout.unifiedLayerOrder(aspectClass: aspect).joined(separator: ", ")
            throw CLIError.usage("Unknown slot or part id '\(partID)'. Available parts: \(known).")
        }

        layout = applyLayerOrderAction(action, to: partID, in: layout, aspectClass: aspect)
        let updatedProject = try saveLayoutTarget(target, updated: layout)
        let actionTitle: String = switch action {
        case "front": "Bring to Front"
        case "forward": "Bring Forward"
        case "backward": "Send Backward"
        default: "Send to Back"
        }
        let workflowPath = try command["emit-workflow"].map {
            try emitCompositeWorkflowStep(
                AutomationCompositeStep(title: "\(actionTitle) \(partID)", change: .layoutStudio(layout, sceneID: target.sceneID)),
                to: $0
            )
        }

        var response: [String: Any] = [
            "path": target.path ?? "",
            "targetKind": target.targetKind,
            "partID": partID,
            "action": action,
            "layout": try json(layout),
            "unifiedLayerOrder": layout.unifiedLayerOrder(aspectClass: aspect),
        ]
        if let updatedProject { response["project"] = try json(updatedProject) }
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    private static func layoutPartAdd(_ command: Invocation) throws -> [String: Any] {
        let target = try loadLayoutTarget(
            rawPath: command.arguments[0],
            sceneID: command["scene"],
            layoutID: command["layout"],
            allowBuiltInFallback: false
        )
        guard let rawKind = command["kind"] else {
            throw CLIError.usage("--kind image|text is required.")
        }
        let kind = try command.choice(rawKind.lowercased(), from: ["image", "text"], label: "kind")
        var layout = target.layout

        var usedIDs = Set(layout.slots.map(\.id))
        if let variants = layout.aspectVariants {
            for variant in variants.values {
                usedIDs.formUnion(variant.map(\.id))
            }
        }
        if let existingParts = layout.customParts {
            usedIDs.formUnion(existingParts.map(\.id))
        }

        let partID: String
        if let requestedID = command["id"] {
            let trimmed = requestedID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CLIError.usage("--id must not be empty.") }
            guard !usedIDs.contains(trimmed) else {
                throw CLIError.usage("A slot or custom part with id '\(trimmed)' already exists.")
            }
            partID = trimmed
        } else {
            var counter = 1
            while usedIDs.contains("\(kind)-\(counter)") { counter += 1 }
            partID = "\(kind)-\(counter)"
        }

        let importAsset = command["import-asset"] != nil
        let content: CompositeOverlayPart.Content
        let defaultName: String
        let defaultFrame: CompositeRect
        if kind == "image" {
            guard let rawImagePath = command["path"] else {
                throw CLIError.usage("--path PATH is required for --kind image.")
            }
            let resolvedPath = WorkspaceState.path(rawImagePath)
            try requireReadableFile(resolvedPath)
            let storedPath: String
            if importAsset {
                storedPath = try RecordLayoutAssetStore.importBorderImage(from: URL(fileURLWithPath: resolvedPath))
            } else {
                storedPath = resolvedPath
            }
            let fit = try command["fit"].map(parseSlotFit) ?? .fit
            content = .image(path: storedPath, fit: fit)
            defaultName = URL(fileURLWithPath: resolvedPath).deletingPathExtension().lastPathComponent
            defaultFrame = CompositeRect(x: 0.72, y: 0.05, width: 0.22, height: 0.22)
        } else {
            guard let rawText = command["text"], !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError.usage("--text TEXT is required for --kind text.")
            }
            var fontName = command["font"] ?? "HelveticaNeue-Bold"
            var storedFontPath: String?
            if let rawFontPath = command["font-path"] {
                let resolvedFont = WorkspaceState.path(rawFontPath)
                try requireReadableFile(resolvedFont)
                let fontURL = URL(fileURLWithPath: resolvedFont)
                if importAsset {
                    let imported = try RecordLayoutAssetStore.importFont(from: fontURL)
                    storedFontPath = imported.relativePath
                    if command["font"] == nil, let psName = imported.postScriptName {
                        fontName = psName
                    }
                } else {
                    _ = RecordLayoutAssetStore.registerFontIfNeeded(at: fontURL)
                    storedFontPath = resolvedFont
                    if command["font"] == nil {
                        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor] ?? []
                        if let psName = descriptors.compactMap({
                            CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String
                        }).first, !psName.isEmpty {
                            fontName = psName
                        }
                    }
                }
            }
            let fontScale = try command["font-scale"].map { try command.number($0, in: 0.01...1.0, label: "font-scale") } ?? 0.36
            let textColor = try command["text-color"].map { try parseCLIHexColor($0, option: "text-color", command: command, withHash: true) } ?? "#FFFFFF"
            let alignRaw = try command["align"].map { try command.choice($0.lowercased(), from: ["left", "center", "right"], label: "align") } ?? "center"
            let alignment = TextOverlay.Alignment(rawValue: alignRaw) ?? .center
            let bgColor = try command["bg-color"].map { try parseCLIHexColor($0, option: "bg-color", command: command, withHash: true) }
            let bgCorner = try command["bg-corner"].map { try command.number($0, in: 0...0.5, label: "bg-corner") } ?? 0.20
            let padding = try command["padding"].map { try command.number($0, in: 0...0.45, label: "padding") } ?? 0.16
            let spec = CompositeOverlayTextSpec(
                text: rawText,
                fontName: fontName,
                fontAssetPath: storedFontPath,
                fontScale: fontScale,
                fontWeight: command["font-weight"],
                textColorHex: textColor,
                alignment: alignment,
                backgroundHex: bgColor,
                backgroundCornerFraction: bgCorner,
                paddingFraction: padding
            )
            content = .text(spec)
            defaultName = "Text Overlay"
            defaultFrame = CompositeRect(x: 0.06, y: 0.80, width: 0.34, height: 0.12)
        }

        let frame = try command["rect"].map { try parseNormalizedRect($0, label: "rect") } ?? defaultFrame
        let shape = try parseOptionalShape(command, existing: .rectangle) ?? .rectangle
        let maxZ = max(
            layout.slots.map(\.zOrder).max() ?? 0,
            layout.customParts?.map(\.zOrder).max() ?? 0
        )
        let zOrder = try command["z-index"].map { try command.integer($0, in: -10_000...10_000, label: "z-index") } ?? (maxZ + 1)
        let opacity = try command["opacity"].map { try command.number($0, in: 0...1, label: "opacity") } ?? 1.0
        let backdrop = try command["backdrop"].map(parseBackdropStyle) ?? .none
        let border = try parseSolidBorderUpdate(command, existing: nil)?.value
        let shadow = try parseShadowUpdate(command, existing: nil)?.value
        let visualBorder = try parseVisualBorderUpdate(command, existing: nil)?.value
        let mirrored = try command["mirror"].map { try parseCLIBool($0, option: "mirror", command: command) } ?? false
        let locked = try command["lock"].map { try parseCLIBool($0, option: "lock", command: command) } ?? false
        let hidden = try command["hide"].map { try parseCLIBool($0, option: "hide", command: command) } ?? false

        let part = CompositeOverlayPart(
            id: partID,
            name: command["name"] ?? defaultName,
            content: content,
            frame: frame,
            shape: shape,
            zOrder: zOrder,
            opacity: opacity,
            border: border,
            shadow: shadow,
            visualBorder: visualBorder,
            backdropStyle: backdrop,
            styleID: nil,
            isMirrored: mirrored,
            isLocked: locked,
            isHidden: hidden
        )

        layout = layout.addingCustomPart(part)
        if let styleID = command["style"] {
            let style = try resolvePartStyle(id: styleID, stylesFile: command["styles-file"])
            layout = layout.applyingStyle(style, to: partID)
        }

        let updatedProject = try saveLayoutTarget(target, updated: layout)
        let workflowPath = try command["emit-workflow"].map {
            try emitCompositeWorkflowStep(
                AutomationCompositeStep(title: "Add \(kind.capitalized) Overlay \(partID)", change: .layoutStudio(layout, sceneID: target.sceneID)),
                to: $0
            )
        }

        var response: [String: Any] = [
            "path": target.path ?? "",
            "targetKind": target.targetKind,
            "partID": partID,
            "part": try json(layout.customPart(id: partID) ?? part),
            "layout": try json(layout),
            "unifiedLayerOrder": layout.unifiedLayerOrder(),
        ]
        if let updatedProject { response["project"] = try json(updatedProject) }
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    private static func layoutPartRemove(_ command: Invocation) throws -> [String: Any] {
        let target = try loadLayoutTarget(
            rawPath: command.arguments[0],
            sceneID: command["scene"],
            layoutID: command["layout"],
            allowBuiltInFallback: false
        )
        let partID = command.arguments[1]
        var layout = target.layout
        guard layout.customPart(id: partID) != nil else {
            throw CLIError.usage("Unknown custom overlay part id '\(partID)'.")
        }
        layout = layout.removingCustomPart(id: partID)
        let updatedProject = try saveLayoutTarget(target, updated: layout)
        let workflowPath = try command["emit-workflow"].map {
            try emitCompositeWorkflowStep(
                AutomationCompositeStep(title: "Remove Overlay \(partID)", change: .layoutStudio(layout, sceneID: target.sceneID)),
                to: $0
            )
        }

        var response: [String: Any] = [
            "path": target.path ?? "",
            "targetKind": target.targetKind,
            "removedPartID": partID,
            "layout": try json(layout),
            "unifiedLayerOrder": layout.unifiedLayerOrder(),
        ]
        if let updatedProject { response["project"] = try json(updatedProject) }
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    private static func layoutStyleList(_ command: Invocation) throws -> [String: Any] {
        let stylesURL = command["styles-file"].map { URL(fileURLWithPath: WorkspaceState.path($0)) }
        let userStyles: [RecordPartStyle]
        do {
            userStyles = try RecordLayoutAssetStore.loadUserStyles(from: stylesURL)
        } catch {
            throw CLIError.failed("E_INVALID", "Could not load user part styles: \(error.localizedDescription)")
        }
        let builtIn = RecordPartStyle.builtIn
        let combined = builtIn + userStyles
        let borders: [[String: Any]] = RecordBuiltInBorders.catalog.map { item in
            ["id": item.id, "title": item.title, "isCircular": item.isCircular]
        }
        return [
            "builtIn": try json(builtIn),
            "user": try json(userStyles),
            "styles": try json(combined),
            "builtInBorders": borders,
        ]
    }

    private static func layoutStyleApply(_ command: Invocation) throws -> [String: Any] {
        let target = try loadLayoutTarget(
            rawPath: command.arguments[0],
            sceneID: command["scene"],
            layoutID: command["layout"],
            allowBuiltInFallback: false
        )
        let styleID = command.arguments[2]
        let aspect = try parseOptionalAspectClass(command["aspect"])
        var layout = target.layout
        let partID = resolvedSlotOrPartID(command.arguments[1], in: layout, aspectClass: aspect)

        guard layout.slot(id: partID, aspectClass: aspect) != nil || layout.customPart(id: partID) != nil else {
            let known = layout.unifiedLayerOrder(aspectClass: aspect).joined(separator: ", ")
            throw CLIError.usage("Unknown slot or part id '\(partID)'. Available parts: \(known).")
        }

        let style = try resolvePartStyle(id: styleID, stylesFile: command["styles-file"])
        layout = layout.applyingStyle(style, to: partID, aspectClass: aspect)
        let updatedProject = try saveLayoutTarget(target, updated: layout)
        let workflowPath = try command["emit-workflow"].map {
            try emitCompositeWorkflowStep(
                AutomationCompositeStep(
                    title: "Apply Style \(style.name)",
                    change: .partStyle(targetID: partID, style: style, sceneID: target.sceneID)
                ),
                to: $0
            )
        }

        var response: [String: Any] = [
            "path": target.path ?? "",
            "targetKind": target.targetKind,
            "partID": partID,
            "style": try json(style),
            "layout": try json(layout),
            "unifiedLayerOrder": layout.unifiedLayerOrder(aspectClass: aspect),
        ]
        if let updatedProject { response["project"] = try json(updatedProject) }
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    // MARK: - Layout Studio Parsing & Persistence Helpers

    private struct OptionalUpdate<T> {
        let value: T?
    }

    private static func loadLayoutTarget(
        rawPath: String,
        sceneID: String?,
        layoutID: String?,
        allowBuiltInFallback: Bool
    ) throws -> LayoutTarget {
        let resolvedPath = WorkspaceState.path(rawPath)
        if !FileManager.default.fileExists(atPath: resolvedPath) {
            if allowBuiltInFallback, let builtIn = CompositeLayout.builtIn(id: rawPath) {
                return .builtIn(builtIn)
            }
            throw CLIError.failed("E_IO", "Layout or Composite project file not found: \(resolvedPath).")
        }
        let url = URL(fileURLWithPath: resolvedPath)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw CLIError.failed("E_IO", "Could not read '\(resolvedPath)': \(error.localizedDescription)")
        }

        guard let rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIError.failed("E_INVALID", "File '\(resolvedPath)' is not a valid JSON object.")
        }

        let looksLikeProject = rawObject["scenes"] != nil || rawObject["sources"] != nil || rawObject["output"] != nil
        if looksLikeProject {
            let (project, _) = try loadProject(at: resolvedPath)
            if let sceneID {
                guard let idx = project.scenes.firstIndex(where: { $0.id == sceneID }) else {
                    throw CLIError.usage("Unknown scene id '\(sceneID)'.")
                }
                let baseLayout = project.scenes[idx].customLayout
                    ?? project.layout(forID: project.scenes[idx].layoutID)
                    ?? CompositeLayout.builtIn[0]
                return .projectScene(project: project, url: url, sceneIndex: idx, layout: baseLayout)
            }
            if let layoutID {
                guard let found = project.layout(forID: layoutID) else {
                    throw CLIError.usage("Unknown layout '\(layoutID)'.")
                }
                return .projectNamedLayout(project: project, url: url, layoutID: layoutID, layout: found)
            }
            guard !project.scenes.isEmpty else {
                throw CLIError.failed("E_INVALID", "Composite project has no scenes to inspect or edit.")
            }
            let baseLayout = project.scenes[0].customLayout
                ?? project.layout(forID: project.scenes[0].layoutID)
                ?? CompositeLayout.builtIn[0]
            return .projectScene(project: project, url: url, sceneIndex: 0, layout: baseLayout)
        }

        if sceneID != nil || layoutID != nil {
            throw CLIError.usage("--scene and --layout apply only to Composite project files, not standalone layout JSON files.")
        }
        let layout: CompositeLayout
        do {
            layout = try JSONDecoder().decode(CompositeLayout.self, from: data)
            try layout.validate()
        } catch {
            throw CLIError.failed("E_INVALID", "Invalid CompositeLayout JSON: \(error.localizedDescription)")
        }
        return .standalone(url: url, layout: layout)
    }

    private static func saveLayoutTarget(_ target: LayoutTarget, updated: CompositeLayout) throws -> CompositeProject? {
        do {
            try updated.validate()
        } catch {
            throw CLIError.failed("E_INVALID", error.localizedDescription)
        }

        switch target {
        case .projectScene(var project, let url, let sceneIndex, _):
            project.scenes[sceneIndex].customLayout = updated
            if let idx = project.customLayouts.firstIndex(where: { $0.id == updated.id }) {
                project.customLayouts[idx] = updated
            } else if CompositeLayout.builtIn(id: updated.id) == nil {
                project.customLayouts.append(updated)
            }
            try saveProject(project, to: url)
            return project

        case .projectNamedLayout(var project, let url, let layoutID, _):
            if let idx = project.customLayouts.firstIndex(where: { $0.id == updated.id }) {
                project.customLayouts[idx] = updated
            } else {
                project.customLayouts.append(updated)
            }
            for idx in project.scenes.indices {
                if project.scenes[idx].layoutID == layoutID,
                   project.scenes[idx].customLayout == nil || project.scenes[idx].customLayout?.id == layoutID {
                    project.scenes[idx].customLayout = updated
                }
            }
            try saveProject(project, to: url)
            return project

        case let .standalone(url, _):
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            do {
                var data = try encoder.encode(updated)
                data.append(0x0A)
                try data.write(to: url, options: .atomic)
            } catch {
                throw CLIError.failed("E_IO", "Could not save layout JSON to '\(url.path)': \(error.localizedDescription)")
            }
            return nil

        case .builtIn:
            throw CLIError.usage("Cannot modify a built-in layout directly; pass a project or layout JSON file.")
        }
    }

    static func emitCompositeWorkflowStep(_ step: AutomationCompositeStep, to rawPath: String) throws -> String {
        try emitCompositeWorkflowSteps([step], to: rawPath)
    }

    static func emitCompositeWorkflowSteps(_ steps: [AutomationCompositeStep], to rawPath: String) throws -> String {
        let url = URL(fileURLWithPath: WorkspaceState.path(rawPath))
        let workflow: AutomationWorkflow
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                let data = try Data(contentsOf: url)
                let existing = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
                workflow = AutomationWorkflow(
                    id: existing.id,
                    name: existing.name,
                    steps: existing.steps,
                    unify: existing.unify,
                    audioMatch: existing.audioMatch,
                    composite: existing.composite + steps
                )
            } catch {
                throw CLIError.failed("E_AUTOMATION", "Could not append to workflow '\(url.path)': \(error.localizedDescription)")
            }
        } else {
            let name = url.deletingPathExtension().lastPathComponent
            workflow = AutomationWorkflow(
                name: name.isEmpty ? "Composite Workflow" : name,
                composite: steps
            )
        }
        do {
            try workflow.validate()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            var data = try encoder.encode(workflow)
            data.append(0x0A)
            try data.write(to: url, options: .atomic)
        } catch {
            throw CLIError.failed("E_AUTOMATION", "Could not write workflow '\(url.path)': \(error.localizedDescription)")
        }
        return url.path
    }

    private static func applyLayerOrderAction(
        _ action: String,
        to partID: String,
        in layout: CompositeLayout,
        aspectClass: CompositeAspectClass?
    ) -> CompositeLayout {
        switch action {
        case "front": layout.bringingToFront(id: partID, aspectClass: aspectClass)
        case "forward": layout.bringingForward(id: partID, aspectClass: aspectClass)
        case "backward": layout.sendingBackward(id: partID, aspectClass: aspectClass)
        default: layout.sendingToBack(id: partID, aspectClass: aspectClass)
        }
    }

    private static func resolvePartStyle(id styleID: String, stylesFile: String?) throws -> RecordPartStyle {
        let stylesURL = stylesFile.map { URL(fileURLWithPath: WorkspaceState.path($0)) }
        let userStyles: [RecordPartStyle]
        do {
            userStyles = try RecordLayoutAssetStore.loadUserStyles(from: stylesURL)
        } catch {
            throw CLIError.failed("E_INVALID", "Could not load user part styles: \(error.localizedDescription)")
        }
        if let userMatch = userStyles.first(where: { $0.id == styleID }) {
            return userMatch
        }
        if let builtInMatch = RecordPartStyle.builtIn(id: styleID) {
            return builtInMatch
        }
        let available = (RecordPartStyle.builtIn + userStyles).map(\.id).joined(separator: ", ")
        throw CLIError.usage("Unknown style '\(styleID)'. Available styles: \(available).")
    }

    private static func parseOptionalAspectClass(_ raw: String?) throws -> CompositeAspectClass? {
        guard let raw else { return nil }
        guard let aspect = CompositeAspectClass(rawValue: raw.lowercased()) else {
            throw CLIError.usage("--aspect must be one of landscape, portrait, square.")
        }
        return aspect
    }

    private static func resolvedSlotOrPartID(
        _ rawID: String,
        in layout: CompositeLayout,
        aspectClass: CompositeAspectClass?
    ) -> String {
        if layout.slot(id: rawID, aspectClass: aspectClass) != nil || layout.customPart(id: rawID) != nil {
            return rawID
        }
        if rawID.lowercased() == "content", layout.slot(id: "secondary", aspectClass: aspectClass) != nil {
            return "secondary"
        }
        return rawID
    }

    private static func parseOptionalFocusRegion(_ raw: String?) throws -> OptionalUpdate<CompositeRect>? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == "none" || trimmed.lowercased() == "clear" {
            return OptionalUpdate(value: nil)
        }
        let rect = try parseNormalizedRect(trimmed, label: "focus-region")
        guard rect.x >= 0, rect.y >= 0,
              rect.width > 0, rect.height > 0,
              rect.x + rect.width <= 1.0 + 1e-9,
              rect.y + rect.height <= 1.0 + 1e-9 else {
            throw CLIError.usage(
                "--focus-region must be X,Y,W,H within 0...1 with positive width and height (X+W <= 1, Y+H <= 1), or clear."
            )
        }
        return OptionalUpdate(value: rect)
    }

    static func parseNormalizedRect(_ raw: String, label: String) throws -> CompositeRect {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 4,
              let x = Double(parts[0]), x.isFinite,
              let y = Double(parts[1]), y.isFinite,
              let w = Double(parts[2]), w.isFinite, w >= 0,
              let h = Double(parts[3]), h.isFinite, h >= 0 else {
            throw CLIError.usage("--\(label) must be X,Y,W,H with finite numbers and non-negative width and height.")
        }
        return CompositeRect(x: x, y: y, width: w, height: h)
    }

    private static func parseQuickResizePreset(_ raw: String) throws -> CompositeQuickResizePreset {
        switch raw.lowercased() {
        case "fill-canvas", "fill": return .fillCanvas
        case "fit-inside", "fit": return .fitInsideCanvas()
        case "half-left": return .halfLeft
        case "half-right": return .halfRight
        case "top-half": return .topHalf
        case "bottom-half": return .bottomHalf
        case "left-third": return .leftThird
        case "right-two-thirds": return .rightTwoThirds
        case "quarter-tl": return .quarterCorner(.topLeft)
        case "quarter-tr": return .quarterCorner(.topRight)
        case "quarter-bl": return .quarterCorner(.bottomLeft)
        case "quarter-br": return .quarterCorner(.bottomRight)
        case "pip-small-tl": return .pip(.small, .topLeft)
        case "pip-small-tr": return .pip(.small, .topRight)
        case "pip-small-bl": return .pip(.small, .bottomLeft)
        case "pip-small-br": return .pip(.small, .bottomRight)
        case "pip-medium-tl": return .pip(.medium, .topLeft)
        case "pip-medium-tr": return .pip(.medium, .topRight)
        case "pip-medium-bl": return .pip(.medium, .bottomLeft)
        case "pip-medium-br": return .pip(.medium, .bottomRight)
        case "pip-large-tl": return .pip(.large, .topLeft)
        case "pip-large-tr": return .pip(.large, .topRight)
        case "pip-large-bl": return .pip(.large, .bottomLeft)
        case "pip-large-br": return .pip(.large, .bottomRight)
        case "center-h", "center-horizontally": return .centerHorizontally
        case "center-v", "center-vertically": return .centerVertically
        default:
            throw CLIError.usage("Unknown --quick-resize preset '\(raw)'.")
        }
    }

    private static func parseOptionalShape(_ command: Invocation, existing: CompositeSlotShape) throws -> CompositeSlotShape? {
        let rawShape = command["shape"]
        let rawCorner = command["corner-fraction"]
        guard rawShape != nil || rawCorner != nil else { return nil }

        let parsedCorner = try rawCorner.map { try command.number($0, in: 0...0.5, label: "corner-fraction") }
        guard let rawShape else {
            if let parsedCorner {
                switch existing {
                case .squircle:
                    return .squircle(cornerFraction: parsedCorner)
                default:
                    return .rounded(cornerFraction: parsedCorner)
                }
            }
            return nil
        }

        switch rawShape.lowercased() {
        case "rectangle", "rect":
            return .rectangle
        case "rounded":
            let defaultFraction: Double = if case let .rounded(f) = existing { f } else { 0.06 }
            return .rounded(cornerFraction: parsedCorner ?? defaultFraction)
        case "circle":
            return .circle
        case "squircle":
            let defaultFraction: Double = if case let .squircle(f) = existing { f } else { CompositeSlotShape.defaultSquircleCornerFraction }
            return .squircle(cornerFraction: parsedCorner ?? defaultFraction)
        case "ellipse", "oval":
            return .ellipse
        case "pill", "capsule":
            return .pill
        default:
            throw CLIError.usage("--shape must be one of rectangle, rounded, circle, squircle, ellipse, pill.")
        }
    }

    private static func parseSlotFit(_ raw: String) throws -> CompositeSlotFit {
        guard let fit = CompositeSlotFit(rawValue: raw.lowercased()) else {
            throw CLIError.usage("--fit must be fill or fit.")
        }
        return fit
    }

    private static func parseBackdropStyle(_ raw: String) throws -> CompositeBackdropStyle {
        switch raw.lowercased() {
        case "none": return .none
        case "frostedglass", "frosted-glass", "glass": return .frostedGlass
        case "darkcard", "dark-card", "card": return .darkCard
        default:
            throw CLIError.usage("--backdrop must be one of none, frosted-glass, dark-card.")
        }
    }

    private static func parseSolidBorderUpdate(
        _ command: Invocation,
        existing: CompositeSlotBorder?
    ) throws -> OptionalUpdate<CompositeSlotBorder>? {
        let rawWidth = command["border-width"]
        let rawColor = command["border-color"]
        guard rawWidth != nil || rawColor != nil else { return nil }

        if let rawColor, ["none", "clear", "off"].contains(rawColor.lowercased()) {
            return OptionalUpdate(value: nil)
        }
        let width: Double
        if let rawWidth {
            width = try command.number(rawWidth, in: 0...0.25, label: "border-width")
            if width == 0 {
                return OptionalUpdate(value: nil)
            }
        } else {
            width = existing?.widthFraction ?? 0.004
        }
        let color: String
        if let rawColor {
            color = try parseCLIHexColor(rawColor, option: "border-color", command: command, withHash: true)
        } else {
            color = existing?.colorHex ?? "#FFFFFF"
        }
        return OptionalUpdate(value: CompositeSlotBorder(widthFraction: width, colorHex: color))
    }

    private static func parseShadowUpdate(
        _ command: Invocation,
        existing: CompositeSlotShadow?
    ) throws -> OptionalUpdate<CompositeSlotShadow>? {
        let rawPreset = command["shadow"]
        let rawOpacity = command["shadow-opacity"]
        let rawBlur = command["shadow-blur"]
        let rawOffsetY = command["shadow-offset-y"]
        guard rawPreset != nil || rawOpacity != nil || rawBlur != nil || rawOffsetY != nil else { return nil }

        var shadow = existing
        if let rawPreset {
            switch rawPreset.lowercased() {
            case "off", "none":
                shadow = nil
            case "subtle":
                shadow = CompositeSlotShadow(opacity: 0.25, blurFraction: 0.012, offsetYFraction: 0.006)
            case "medium":
                shadow = CompositeSlotShadow(opacity: 0.42, blurFraction: 0.022, offsetYFraction: 0.012)
            case "deep":
                shadow = CompositeSlotShadow(opacity: 0.62, blurFraction: 0.036, offsetYFraction: 0.018)
            default:
                throw CLIError.usage("--shadow must be one of off, subtle, medium, deep.")
            }
        }
        if rawOpacity != nil || rawBlur != nil || rawOffsetY != nil {
            var base = shadow ?? CompositeSlotShadow(opacity: 0.35, blurFraction: 0.015, offsetYFraction: 0.008)
            if let rawOpacity {
                base.opacity = try command.number(rawOpacity, in: 0...1, label: "shadow-opacity")
            }
            if let rawBlur {
                base.blurFraction = try command.number(rawBlur, in: 0...0.5, label: "shadow-blur")
            }
            if let rawOffsetY {
                base.offsetYFraction = try command.number(rawOffsetY, in: -0.5...0.5, label: "shadow-offset-y")
            }
            shadow = base
        }
        return OptionalUpdate(value: shadow)
    }

    private static func parseVisualBorderUpdate(
        _ command: Invocation,
        existing: VisualBorderSpec?
    ) throws -> OptionalUpdate<VisualBorderSpec>? {
        let clearFlag = command["clear-visual-border"] != nil
        let rawImage = command["border-image"]
        let rawAsset = command["border-asset"]
        let rawInset = command["border-inset"]
        let rawScale = command["border-scale"]
        let rawOpacity = command["border-opacity"]
        let rawTint = command["border-tint"]

        guard clearFlag || rawImage != nil || rawAsset != nil || rawInset != nil
                || rawScale != nil || rawOpacity != nil || rawTint != nil else {
            return nil
        }

        if clearFlag {
            return OptionalUpdate(value: nil)
        }
        if let rawImage, ["none", "clear", "off"].contains(rawImage.lowercased()) {
            return OptionalUpdate(value: nil)
        }
        if let rawAsset, ["none", "clear", "off"].contains(rawAsset.lowercased()) {
            return OptionalUpdate(value: nil)
        }
        if rawImage != nil && rawAsset != nil {
            throw CLIError.usage("Use either --border-image or --border-asset, not both.")
        }

        var spec = existing ?? VisualBorderSpec()
        if let rawImage {
            let resolved = WorkspaceState.path(rawImage)
            try requireReadableFile(resolved)
            if command["import-asset"] != nil {
                spec.relativePath = try RecordLayoutAssetStore.importBorderImage(from: URL(fileURLWithPath: resolved))
            } else {
                spec.relativePath = resolved
            }
            spec.assetID = nil
        }
        if let rawAsset {
            guard RecordBuiltInBorders.builtInIDs.contains(rawAsset) else {
                let choices = RecordBuiltInBorders.builtInIDs.joined(separator: ", ")
                throw CLIError.usage("Unknown --border-asset '\(rawAsset)'. Built-in borders: \(choices).")
            }
            spec.assetID = rawAsset
            spec.relativePath = nil
        }
        if let rawInset {
            spec.insetFraction = try command.number(rawInset, in: VisualBorderSpec.insetRange, label: "border-inset")
        }
        if let rawScale {
            spec.scale = try command.number(rawScale, in: VisualBorderSpec.scaleRange, label: "border-scale")
        }
        if let rawOpacity {
            spec.opacity = try command.number(rawOpacity, in: VisualBorderSpec.opacityRange, label: "border-opacity")
        }
        if let rawTint {
            if ["none", "clear", "off"].contains(rawTint.lowercased()) {
                spec.tintHex = nil
            } else {
                spec.tintHex = try parseCLIHexColor(rawTint, option: "border-tint", command: command, withHash: true)
            }
        }
        if spec.isEmpty {
            throw CLIError.usage("Specify --border-image PATH or --border-asset ID when setting visual border properties.")
        }
        return OptionalUpdate(value: spec)
    }

    // MARK: - composite regions commands (Plan 81)

    private static func regionsDetect(_ command: Invocation) async throws -> [String: Any] {
        let recordingPath = WorkspaceState.path(command.arguments[0])
        try requireReadableFile(recordingPath)
        let samples = try command["samples"].map { try command.integer($0, in: 1...120, label: "samples") } ?? 8
        let force = command["force"] != nil

        let outURL: URL?
        if let rawOut = command["out"] {
            let candidate = URL(fileURLWithPath: WorkspaceState.path(rawOut))
            let parentDir = candidate.deletingLastPathComponent()
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: parentDir.path, isDirectory: &isFolder), isFolder.boolValue else {
                throw CLIError.usage("The output folder does not exist: \(parentDir.path).")
            }
            if !force {
                try Render.requireNewFile(candidate)
            } else {
                try requireNotDirectory(candidate)
            }
            outURL = candidate
        } else {
            outURL = nil
        }

        let result: CompositeRegionDetectionResult
        do {
            result = try await CompositeAnalysis.detectRegions(
                at: URL(fileURLWithPath: recordingPath),
                sampleCount: samples
            )
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "Composite region detection was cancelled.")
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        let payload = try detectionResultJSON(result)

        if let outURL {
            try writeJSONObjectAtomically(payload, to: outURL, force: force)
        }

        return payload
    }

    private static func regionsList(_ command: Invocation) async throws -> [String: Any] {
        let (project, projectURL) = try loadProject(at: command.arguments[0])
        let baseDir = effectiveBaseDirectory(for: project, projectURL: projectURL)
        let (naturalSizes, sourceDurations) = await probeNaturalSizesAndDurations(for: project, baseDirectory: baseDir)

        let compiledPlan: CompositePlan
        do {
            compiledPlan = try CompositePlanner.plan(project, sourceDurations: sourceDurations)
        } catch let error as CompositeProjectError {
            throw mapProjectError(error)
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        let warnings = CompositeRegions.resolutionWarnings(for: compiledPlan, sourceNaturalSizes: naturalSizes)
        let durationSeconds = CompositeRegions.durationSecondsMap(from: sourceDurations, project: project, baseDirectory: baseDir)
        let privacyIssues = CompositeRegions.privacyIssues(
            in: project,
            sourceDurations: durationSeconds,
            baseDirectory: baseDir
        )
        let privacyActive = !privacyIssues.isEmpty
        let regionEntries = try buildRegionEntries(for: project, baseDirectory: baseDir, naturalSizes: naturalSizes)

        return [
            "path": projectURL.path,
            "regions": regionEntries,
            "covers": try json(project.covers),
            "hideIgnoredRegions": project.hideIgnoredRegions,
            "privacySuggestionActive": privacyActive,
            "privacyIssues": try json(privacyIssues),
            "privacyReviewNote": project.privacyReviewNote ?? NSNull(),
            "resolutionWarnings": try json(warnings),
        ]
    }

    private static func regionsSet(_ command: Invocation) async throws -> [String: Any] {
        var (project, projectURL) = try loadProject(at: command.arguments[0])
        let baseDir = effectiveBaseDirectory(for: project, projectURL: projectURL)
        let explicitRegionID = command.arguments.count >= 2 ? command.arguments[1] : nil

        let addSectionRequested = command["add-section"] != nil
        let reviewRaw = command["review"]
        let hideOthersUpdate = try command["hide-others"].map(parseHideOthers)
        let requestedPreset = try command["preset"].map(parseCleanupPreset)

        if let reviewRaw {
            let incompatible = ["remove", "add-section", "x", "y", "width", "height", "role", "clear-time-range", "presenter", "label"]
            if incompatible.contains(where: { command[$0] != nil }) {
                throw CLIError.usage("Do not combine --review with --remove, --add-section, geometry, --role, --clear-time-range, --presenter, or --label.")
            }
            let normalizedReview = reviewRaw.lowercased()
            let reviewAction: CompositePrivacyReviewAction
            if normalizedReview == "keep-all-covered" || (normalizedReview == "keep-covered" && explicitRegionID?.lowercased() == "all") {
                reviewAction = .keepAllCovered
            } else if let parsed = CompositePrivacyReviewAction(rawValue: normalizedReview) {
                reviewAction = parsed
            } else {
                throw CLIError.usage("--review must be keep-covered, show-screen, or keep-all-covered.")
            }

            let regionID = explicitRegionID ?? "all"
            let reviewStart = try command["start"].map { try parseFiniteNumber($0, label: "start") }
            let reviewEnd = try command["end"].map { try parseFiniteNumber($0, label: "end") }
            if let s = reviewStart, s < 0 { throw CLIError.usage("--start must be non-negative.") }
            if let e = reviewEnd, e <= 0 { throw CLIError.usage("--end must be positive.") }
            if let s = reviewStart, let e = reviewEnd, s >= e {
                throw CLIError.usage("--start (\(s)) must be less than --end (\(e)).")
            }

            let (_, preDurations) = await probeNaturalSizesAndDurations(for: project, baseDirectory: baseDir)
            let preDurationSeconds = CompositeRegions.durationSecondsMap(from: preDurations, project: project, baseDirectory: baseDir)
            let currentIssues = CompositeRegions.privacyIssues(
                in: project,
                sourceDurations: preDurationSeconds,
                baseDirectory: baseDir
            )

            let hasStretchMatch = reviewStart != nil || reviewEnd != nil
            // Without an ID, times name the part to answer.
            let isRangeTarget = hasStretchMatch && reviewAction != .keepAllCovered && explicitRegionID == nil
            let isAllTarget = !isRangeTarget && (reviewAction == .keepAllCovered || regionID.lowercased() == "all")
            let isUncheckedTarget = regionID.lowercased() == "unchecked"
            if reviewAction == .showScreen, isAllTarget || isUncheckedTarget {
                throw CLIError.usage("Show the screen one question at a time: pass an issue id from privacyIssues, or --start and --end.")
            }
            let hasRegion = project.sources.contains(where: { $0.id == regionID && $0.region != nil })
                || project.ignoreRegions.contains(where: { $0.id == regionID })
            let hasSection = project.regionStretches.contains(where: { $0.sectionID == regionID })
            let matchedIssue: CompositePrivacyIssue? = (isAllTarget || isUncheckedTarget) ? nil : currentIssues.first(where: { issue in
                issue.id == regionID
                    || issue.regionID == regionID
                    || issue.screenSourceID == regionID
                    || issue.cameraOptions.contains(where: { $0.id == regionID })
            })
            guard isAllTarget || isUncheckedTarget || hasRegion || hasSection || matchedIssue != nil || hasStretchMatch else {
                throw CLIError.usage("Unknown region id '\(regionID)'. Pass a regionID or issue id from privacyIssues, 'unchecked', or 'all'.")
            }

            let targetRecordingPath: String? = {
                if let rawRec = command["recording"] {
                    return WorkspaceState.path(rawRec)
                }
                if let issuePath = matchedIssue?.sourcePath { return issuePath }
                if let src = project.sources.first(where: { $0.id == regionID }) { return src.path }
                if let ig = project.ignoreRegions.first(where: { $0.id == regionID }) { return ig.sourcePath }
                if let st = project.regionStretches.first(where: { $0.sectionID == regionID }) { return st.sourcePath }
                return project.sources.first(where: { $0.region != nil })?.path
                    ?? project.ignoreRegions.first?.sourcePath
                    ?? project.regionStretches.first?.sourcePath
            }()

            if !isAllTarget && !isUncheckedTarget && reviewStart == nil && reviewEnd == nil,
               let matchedIssue {
                let rowAnswer: CompositePrivacyRowAnswer = switch reviewAction {
                case .keepCovered: .keepCovered
                case .showScreen: .showScreen
                case .keepAllCovered: .keepAllCovered
                }
                project = project.answeringPrivacyIssue(
                    matchedIssue,
                    with: rowAnswer,
                    sourceDurations: preDurationSeconds,
                    baseDirectory: baseDir
                )
            } else {
                project = CompositeRegions.applyingPrivacyReview(
                    reviewAction,
                    to: project,
                    regionID: (isAllTarget || isUncheckedTarget || isRangeTarget) ? nil : regionID,
                    startSeconds: isAllTarget ? nil : reviewStart,
                    endSeconds: isAllTarget ? nil : reviewEnd,
                    sourcePath: isAllTarget ? nil : targetRecordingPath,
                    sourceDurations: preDurationSeconds,
                    baseDirectory: baseDir
                )
            }

            let workflowTitle: String = switch reviewAction {
            case .keepCovered: "Keep Section Covered"
            case .showScreen: "Show Screen in Section"
            case .keepAllCovered: "Keep All Covered"
            }
            return try await finalizeRegionsSet(
                project: project,
                projectURL: projectURL,
                baseDirectory: baseDir,
                regionID: regionID,
                recordingPath: targetRecordingPath,
                hideOthersUpdate: hideOthersUpdate,
                requestedPreset: requestedPreset,
                workflowPathArg: command["emit-workflow"],
                workflowTitle: workflowTitle,
                precomputedStretches: nil,
                extraFields: ["review": reviewAction.rawValue, "removed": false]
            )
        }

        guard let regionID = explicitRegionID else {
            throw CLIError.usage("composite regions set requires a region ID unless using --review keep-all-covered.")
        }

        if addSectionRequested {
            let incompatible = ["remove", "x", "y", "width", "height", "role", "clear-time-range", "presenter"]
            if incompatible.contains(where: { command[$0] != nil }) {
                throw CLIError.usage("Do not combine --add-section with --remove, geometry, --role, --clear-time-range, or --presenter.")
            }
            guard let rawStart = command["start"], let rawEnd = command["end"] else {
                throw CLIError.usage("--add-section requires both --start SECONDS and --end SECONDS.")
            }
            let startSec = try parseFiniteNumber(rawStart, label: "start")
            guard startSec >= 0 else { throw CLIError.usage("--start must be non-negative.") }
            let endSec = try parseFiniteNumber(rawEnd, label: "end")
            guard endSec > startSec else {
                throw CLIError.usage("--start (\(startSec)) must be less than --end (\(endSec)).")
            }
            let trimmedID = regionID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty else { throw CLIError.usage("Section id must not be empty.") }
            if project.sources.contains(where: { $0.id == trimmedID })
                || project.ignoreRegions.contains(where: { $0.id == trimmedID })
                || project.regionStretches.contains(where: { $0.sectionID == trimmedID }) {
                throw CLIError.usage("Region id '\(trimmedID)' already exists.")
            }

            let targetRecordingPath: String
            if let rawRecording = command["recording"] {
                let resolved = WorkspaceState.path(rawRecording)
                try requireReadableFile(resolved)
                targetRecordingPath = resolved
            } else if let regional = project.sources.first(where: { $0.region != nil }) {
                targetRecordingPath = regional.path
            } else if let existingIgnore = project.ignoreRegions.first {
                targetRecordingPath = existingIgnore.sourcePath
            } else if let visual = project.sources.first(where: { $0.role.isVisual && !$0.isStillImage }) {
                targetRecordingPath = visual.path
            } else {
                throw CLIError.usage("Could not determine recording path for --add-section. Pass --recording PATH.")
            }

            let (initialSizes, initialDurations) = await probeNaturalSizesAndDurations(for: project, baseDirectory: baseDir)
            let added = CompositeRegions.addingMissedSection(
                to: project,
                recordingPath: targetRecordingPath,
                startSeconds: startSec,
                endSeconds: endSec,
                sectionID: trimmedID,
                label: command["label"],
                baseDirectory: baseDir,
                naturalSizes: initialSizes,
                sourceDurations: initialDurations
            )
            project = added.project
            return try await finalizeRegionsSet(
                project: project,
                projectURL: projectURL,
                baseDirectory: baseDir,
                regionID: added.sectionRegionID,
                recordingPath: targetRecordingPath,
                hideOthersUpdate: hideOthersUpdate,
                requestedPreset: requestedPreset,
                workflowPathArg: command["emit-workflow"],
                workflowTitle: "Add Region Section",
                precomputedStretches: added.stretches,
                extraFields: ["addedSection": true, "removed": false]
            )
        }

        if command["recording"] != nil {
            throw CLIError.usage("--recording is only valid with --add-section or --review.")
        }

        let sourceIdx = project.sources.firstIndex { $0.id == regionID && $0.region != nil }
        let ignoreIdx = project.ignoreRegions.firstIndex { $0.id == regionID }
        guard sourceIdx != nil || ignoreIdx != nil else {
            throw CLIError.usage("Unknown region id '\(regionID)'.")
        }

        let removeRequested = command["remove"] != nil
        if removeRequested {
            let incompatible = ["x", "y", "width", "height", "role", "start", "end", "clear-time-range", "presenter", "label"]
            if incompatible.contains(where: { command[$0] != nil }) {
                throw CLIError.usage("Do not combine --remove with geometry, role, time-range, presenter, or label options.")
            }
        }

        if command["clear-time-range"] != nil && (command["start"] != nil || command["end"] != nil) {
            throw CLIError.usage("Do not combine --clear-time-range with --start or --end.")
        }

        let existingRect: CompositeRect
        let existingStart: Double?
        let existingEnd: Double?
        let existingLabel: String?
        let existingRole: CompositeRegionRole
        let parentSourcePath: String

        if let sIdx = sourceIdx, let region = project.sources[sIdx].region {
            existingRect = region.rect
            existingStart = region.startSeconds
            existingEnd = region.endSeconds
            existingLabel = project.sources[sIdx].label ?? region.label
            existingRole = CompositeProject.regionRole(for: project.sources[sIdx].role)
            parentSourcePath = project.sources[sIdx].path
        } else if let iIdx = ignoreIdx {
            let ignore = project.ignoreRegions[iIdx]
            existingRect = ignore.rect
            existingStart = ignore.startSeconds
            existingEnd = ignore.endSeconds
            existingLabel = ignore.label
            existingRole = .ignore
            parentSourcePath = ignore.sourcePath
        } else {
            throw CLIError.usage("Unknown region id '\(regionID)'.")
        }

        var effectiveRegionID = regionID

        if removeRequested {
            if let sIdx = sourceIdx {
                let removed = project.sources[sIdx]
                project = project.removingSourceRebalancingSingleRecordingAudio(id: regionID, baseDirectory: baseDir)
                project = project.invalidatingStretchStates(
                    forSourcePath: removed.path,
                    startSeconds: removed.region?.startSeconds,
                    endSeconds: removed.region?.endSeconds,
                    baseDirectory: baseDir
                )
            } else if let iIdx = ignoreIdx {
                let removed = project.ignoreRegions.remove(at: iIdx)
                project = project.invalidatingStretchStates(
                    forSourcePath: removed.sourcePath,
                    startSeconds: removed.startSeconds,
                    endSeconds: removed.endSeconds,
                    baseDirectory: baseDir
                )
            }
        } else {
            let nextX = try command["x"].map { try parseFiniteNumber($0, label: "x") } ?? existingRect.x
            let nextY = try command["y"].map { try parseFiniteNumber($0, label: "y") } ?? existingRect.y
            let nextW = try command["width"].map { try parseFiniteNumber($0, label: "width") } ?? existingRect.width
            let nextH = try command["height"].map { try parseFiniteNumber($0, label: "height") } ?? existingRect.height
            let updatedRect = CompositeRect(x: nextX, y: nextY, width: nextW, height: nextH)
            guard isValidRegionRect(updatedRect) else {
                throw CLIError.usage(
                    "Region rectangle must satisfy 0 <= x, y <= 1, width > 0, height > 0, x + width <= 1, and y + height <= 1."
                )
            }

            let nextStart: Double?
            let nextEnd: Double?
            if command["clear-time-range"] != nil {
                nextStart = nil
                nextEnd = nil
            } else {
                if let rawStart = command["start"] {
                    let parsed = try parseFiniteNumber(rawStart, label: "start")
                    guard parsed >= 0 else {
                        throw CLIError.usage("--start must be non-negative.")
                    }
                    nextStart = parsed
                } else {
                    nextStart = existingStart
                }
                if let rawEnd = command["end"] {
                    let parsed = try parseFiniteNumber(rawEnd, label: "end")
                    guard parsed > 0 else {
                        throw CLIError.usage("--end must be positive.")
                    }
                    nextEnd = parsed
                } else {
                    nextEnd = existingEnd
                }
                if let s = nextStart, let e = nextEnd, s >= e {
                    throw CLIError.usage("--start (\(s)) must be less than --end (\(e)).")
                }
            }

            let requestedRole = try command["role"].map(parseRegionRole)
            let effectiveRole = requestedRole ?? existingRole
            let requestedPresenter = try command["presenter"].map { try parseCLIBool($0, option: "presenter", command: command) }
            if requestedPresenter == true && effectiveRole != .camera {
                throw CLIError.usage("--presenter true is only valid when the region role is camera.")
            }

            let updatedLabel: String?
            if let rawLabel = command["label"] {
                let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                updatedLabel = trimmed.isEmpty ? nil : trimmed
            } else {
                updatedLabel = existingLabel
            }

            // Apply geometry, time range, label, presenter, and role conversion cleanly.
            if let sIdx = sourceIdx {
                let source = project.sources[sIdx]
                if let converted = project.convertingRegionRole(
                    sourceID: source.id,
                    to: effectiveRole,
                    baseDirectory: baseDir,
                    preserveIDIfAvailable: true,
                    rect: updatedRect,
                    startSeconds: .some(nextStart),
                    endSeconds: .some(nextEnd),
                    label: .some(updatedLabel)
                ) {
                    project = converted.project
                    effectiveRegionID = converted.effectiveRegionID
                    if effectiveRole.sourceRole == .camera, let requestedPresenter {
                        if requestedPresenter {
                            let issues = CompositeRegions.privacyIssues(in: project, baseDirectory: baseDir)
                            if let matched = issues.first(where: { $0.cameraOptions.contains(where: { $0.id == regionID }) }) {
                                project = project.answeringPrivacyIssue(
                                    matched,
                                    with: .confirmCamera(sourceID: regionID),
                                    baseDirectory: baseDir
                                )
                            } else {
                                project = project.settingPresenter(sourceID: regionID, baseDirectory: baseDir)
                            }
                        } else {
                            for idx in project.regionStretches.indices where project.regionStretches[idx].confirmedCameraID == regionID {
                                project.regionStretches[idx].confirmedCameraID = nil
                                project.regionStretches[idx].review = .notChecked
                            }
                        }
                    }
                }
            } else if let iIdx = ignoreIdx {
                let ignore = project.ignoreRegions[iIdx]
                if effectiveRole == .ignore {
                    let geometryOrTimingChanged = updatedRect != ignore.rect
                        || nextStart != ignore.startSeconds
                        || nextEnd != ignore.endSeconds
                    project.ignoreRegions[iIdx].rect = updatedRect
                    project.ignoreRegions[iIdx].startSeconds = nextStart
                    project.ignoreRegions[iIdx].endSeconds = nextEnd
                    project.ignoreRegions[iIdx].label = updatedLabel
                    if geometryOrTimingChanged {
                        project = project.invalidatingStretchStates(
                            forSourcePath: ignore.sourcePath,
                            startSeconds: ignore.startSeconds,
                            endSeconds: ignore.endSeconds,
                            baseDirectory: baseDir
                        )
                        project = project.invalidatingStretchStates(
                            forSourcePath: ignore.sourcePath,
                            startSeconds: nextStart,
                            endSeconds: nextEnd,
                            baseDirectory: baseDir
                        )
                    }
                } else if let nextSourceRole = effectiveRole.sourceRole {
                    let ignoreCanonical = CompositeSource.resolveFilePath(ignore.sourcePath, relativeTo: baseDir).standardizedFileURL.path
                    let sibling = project.sources.first {
                        $0.resolvedURL(relativeTo: baseDir).standardizedFileURL.path == ignoreCanonical
                    }
                    let existingAudioCarrier = project.sources.first {
                        $0.resolvedURL(relativeTo: baseDir).standardizedFileURL.path == ignoreCanonical
                            && $0.hasAudio
                            && $0.audioDuplicateOfSourceID == nil
                    }

                    var durationSeconds = sibling?.durationSeconds
                    var isStillImage = sibling?.isStillImage ?? false
                    var hasAudio = sibling?.hasAudio ?? false
                    if sibling == nil {
                        let probeSource = CompositeSource(
                            id: ignore.id,
                            path: ignore.sourcePath,
                            role: nextSourceRole
                        )
                        if let probed = try? await CompositeRender.probeSource(probeSource, baseDirectory: baseDir) {
                            isStillImage = probed.isStillImage
                            hasAudio = probed.hasAudio
                            if let dur = probed.duration, dur.isNumeric, dur > .zero {
                                durationSeconds = dur.seconds
                            }
                        }
                    }

                    // Disambiguate restored source ID if another source already has `ignore.id`.
                    let existingSourceIDs = Set(project.sources.map(\.id))
                    let restoredSourceID: String
                    if existingSourceIDs.contains(ignore.id) {
                        var suffix = 2
                        while existingSourceIDs.contains("\(ignore.id)-\(suffix)") {
                            suffix += 1
                        }
                        restoredSourceID = "\(ignore.id)-\(suffix)"
                    } else {
                        restoredSourceID = ignore.id
                    }

                    let isPresenter = (nextSourceRole == .camera) && (requestedPresenter == true)
                    let newSource = CompositeSource(
                        id: restoredSourceID,
                        path: ignore.sourcePath,
                        role: nextSourceRole,
                        label: updatedLabel,
                        offsetSeconds: sibling?.offsetSeconds ?? 0,
                        durationSeconds: durationSeconds,
                        isStillImage: isStillImage,
                        hasAudio: hasAudio,
                        audioDuplicateOfSourceID: hasAudio ? existingAudioCarrier?.id : nil,
                        region: CompositeSourceRegion(
                            rect: updatedRect,
                            startSeconds: nextStart,
                            endSeconds: nextEnd,
                            label: updatedLabel,
                            confidence: nextSourceRole == .screen ? 0 : 1.0
                        ),
                        trimStartSeconds: sibling?.trimStartSeconds,
                        trimEndSeconds: sibling?.trimEndSeconds,
                        removedRanges: sibling?.removedRanges ?? []
                    )

                    project.ignoreRegions.remove(at: iIdx)
                    project = project.addingSource(newSource)
                    effectiveRegionID = restoredSourceID
                    if project.audio.primaryVoiceSourceID == nil,
                       newSource.hasAudio,
                       newSource.audioDuplicateOfSourceID == nil {
                        project.audio.primaryVoiceSourceID = newSource.id
                    }
                    // Both where it was hidden and where it is now.
                    for (start, end) in [(ignore.startSeconds, ignore.endSeconds), (nextStart, nextEnd)] {
                        project = project.invalidatingStretchStates(
                            forSourcePath: ignore.sourcePath, startSeconds: start, endSeconds: end, baseDirectory: baseDir)
                    }
                    if isPresenter {
                        let issues = CompositeRegions.privacyIssues(in: project, baseDirectory: baseDir)
                        if let matched = issues.first(where: { $0.cameraOptions.contains(where: { $0.id == restoredSourceID }) }) {
                            project = project.answeringPrivacyIssue(
                                matched,
                                with: .confirmCamera(sourceID: restoredSourceID),
                                baseDirectory: baseDir
                            )
                        } else {
                            project = project.settingPresenter(sourceID: restoredSourceID, baseDirectory: baseDir)
                        }
                    }
                }
            }
        }

        return try await finalizeRegionsSet(
            project: project,
            projectURL: projectURL,
            baseDirectory: baseDir,
            regionID: effectiveRegionID,
            recordingPath: parentSourcePath,
            hideOthersUpdate: hideOthersUpdate,
            requestedPreset: requestedPreset,
            workflowPathArg: command["emit-workflow"],
            workflowTitle: removeRequested ? "Remove Recording Region" : "Update Recording Regions",
            precomputedStretches: nil,
            extraFields: ["removed": removeRequested]
        )
    }

    private static func finalizeRegionsSet(
        project initialProject: CompositeProject,
        projectURL: URL,
        baseDirectory: URL,
        regionID: String,
        recordingPath: String?,
        hideOthersUpdate: Bool?,
        requestedPreset: CompositeCleanupPreset?,
        workflowPathArg: String?,
        workflowTitle: String,
        precomputedStretches: [CompositeRegionStretch]?,
        extraFields: [String: Any]
    ) async throws -> [String: Any] {
        var project = initialProject
        if let hideOthersUpdate {
            project.hideIgnoredRegions = hideOthersUpdate
        }

        let (naturalSizes, sourceDurations) = await probeNaturalSizesAndDurations(for: project, baseDirectory: baseDirectory)

        var tidySilenceTrim: (start: Double?, end: Double?)?
        if let requestedPreset {
            if requestedPreset == .tidy, let recordingPath {
                let recordingURL = CompositeSource.resolveFilePath(recordingPath, relativeTo: baseDirectory)
                if let bounds = try? await CompositeAnalysis.findSilenceBounds(at: recordingURL),
                   bounds.start != nil || bounds.end != nil {
                    tidySilenceTrim = bounds
                }
            }
            project = CompositeRegions.applyCleanupPreset(
                requestedPreset,
                to: project,
                silenceTrim: tidySilenceTrim
            )
            if let hideOthersUpdate {
                project.hideIgnoredRegions = hideOthersUpdate
            }
        }

        try saveProject(project, to: projectURL)

        let workflowPath: String?
        if let rawWorkflow = workflowPathArg, let recPath = recordingPath {
            let stretches = precomputedStretches ?? project.reconstructingStretches(
                for: recPath,
                baseDirectory: baseDirectory,
                naturalSizes: naturalSizes,
                sourceDurations: sourceDurations
            ).stretches
            var steps: [AutomationCompositeStep] = [
                AutomationCompositeStep(
                    title: workflowTitle,
                    change: .applyRegions(
                        recordingPath: recPath,
                        stretches: stretches,
                        hideIgnoredRegions: project.hideIgnoredRegions,
                        fileRevision: CompositeRegions.checkedFileRevision(
                            in: project, sourcePath: recPath, baseDirectory: baseDirectory)
                    )
                ),
            ]
            if let requestedPreset {
                steps.append(AutomationCompositeStep(
                    title: "Apply \(requestedPreset.displayName) Preset",
                    change: .cleanupPreset(
                        requestedPreset,
                        silenceTrimStart: tidySilenceTrim?.start,
                        silenceTrimEnd: tidySilenceTrim?.end,
                        hideIgnoredRegionsOverride: hideOthersUpdate
                    )
                ))
            }
            workflowPath = try emitCompositeWorkflowSteps(steps, to: rawWorkflow)
        } else {
            workflowPath = nil
        }

        let compiledPlan: CompositePlan
        do {
            compiledPlan = try CompositePlanner.plan(project, sourceDurations: sourceDurations)
        } catch let error as CompositeProjectError {
            throw mapProjectError(error)
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        let warnings = CompositeRegions.resolutionWarnings(for: compiledPlan, sourceNaturalSizes: naturalSizes)
        let durationSeconds = CompositeRegions.durationSecondsMap(from: sourceDurations, project: project, baseDirectory: baseDirectory)
        let privacyIssues = CompositeRegions.privacyIssues(
            in: project,
            sourceDurations: durationSeconds,
            baseDirectory: baseDirectory
        )
        let regionEntries = try buildRegionEntries(for: project, baseDirectory: baseDirectory, naturalSizes: naturalSizes)

        var response: [String: Any] = [
            "path": projectURL.path,
            "regionID": regionID,
            "regions": regionEntries,
            "covers": try json(project.covers),
            "hideIgnoredRegions": project.hideIgnoredRegions,
            "privacySuggestionActive": !privacyIssues.isEmpty,
            "privacyIssues": try json(privacyIssues),
            "privacyReviewNote": project.privacyReviewNote ?? NSNull(),
            "resolutionWarnings": try json(warnings),
            "project": try json(project),
        ]
        for (key, value) in extraFields {
            response[key] = value
        }
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    // MARK: - composite new

    private static func newProject(_ command: Invocation) async throws -> [String: Any] {
        let projectURL = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        let force = command["force"] != nil
        if !force {
            try Render.requireNewFile(projectURL)
        } else {
            try requireNotDirectory(projectURL)
        }

        let manualSourceFlags = ["camera", "screen", "content", "background", "voice", "music"]
        let hasManualSources = manualSourceFlags.contains { command[$0] != nil }
        let singleRecordingFlags = ["preset", "regions-file", "samples", "hide-others"]
        let hasSingleRecordingOptions = singleRecordingFlags.contains { command[$0] != nil }

        if command["recording"] != nil && command["session"] != nil {
            throw CLIError.usage("Do not combine --recording with --session.")
        }
        if command["recording"] != nil && hasManualSources {
            throw CLIError.usage("Do not combine --recording with manual source options (--camera, --screen, --content, --background, --voice, --music).")
        }
        if command["recording"] == nil && hasSingleRecordingOptions {
            throw CLIError.usage("--preset, --regions-file, --samples, and --hide-others require --recording PATH.")
        }
        if command["regions-file"] != nil && command["samples"] != nil {
            throw CLIError.usage("Do not combine --regions-file with --samples.")
        }

        var project: CompositeProject
        var isSingleRecording = false
        var singleRecordingNaturalSizes: [String: CGSize] = [:]
        var singleRecordingDurations: [String: CMTime] = [:]

        if let rawRecording = command["recording"] {
            isSingleRecording = true
            let recordingPath = WorkspaceState.path(rawRecording)
            try requireReadableFile(recordingPath)
            let recordingURL = URL(fileURLWithPath: recordingPath)

            let preset = try command["preset"].map(parseCleanupPreset)
            let hideOthers = try command["hide-others"].map(parseHideOthers)
            let samples = try command["samples"].map { try command.integer($0, in: 1...120, label: "samples") } ?? 8
            let explicitName: String?
            if let rawName = command["name"] {
                let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw CLIError.usage("--name must not be empty.") }
                explicitName = trimmed
            } else {
                explicitName = nil
            }

            let probeSource = CompositeSource(id: "recording", path: recordingPath, role: .screen)
            let probe = try? await CompositeRender.probeSource(probeSource, baseDirectory: nil)

            let stretches: [CompositeRegionStretch]
            var silenceTrim: (start: Double?, end: Double?)?
            let detectedNaturalSize: CGSize?
            let detectedDuration: Double?
            let detectedCheckedRanges: [CompositeCheckedTimeRange]?

            if let rawRegionsFile = command["regions-file"] {
                let loaded = try loadRegionsFile(at: rawRegionsFile)
                stretches = loaded.stretches
                if loaded.silenceTrimStart != nil || loaded.silenceTrimEnd != nil {
                    silenceTrim = (loaded.silenceTrimStart, loaded.silenceTrimEnd)
                } else {
                    silenceTrim = nil
                }
                if preset == .tidy && silenceTrim == nil {
                    if let bounds = try? await CompositeAnalysis.findSilenceBounds(at: recordingURL),
                       bounds.start != nil || bounds.end != nil {
                        silenceTrim = bounds
                    }
                }
                detectedNaturalSize = loaded.naturalSize
                detectedDuration = loaded.durationSeconds
                detectedCheckedRanges = loaded.checkedRanges
            } else {
                let detection: CompositeRegionDetectionResult
                do {
                    detection = try await CompositeAnalysis.detectRegions(at: recordingURL, sampleCount: samples)
                } catch is CancellationError {
                    throw CLIError.failed("E_CANCELLED", "Composite region detection was cancelled.")
                } catch {
                    throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
                }
                stretches = detection.stretches
                if detection.silenceTrimStart != nil || detection.silenceTrimEnd != nil {
                    silenceTrim = (detection.silenceTrimStart, detection.silenceTrimEnd)
                } else {
                    silenceTrim = nil
                }
                detectedNaturalSize = detection.frameWidth > 0 && detection.frameHeight > 0 ? detection.naturalSize : nil
                detectedDuration = detection.durationSeconds > 0 ? detection.durationSeconds : nil
                detectedCheckedRanges = detection.checkedRanges
            }

            let resolvedNaturalSize = probe?.naturalSize ?? detectedNaturalSize
            let resolvedDuration: Double? = {
                if let dur = probe?.duration, dur.isNumeric, dur > .zero {
                    return dur.seconds
                }
                return detectedDuration
            }()
            let resolvedHasAudio = probe?.hasAudio ?? false
            let resolvedIsStill = probe?.isStillImage ?? MediaFormats.isStill(recordingURL)

            project = CompositeProject.fromSingleRecording(
                name: explicitName,
                recordingPath: recordingPath,
                stretches: stretches,
                durationSeconds: resolvedDuration,
                naturalSize: resolvedNaturalSize,
                hasAudio: resolvedHasAudio,
                preset: preset,
                silenceTrim: silenceTrim,
                hideIgnoredRegions: hideOthers ?? false,
                checkedRanges: detectedCheckedRanges
            )

            if resolvedIsStill {
                for idx in project.sources.indices {
                    project.sources[idx].isStillImage = true
                }
            }
            if let hideOthers {
                project.hideIgnoredRegions = hideOthers
            }
            if let layoutID = command["layout"] {
                guard project.layout(forID: layoutID) != nil else {
                    let known = CompositeLayout.builtIn.map(\.id).joined(separator: ", ")
                    throw CLIError.usage("Unknown layout '\(layoutID)'. Built-in layouts: \(known).")
                }
                for idx in project.scenes.indices where project.scenes[idx].layoutID != "title-card" && project.scenes[idx].titleCard == nil {
                    project.scenes[idx].layoutID = layoutID
                    project.scenes[idx].customLayout = nil
                }
            }

            if let size = resolvedNaturalSize, size.width > 0, size.height > 0 {
                let canonical = recordingURL.standardizedFileURL.path
                singleRecordingNaturalSizes[recordingPath] = size
                singleRecordingNaturalSizes[canonical] = size
                for src in project.sources {
                    singleRecordingNaturalSizes[src.id] = size
                }
            }
            if let dur = probe?.duration, dur.isNumeric, dur > .zero {
                for src in project.sources {
                    singleRecordingDurations[src.id] = dur
                }
            } else if let dur = resolvedDuration, dur > 0 {
                let cmDur = TimelineEdits.roundedTime(dur)
                for src in project.sources {
                    singleRecordingDurations[src.id] = cmDur
                }
            }
        } else if let rawSession = command["session"] {
            if hasManualSources {
                throw CLIError.usage("Do not combine --session with manual source options (--camera, --screen, --content, --background, --voice, --music).")
            }
            let sessionDir = URL(fileURLWithPath: WorkspaceState.path(rawSession), isDirectory: true)
            let existingForSession = force ? try? CompositeProject.load(from: projectURL) : nil
            do {
                project = try await CompositeProject.fromSession(at: sessionDir, preservingMarksFrom: existingForSession)
            } catch let error as RecordSessionError {
                switch error {
                case .ioFailed:
                    throw CLIError.failed("E_IO", error.localizedDescription)
                default:
                    throw CLIError.failed("E_INVALID", error.localizedDescription)
                }
            } catch let error as CompositeProjectError {
                throw mapProjectError(error)
            } catch {
                throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
            }
            if let name = command["name"] {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw CLIError.usage("--name must not be empty.") }
                project.name = trimmed
            }
            if let layoutID = command["layout"] {
                guard project.layout(forID: layoutID) != nil else {
                    throw CLIError.usage("Unknown layout '\(layoutID)'.")
                }
                if project.scenes.isEmpty {
                    project = project.switchingLayout(at: 0, layoutID: layoutID)
                } else {
                    project.scenes[0].layoutID = layoutID
                    project.scenes[0].customLayout = nil
                }
            }
        } else {
            let name = try resolvedName(command["name"], fallbackURL: projectURL)
            let layoutID = command["layout"] ?? "presenter"
            guard CompositeLayout.builtIn(id: layoutID) != nil else {
                let known = CompositeLayout.builtIn.map(\.id).joined(separator: ", ")
                throw CLIError.usage("Unknown layout '\(layoutID)'. Built-in layouts: \(known).")
            }

            var sources: [CompositeSource] = []
            func appendSource(id: String, rawPath: String, role: CompositeSourceRole) throws {
                let path = WorkspaceState.path(rawPath)
                try requireReadableFile(path)
                let url = URL(fileURLWithPath: path)
                sources.append(CompositeSource(
                    id: id,
                    path: path,
                    role: role,
                    label: url.deletingPathExtension().lastPathComponent,
                    offsetSeconds: 0,
                    durationSeconds: nil,
                    isStillImage: MediaFormats.isStill(url),
                    hasAudio: role == .voice || role == .music
                ))
            }

            if let cam = command["camera"] {
                try appendSource(id: "camera", rawPath: cam, role: .camera)
            }
            if let scr = command["screen"] {
                try appendSource(id: "screen", rawPath: scr, role: .screen)
            }
            for (index, itemPath) in command.values("content").enumerated() {
                guard !itemPath.isEmpty else { throw CLIError.usage("--content needs a path.") }
                try appendSource(id: "content-\(index + 1)", rawPath: itemPath, role: .content)
            }
            if let bg = command["background"] {
                try appendSource(id: "background", rawPath: bg, role: .background)
            }
            if let voice = command["voice"] {
                try appendSource(id: "voice", rawPath: voice, role: .voice)
            }
            if let music = command["music"] {
                try appendSource(id: "music", rawPath: music, role: .music)
            }

            var draft = CompositeProject(
                name: name,
                sources: sources,
                customLayouts: [],
                scenes: []
            )

            if !draft.sources.isEmpty {
                let probes = try await probeMetadata(for: draft, baseDirectory: projectURL.deletingLastPathComponent())
                for idx in draft.sources.indices {
                    if let probe = probes[draft.sources[idx].id] {
                        draft.sources[idx].isStillImage = probe.isStillImage
                        draft.sources[idx].hasAudio = probe.hasAudio || draft.sources[idx].role == .voice || draft.sources[idx].role == .music
                        if let duration = probe.duration, duration.isNumeric, duration > .zero {
                            draft.sources[idx].durationSeconds = duration.seconds
                        }
                    }
                }
            }

            if let primaryVoice = defaultPrimaryVoiceID(in: draft.sources) {
                draft.audio.primaryVoiceSourceID = primaryVoice
            }

            let focusID = draft.defaultFocusSourceID()
            let secondaryID = draft.defaultSecondarySourceID(excluding: focusID)
            let titleCard: CompositeTitleCard? = layoutID == "title-card" ? CompositeTitleCard(title: name) : nil
            draft.scenes = [
                CompositeScene(
                    id: "scene-1",
                    startSeconds: 0,
                    layoutID: layoutID,
                    focusSourceID: focusID,
                    secondarySourceID: secondaryID,
                    titleCard: titleCard,
                    transitionIn: .cut
                ),
            ]
            project = draft
        }

        if let rawWidth = command["width"] {
            project.output.width = try parseEvenDimension(rawWidth, label: "width", command: command)
        }
        if let rawHeight = command["height"] {
            project.output.height = try parseEvenDimension(rawHeight, label: "height", command: command)
        }
        if let rawFPS = command["fps"] {
            project.output.frameRate = try parseFrameRate(rawFPS)
        }

        try saveProject(project, to: projectURL)
        if isSingleRecording {
            let baseDir = effectiveBaseDirectory(for: project, projectURL: projectURL)
            let compiledPlan: CompositePlan
            do {
                compiledPlan = try CompositePlanner.plan(project, sourceDurations: singleRecordingDurations)
            } catch let error as CompositeProjectError {
                throw mapProjectError(error)
            } catch {
                throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
            }
            let warnings = CompositeRegions.resolutionWarnings(
                for: compiledPlan,
                sourceNaturalSizes: singleRecordingNaturalSizes
            )
            let durationSeconds = CompositeRegions.durationSecondsMap(from: singleRecordingDurations, project: project, baseDirectory: baseDir)
            let privacyIssues = CompositeRegions.privacyIssues(
                in: project,
                sourceDurations: durationSeconds,
                baseDirectory: baseDir
            )
            let privacyActive = !privacyIssues.isEmpty
            let regionEntries = try buildRegionEntries(
                for: project,
                baseDirectory: baseDir,
                naturalSizes: singleRecordingNaturalSizes
            )
            return [
                "path": projectURL.path,
                "project": try json(project),
                "regions": regionEntries,
                "covers": try json(project.covers),
                "resolutionWarnings": try json(warnings),
                "privacySuggestionActive": privacyActive,
                "privacyIssues": try json(privacyIssues),
                "privacyReviewNote": project.privacyReviewNote ?? NSNull(),
            ]
        }
        return [
            "path": projectURL.path,
            "project": try json(project),
        ]
    }

    // MARK: - composite source

    private static func mutateSource(_ command: Invocation) async throws -> [String: Any] {
        guard let rawAction = command["action"] else {
            throw CLIError.usage("--action add|update|remove is required.")
        }
        let action = try command.choice(rawAction, from: ["add", "update", "remove"], label: "action")
        var (project, projectURL) = try loadProject(at: command.arguments[0])
        let baseDir = effectiveBaseDirectory(for: project, projectURL: projectURL)

        switch action {
        case "add":
            guard let rawPath = command["path"] else {
                throw CLIError.usage("--path PATH is required for --action add.")
            }
            guard let rawRole = command["role"] else {
                throw CLIError.usage("--role ROLE is required for --action add.")
            }
            let role = try parseSourceRole(rawRole)
            let resolvedPath = WorkspaceState.path(rawPath)
            try requireReadableFile(resolvedPath)
            let url = URL(fileURLWithPath: resolvedPath)

            let existingIDs = Set(project.sources.map(\.id))
            let sourceID: String
            if let requestedID = command["id"] {
                let trimmed = requestedID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw CLIError.usage("--id must not be empty.") }
                guard !existingIDs.contains(trimmed) else {
                    throw CLIError.usage("A source with id '\(trimmed)' already exists.")
                }
                sourceID = trimmed
            } else {
                sourceID = CompositeProject.uniqueSourceID(for: role, existing: existingIDs)
            }

            let offset = try command["offset"].map { try command.number($0, in: -86_400...86_400, label: "offset") } ?? 0
            let gain = try command["gain"].map { try command.number($0, in: 0...10, label: "gain") } ?? 1.0
            let muted = try command["mute"].map { try parseCLIBool($0, option: "mute", command: command) } ?? false
            let inputProfile = try command["input-profile"].flatMap(parseOptionalInputProfile)
            let label = command["label"] ?? url.deletingPathExtension().lastPathComponent

            var newSource = CompositeSource(
                id: sourceID,
                path: resolvedPath,
                role: role,
                label: label,
                offsetSeconds: offset,
                durationSeconds: nil,
                isStillImage: MediaFormats.isStill(url),
                hasAudio: role == .voice || role == .music,
                audioGain: gain,
                audioMuted: muted,
                inputProfile: inputProfile
            )

            let probeProject = CompositeProject(name: "probe", sources: [newSource])
            if let probe = try await probeMetadata(for: probeProject, baseDirectory: baseDir)[sourceID] {
                newSource.isStillImage = probe.isStillImage
                newSource.hasAudio = probe.hasAudio || role == .voice || role == .music
                if let duration = probe.duration, duration.isNumeric, duration > .zero {
                    newSource.durationSeconds = duration.seconds
                }
            }

            project = project.addingSource(newSource)
            if command["gain"] != nil {
                project.audio.sourceLevels[sourceID] = gain
            }
            if command["mute"] != nil {
                project.audio.sourceMuted[sourceID] = muted
            }
            if project.audio.primaryVoiceSourceID == nil && role == .voice && !muted {
                project.audio.primaryVoiceSourceID = sourceID
            }

        case "update":
            guard let id = command["id"], let idx = project.sources.firstIndex(where: { $0.id == id }) else {
                throw CLIError.usage("Provide --id matching an existing source for --action update.")
            }
            if let rawPath = command["path"] {
                let resolvedPath = WorkspaceState.path(rawPath)
                try requireReadableFile(resolvedPath)
                let previousPath = project.sources[idx].path
                project.sources[idx].path = resolvedPath
                // The old recording loses this source's cover, and nobody has checked the new one.
                project = CompositeRegions.resettingPrivacyChecks(
                    in: project, forSourcePaths: [previousPath, resolvedPath], baseDirectory: baseDir)
                let probeProject = CompositeProject(name: "probe", sources: [project.sources[idx]])
                if let probe = try await probeMetadata(for: probeProject, baseDirectory: baseDir)[id] {
                    project.sources[idx].isStillImage = probe.isStillImage
                    project.sources[idx].hasAudio = probe.hasAudio || project.sources[idx].role == .voice || project.sources[idx].role == .music
                    project.sources[idx].durationSeconds = (probe.duration?.isNumeric == true && (probe.duration ?? .zero) > .zero)
                        ? probe.duration?.seconds : nil
                }
            }
            if let rawRole = command["role"] {
                let role = try parseSourceRole(rawRole)
                if role != project.sources[idx].role, let region = project.sources[idx].region {
                    project.sources[idx].region?.confidence = 0
                    project = project.invalidatingStretchStates(
                        forSourcePath: project.sources[idx].path,
                        startSeconds: region.startSeconds, endSeconds: region.endSeconds, baseDirectory: baseDir)
                }
                project.sources[idx].role = role
            }
            if let label = command["label"] {
                project.sources[idx].label = label
            }
            if let rawOffset = command["offset"] {
                project.sources[idx].offsetSeconds = try command.number(rawOffset, in: -86_400...86_400, label: "offset")
            }
            if let rawGain = command["gain"] {
                let gain = try command.number(rawGain, in: 0...10, label: "gain")
                project.sources[idx].audioGain = gain
                project.audio.sourceLevels[id] = gain
            }
            if let rawMute = command["mute"] {
                let muted = try parseCLIBool(rawMute, option: "mute", command: command)
                project.sources[idx].audioMuted = muted
                project.audio.sourceMuted[id] = muted
            }
            if let rawProfile = command["input-profile"] {
                project.sources[idx].inputProfile = try parseOptionalInputProfile(rawProfile)
            }

        case "remove":
            guard let id = command["id"], project.source(forID: id) != nil else {
                throw CLIError.usage("Provide --id matching an existing source for --action remove.")
            }
            project = project.removingSourceRebalancingSingleRecordingAudio(id: id, baseDirectory: baseDir)

        default:
            throw CLIError.usage("Unsupported source action '\(action)'.")
        }

        try saveProject(project, to: projectURL)
        return [
            "path": projectURL.path,
            "action": action,
            "project": try json(project),
        ]
    }

    // MARK: - composite sources add-selection

    private static func sourcesAddSelection(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        guard let workspace else {
            throw CLIError.usage("Provide --workspace FILE before composite sources add-selection.")
        }

        let positionalPath = command.arguments.first.map(WorkspaceState.path)
        let optionPath = command["project"].map(WorkspaceState.path)
        if let positionalPath, let optionPath, positionalPath != optionPath {
            throw CLIError.usage("Conflicting project paths provided via positional argument and --project.")
        }
        let projectPath = positionalPath ?? optionPath
        let projectURL = projectPath.map { URL(fileURLWithPath: $0) }

        let lock = try await WorkspaceLock.acquire(workspace)
        var state = try lock.load()

        guard !state.selected.isEmpty else {
            throw CLIError.usage("No files selected in workspace. Select media with 'media select' first.")
        }

        func makeFreshProject() -> CompositeProject {
            CompositeProject(
                name: "Untitled Composite",
                sources: [],
                customLayouts: [],
                scenes: [CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter")]
            )
        }

        let fileExisted: Bool
        let historyBefore: CompositeProject?
        let previousWorkspaceProject = state.compositeProject
        var workingProject: CompositeProject
        if let projectURL {
            if FileManager.default.fileExists(atPath: projectURL.path) {
                fileExisted = true
                let loaded = try loadProject(at: projectURL.path).project
                historyBefore = loaded
                workingProject = loaded
            } else {
                fileExisted = false
                historyBefore = nil
                workingProject = makeFreshProject()
            }
        } else {
            fileExisted = false
            historyBefore = state.compositeProject
            workingProject = state.compositeProject ?? makeFreshProject()
        }
        let beforeProject = workingProject

        let baseDir: URL? = projectURL.map { effectiveBaseDirectory(for: workingProject, projectURL: $0) }
        let selectedURLs = state.selected.map {
            URL(fileURLWithPath: WorkspaceState.path($0)).standardizedFileURL
        }
        let fitLayout = command["fit-layout"] != nil || beforeProject.sources.isEmpty
        let addResult = try workingProject.addingSmartSources(
            selectedURLs,
            baseDirectory: baseDir,
            fitStarterLayout: fitLayout,
            validateNewURL: { try requireReadableFile($0.path) }
        )
        workingProject = addResult.project
        let addedSources = addResult.addedSources
        let skippedDuplicates = addResult.skippedDuplicates

        let changed = workingProject != beforeProject || (projectURL != nil && !fileExisted)
        var historyRecorded = false
        if changed {
            let beforeState = state
            state.compositeProject = workingProject
            let workspaceBeforeOverride: CompositeProject?? = (projectURL != nil && previousWorkspaceProject != historyBefore)
                ? .some(previousWorkspaceProject)
                : nil
            try WorkspaceHistory.recordCompositeProject(
                command: command.command.id,
                label: "Add Selected Media to Composite",
                before: historyBefore,
                after: workingProject,
                projectFilePath: projectURL?.path,
                workspaceBefore: workspaceBeforeOverride,
                in: &state
            )
            try lock.save(state)
            if let projectURL {
                do {
                    try saveProject(workingProject, to: projectURL)
                } catch {
                    try? lock.save(beforeState)
                    throw error
                }
            }
            historyRecorded = true
        }

        let layoutID = workingProject.scenes.first?.layoutID ?? "presenter"
        var response: [String: Any] = [
            "addedSources": addedSources.map { source -> [String: Any] in
                [
                    "id": source.id,
                    "path": source.path,
                    "role": source.role.rawValue,
                    "label": source.label ?? URL(fileURLWithPath: source.path).deletingPathExtension().lastPathComponent,
                ]
            },
            "skippedDuplicates": skippedDuplicates,
            "sources": try json(workingProject.sources),
            "layoutID": layoutID,
            "historyRecorded": historyRecorded,
        ]
        if let projectURL {
            response["projectPath"] = projectURL.path
        }
        return response
    }

    // MARK: - composite scene

    /// The title-card background the options ask for: one colour, two colours, a picture or a blurred source. Nil when
    /// none is given.
    private static func titleCardBackground(
        _ command: Invocation,
        in project: CompositeProject,
        baseDirectory: URL? = nil
    ) throws -> CompositeTitleCardBackground? {
        let given = ["background-hex", "background-image", "background-source"].filter { command[$0] != nil }
        guard given.count <= 1 else {
            throw CLIError.usage("Use only one of --background-hex, --background-image and --background-source.")
        }
        if command["background-bottom-hex"] != nil, command["background-hex"] == nil {
            throw CLIError.usage("Use --background-bottom-hex with --background-hex, which sets the top colour.")
        }
        if let raw = command["background-hex"] {
            let top = try parseCLIHexColor(raw, option: "background-hex", command: command, withHash: true)
            guard let bottom = command["background-bottom-hex"] else { return .solid(hex: top) }
            return .gradient(topHex: top, bottomHex: try parseCLIHexColor(bottom, option: "background-bottom-hex", command: command,
                                                                          withHash: true))
        }
        if let raw = command["background-image"] {
            let url = URL(fileURLWithPath: raw).standardizedFileURL
            guard MediaFormats.isStill(url), FileManager.default.fileExists(atPath: url.path) else {
                throw CLIError.usage("--background-image needs a photo that exists: \(raw)")
            }
            return .image(path: url.path)
        }
        if let raw = command["background-source"] {
            guard let id = try validatedOptionalSourceID(raw, in: project, label: "--background-source"),
                  let source = project.source(forID: id),
                  source.role.isVisual else {
                throw CLIError.usage("--background-source needs the ID of a video or photo in the project.")
            }
            if project.hideIgnoredRegions,
               !CompositeRegions.isSourceAllowedWhenHidingOthers(source, in: project, baseDirectory: baseDirectory) {
                throw CLIError.usage("--background-source '\(id)' is hidden while Hide Participants is on.")
            }
            return .blurredSource(sourceID: id)
        }
        return nil
    }

    private static func mutateScene(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        guard let rawAction = command["action"] else {
            throw CLIError.usage("--action add|update|set|remove|cut|focus|title-card|cut-redo|remove-range is required.")
        }
        let rawChosenAction = try command.choice(
            rawAction,
            from: ["add", "update", "set", "remove", "cut", "focus", "title-card", "cut-redo", "remove-range"],
            label: "action"
        )
        let action = rawChosenAction == "set" ? "update" : rawChosenAction
        var (project, projectURL) = try loadProject(at: command.arguments[0])
        let baseDir = effectiveBaseDirectory(for: project, projectURL: projectURL)
        let beforeProject = project

        if command["secondary"] != nil && command["content"] != nil {
            throw CLIError.usage("Use either --secondary or --content, not both.")
        }
        let rawSecondaryOption = command["secondary"] ?? command["content"]
        let secondaryOptionLabel = command["content"] != nil ? "--content" : "--secondary"
        let focusRegionUpdate = try parseOptionalFocusRegion(command["focus-region"])

        let transition = try parseTransition(command)
        let parsedTime = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let parsedDuration = try command["duration"].map { try command.number($0, in: 0.001...86_400, label: "duration") }
        if parsedDuration != nil, !["add", "update", "cut", "title-card"].contains(action) {
            throw CLIError.usage("Use --duration with --action add, update, cut or title-card.")
        }
        if (command["start"] != nil || command["end"] != nil), action != "remove-range" {
            throw CLIError.usage("Use --start and --end with --action remove-range.")
        }
        if command["emit-workflow"] != nil, action != "remove-range" {
            throw CLIError.usage("Use --emit-workflow with --action remove-range.")
        }

        var workspaceLock: WorkspaceLock?
        var workspaceState: WorkspaceState?
        var emittedStep: AutomationCompositeStep?

        switch action {
        case "add":
            let startSeconds = parsedTime ?? 0
            let layoutID = command["layout"] ?? "presenter"
            guard project.layout(forID: layoutID) != nil else {
                throw CLIError.usage("Unknown layout '\(layoutID)'.")
            }
            let focusID = try validatedOptionalSourceID(command["focus"], in: project, label: "--focus")
            let secondaryID = try validatedOptionalSourceID(rawSecondaryOption, in: project, label: secondaryOptionLabel)
            let sceneID = try resolvedNewSceneID(command["id"], in: project)

            var titleCard: CompositeTitleCard?
            if layoutID == "title-card" || command["title"] != nil {
                titleCard = CompositeTitleCard(
                    title: command["title"] ?? command["name"] ?? project.name,
                    subtitle: command["subtitle"],
                    speaker: command["speaker"],
                    date: command["date"],
                    background: try titleCardBackground(command, in: project, baseDirectory: baseDir) ?? .solid(hex: "#111318")
                )
            }
            let scene = CompositeScene(
                id: sceneID,
                name: command["name"],
                startSeconds: startSeconds,
                durationSeconds: parsedDuration,
                layoutID: layoutID,
                focusSourceID: focusID,
                secondarySourceID: secondaryID,
                focusRegion: focusRegionUpdate?.value,
                titleCard: titleCard,
                transitionIn: transition ?? .cut
            )
            project.scenes.append(scene)
            sortScenes(&project)
            if let parsedDuration { try requireFullLength(parsedDuration, ofScene: sceneID, in: project) }

        case "update":
            guard let id = command["id"], let idx = project.scenes.firstIndex(where: { $0.id == id }) else {
                throw CLIError.usage("Provide --id matching an existing scene for --action \(rawChosenAction).")
            }
            if let startSeconds = parsedTime {
                project.scenes[idx].startSeconds = startSeconds
            }
            if let duration = parsedDuration, command["ripple"] == nil {
                project.scenes[idx].durationSeconds = duration
            }
            if let layoutID = command["layout"] {
                guard project.layout(forID: layoutID) != nil else {
                    throw CLIError.usage("Unknown layout '\(layoutID)'.")
                }
                project.scenes[idx].layoutID = layoutID
                project.scenes[idx].customLayout = nil
                if layoutID == "title-card" && project.scenes[idx].titleCard == nil {
                    project.scenes[idx].titleCard = CompositeTitleCard(title: command["title"] ?? project.name)
                } else if layoutID != "title-card" && command["title"] == nil {
                    project.scenes[idx].titleCard = nil
                }
            }
            if let rawFocus = command["focus"] {
                project.scenes[idx].focusSourceID = rawFocus.lowercased() == "none"
                    ? nil
                    : try validatedOptionalSourceID(rawFocus, in: project, label: "--focus")
            }
            if let rawSecondary = rawSecondaryOption {
                project.scenes[idx].secondarySourceID = rawSecondary.lowercased() == "none"
                    ? nil
                    : try validatedOptionalSourceID(rawSecondary, in: project, label: secondaryOptionLabel)
            }
            if let focusRegionUpdate {
                project.scenes[idx].focusRegion = focusRegionUpdate.value
            }
            if let name = command["name"] {
                project.scenes[idx].name = name
            }
            if let transition {
                project.scenes[idx].transitionIn = transition
            }
            let cardBackground = try titleCardBackground(command, in: project, baseDirectory: baseDir)
            if command["title"] != nil || command["subtitle"] != nil || command["speaker"] != nil
                || command["date"] != nil || cardBackground != nil {
                var card = project.scenes[idx].titleCard ?? CompositeTitleCard(title: command["title"] ?? project.name)
                if let title = command["title"] { card.title = title }
                if let subtitle = command["subtitle"] { card.subtitle = subtitle }
                if let speaker = command["speaker"] { card.speaker = speaker }
                if let date = command["date"] { card.date = date }
                if let cardBackground { card.background = cardBackground }
                project.scenes[idx].titleCard = card
            }
            if command["ripple"] != nil {
                guard let duration = parsedDuration, project.scenes[idx].titleCard != nil else {
                    throw CLIError.usage("Use --ripple with --duration on a title card.")
                }
                project = project.settingTitleCardSeconds(duration, sceneID: id)
            }
            sortScenes(&project)
            if let parsedDuration { try requireFullLength(parsedDuration, ofScene: id, in: project) }

        case "remove":
            guard let id = command["id"], let idx = project.scenes.firstIndex(where: { $0.id == id }) else {
                throw CLIError.usage("Provide --id matching an existing scene for --action remove.")
            }
            project.scenes.remove(at: idx)

        case "cut":
            let time = parsedTime ?? 0
            let layoutID = command["layout"] ?? project.scene(at: time)?.layoutID ?? "presenter"
            guard project.layout(forID: layoutID) != nil else {
                throw CLIError.usage("Unknown layout '\(layoutID)'.")
            }
            project = project.switchingLayout(
                at: time,
                layoutID: layoutID,
                transitionIn: transition ?? .cut,
                sceneID: command["id"]
            )
            if let idx = project.scenes.firstIndex(where: { abs($0.startSeconds - time) <= 1e-6 }) {
                if let duration = parsedDuration {
                    project.scenes[idx].durationSeconds = duration
                    try requireFullLength(duration, ofScene: project.scenes[idx].id, in: project)
                }
                if let name = command["name"] { project.scenes[idx].name = name }
                if let focus = try validatedOptionalSourceID(command["focus"], in: project, label: "--focus") {
                    project.scenes[idx].focusSourceID = focus
                }
                if let secondary = try validatedOptionalSourceID(rawSecondaryOption, in: project, label: secondaryOptionLabel) {
                    project.scenes[idx].secondarySourceID = secondary
                }
                if let focusRegionUpdate {
                    project.scenes[idx].focusRegion = focusRegionUpdate.value
                }
                if layoutID == "title-card" && project.scenes[idx].titleCard == nil {
                    project.scenes[idx].titleCard = CompositeTitleCard(title: command["title"] ?? project.name)
                }
            }

        case "focus":
            let time = parsedTime ?? 0
            if let requestedFocus = try validatedOptionalSourceID(command["focus"], in: project, label: "--focus") {
                let layoutID = command["layout"] ?? project.scene(at: time)?.layoutID ?? "presenter"
                guard project.layout(forID: layoutID) != nil else {
                    throw CLIError.usage("Unknown layout '\(layoutID)'.")
                }
                project = project.switchingLayout(
                    at: time,
                    layoutID: layoutID,
                    transitionIn: transition ?? .cut,
                    sceneID: command["id"]
                )
                if let idx = project.scenes.firstIndex(where: { abs($0.startSeconds - time) <= 1e-6 }) {
                    project.scenes[idx].focusSourceID = requestedFocus
                    if let secondary = try validatedOptionalSourceID(rawSecondaryOption, in: project, label: secondaryOptionLabel) {
                        project.scenes[idx].secondarySourceID = secondary
                    }
                    if let focusRegionUpdate {
                        project.scenes[idx].focusRegion = focusRegionUpdate.value
                    }
                }
            } else if let focusRegionUpdate {
                let targetIdx: Int? = if let id = command["id"] {
                    project.scenes.firstIndex(where: { $0.id == id })
                } else if let activeScene = project.scene(at: time) {
                    project.scenes.firstIndex(where: { $0.id == activeScene.id })
                } else {
                    nil
                }
                guard let idx = targetIdx else {
                    throw CLIError.usage("No scene found at \(time)s to apply --focus-region.")
                }
                project.scenes[idx].focusRegion = focusRegionUpdate.value
            } else {
                project = project.cyclingFocus(at: time, sceneID: command["id"])
            }

        case "title-card":
            guard let title = command["title"], !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError.usage("--title TEXT is required for --action title-card.")
            }
            let time = parsedTime ?? 0
            let duration = parsedDuration ?? 3.0
            let card = CompositeTitleCard(
                title: title,
                subtitle: command["subtitle"],
                speaker: command["speaker"],
                date: command["date"],
                background: try titleCardBackground(command, in: project, baseDirectory: baseDir) ?? .solid(hex: "#111318")
            )
            project = project.insertingTitleCard(
                card,
                at: time,
                durationSeconds: duration,
                transitionIn: transition ?? .cut,
                sceneID: command["id"],
                shiftTimeline: false
            )
            if let name = command["name"],
               let idx = project.scenes.firstIndex(where: { abs($0.startSeconds - time) <= 1e-6 }) {
                project.scenes[idx].name = name
            }

        case "cut-redo":
            guard !project.redoMarkers.isEmpty else {
                throw CLIError.usage("Project has no redo markers to cut back to.")
            }
            if let redoID = command["redo-id"], !project.redoMarkers.contains(where: { $0.id == redoID }) {
                throw CLIError.usage("Unknown redo marker id '\(redoID)'.")
            }
            project = project.cuttingBackToRedoMarker(command["redo-id"])

        case "remove-range":
            guard let rawStart = command["start"], let rawEnd = command["end"] else {
                throw CLIError.usage("--start SECONDS and --end SECONDS are required for --action remove-range.")
            }
            let start = try command.number(rawStart, in: 0...86_400, label: "start")
            let end = try command.number(rawEnd, in: 0...86_400, label: "end")
            guard end > start else {
                throw CLIError.usage("--end must be greater than --start.")
            }
            let baseDirectory = effectiveBaseDirectory(for: project, projectURL: projectURL)
            let sourceDurations = try await probedDurations(for: project, baseDirectory: baseDirectory)
            let sourceEdits: [String: CompositeSourceEditOverrides]
            if let workspace {
                let lock = try await WorkspaceLock.acquire(WorkspaceState.path(workspace))
                let state = try lock.load()
                workspaceLock = lock
                workspaceState = state
                sourceEdits = try resolveWorkspaceSourceEdits(
                    for: project.sources,
                    baseDirectory: baseDirectory,
                    sourceDurations: sourceDurations,
                    state: state
                )
            } else {
                sourceEdits = [:]
            }
            do {
                project = try CompositePlanner.removing(
                    [start..<end],
                    from: project,
                    sourceDurations: sourceDurations,
                    sourceEdits: sourceEdits
                )
            } catch let error as CompositeProjectError {
                throw mapProjectError(error)
            } catch {
                throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
            }
            emittedStep = AutomationCompositeStep(
                title: "Remove Passage",
                change: .removePassage(startSeconds: start, endSeconds: end)
            )

        default:
            throw CLIError.usage("Unsupported scene action '\(action)'.")
        }

        // Written first, so a workflow that can't be written leaves the project alone.
        let workflowPath: String? = if let emitPath = command["emit-workflow"], let emittedStep {
            try emitCompositeWorkflowStep(emittedStep, to: emitPath)
        } else {
            nil
        }

        let historyRecorded = try await saveCompositeEdit(
            command, label: sceneHistoryLabel(for: action), before: beforeProject, after: project,
            to: projectURL, workspace: workspace, workspaceLock: workspaceLock, workspaceState: workspaceState
        )

        var response: [String: Any] = [
            "path": projectURL.path,
            "action": action,
            "project": try json(project),
        ]
        if workspace != nil { response["historyRecorded"] = historyRecorded }
        if let workflowPath { response["workflowPath"] = workflowPath }
        return response
    }

    static func saveCompositeEdit(
        _ command: Invocation, label: String, before beforeProject: CompositeProject, after project: CompositeProject,
        to projectURL: URL, workspace: String?, workspaceLock: WorkspaceLock? = nil, workspaceState: WorkspaceState? = nil
    ) async throws -> Bool {
        if let workspace, project != beforeProject {
            let lock: WorkspaceLock
            var state: WorkspaceState
            if let existingLock = workspaceLock, let existingState = workspaceState {
                lock = existingLock
                state = existingState
            } else {
                lock = try await WorkspaceLock.acquire(WorkspaceState.path(workspace))
                state = try lock.load()
            }
            let beforeState = state
            let previousWorkspaceProject = state.compositeProject
            state.compositeProject = project
            let workspaceBeforeOverride: CompositeProject?? = (previousWorkspaceProject != beforeProject)
                ? .some(previousWorkspaceProject)
                : nil
            try WorkspaceHistory.recordCompositeProject(
                command: command.command.id,
                label: label,
                before: beforeProject,
                after: project,
                projectFilePath: projectURL.path,
                workspaceBefore: workspaceBeforeOverride,
                in: &state
            )
            try lock.save(state)
            do {
                try saveProject(project, to: projectURL)
            } catch {
                try? lock.save(beforeState)
                throw error
            }
            return true
        }
        try saveProject(project, to: projectURL)
        return false
    }

    private static func sceneHistoryLabel(for action: String) -> String {
        switch action {
        case "remove-range": "Remove Passage"
        case "cut-redo": "Cut Back to Redo Marker"
        case "title-card": "Insert Title Card"
        case "remove": "Delete Scene"
        case "cut": "Cut Scene"
        case "focus": "Cycle Focus"
        case "add": "Add Scene"
        default: "Update Scene"
        }
    }

    // MARK: - composite audio

    private static func mutateAudio(_ command: Invocation) throws -> [String: Any] {
        var (project, projectURL) = try loadProject(at: command.arguments[0])

        if let rawPrimary = command["primary-voice"] {
            if rawPrimary.lowercased() == "none" {
                project.audio.primaryVoiceSourceID = nil
            } else {
                guard project.source(forID: rawPrimary) != nil else {
                    throw CLIError.usage("Unknown source id '\(rawPrimary)' for --primary-voice.")
                }
                project.audio.primaryVoiceSourceID = rawPrimary
                project.audio.sourceMuted[rawPrimary] = false
            }
        }
        if let rawDuck = command["music-duck-db"] {
            project.audio.musicDuckDB = try command.number(rawDuck, in: -60...0, label: "music-duck-db")
        }
        if let rawFadeIn = command["fade-in"] {
            project.audio.fadeInSeconds = try command.number(rawFadeIn, in: 0...60, label: "fade-in")
        }
        if let rawFadeOut = command["fade-out"] {
            project.audio.fadeOutSeconds = try command.number(rawFadeOut, in: 0...60, label: "fade-out")
        }
        if let rawCeiling = command["ceiling-db"] {
            project.audio.ceilingDB = try command.number(rawCeiling, in: -24...0, label: "ceiling-db")
        }

        try saveProject(project, to: projectURL)
        return [
            "path": projectURL.path,
            "audio": try json(project.audio),
            "project": try json(project),
        ]
    }

    // MARK: - composite output

    private static func mutateOutput(_ command: Invocation) throws -> [String: Any] {
        var (project, projectURL) = try loadProject(at: command.arguments[0])

        if let rawWidth = command["width"] {
            project.output.width = try parseEvenDimension(rawWidth, label: "width", command: command)
        }
        if let rawHeight = command["height"] {
            project.output.height = try parseEvenDimension(rawHeight, label: "height", command: command)
        }
        if let rawFPS = command["fps"] {
            project.output.frameRate = try parseFrameRate(rawFPS)
        }
        if let rawContainer = command["container"] {
            let value = try command.choice(rawContainer.lowercased(), from: ["mp4", "mov"], label: "container")
            project.output.container = value == "mov" ? .mov : .mp4
        }
        if let rawCodec = command["codec"] {
            project.output.codec = try parseVideoCodec(rawCodec)
        }
        if let rawRange = command["dynamic-range"] {
            let value = try command.choice(rawRange.lowercased(), from: ["sdr", "hlg"], label: "dynamic-range")
            project.output.dynamicRange = value == "hlg" ? .hlg : .sdr
        }
        if let rawBitrate = command["bitrate"] {
            project.output.videoBitrate = try command.integer(rawBitrate, in: 100_000...500_000_000, label: "bitrate")
        }
        if let rawAudioCodec = command["audio-codec"] {
            let value = try command.choice(rawAudioCodec.lowercased(), from: ["aac", "pcm24"], label: "audio-codec")
            project.output.audioCodec = value == "pcm24" ? .pcm24 : .aac
        }
        if let rawEndPolicy = command["end-policy"] {
            project.output.endPolicy = try parseEndPolicy(rawEndPolicy)
        }
        if let rawHalfScale = command["half-scale-preview"] {
            project.output.halfScalePreview = try parseCLIBool(rawHalfScale, option: "half-scale-preview", command: command)
        }

        try saveProject(project, to: projectURL)
        return [
            "path": projectURL.path,
            "output": try json(project.output),
            "project": try json(project),
        ]
    }

    // MARK: - composite plan

    private static func plan(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let prepared = try await prepareExecution(
            projectArgument: command.arguments[0],
            command: command,
            workspace: workspace,
            requireFilesOnDisk: false
        )
        let plan = prepared.plan

        let scenesPayload: [[String: Any]] = try plan.scenes.map { scene in
            let slotsPayload: [[String: Any]] = try scene.slots.map { plannedSlot in
                var slotRow: [String: Any] = [
                    "role": plannedSlot.slot.role.rawValue,
                    "sourceID": plannedSlot.sourceID ?? NSNull(),
                    "frameTopLeft": rectJSON(plannedSlot.frameTopLeft),
                    "frameBottomLeft": rectJSON(plannedSlot.frameBottomLeft),
                ]
                if let sourceID = plannedSlot.sourceID {
                    slotRow["sourceTimeRange"] = sourceTimeRangeJSON(
                        for: sourceID,
                        sceneStart: scene.startTime,
                        sceneEnd: scene.endTime,
                        clock: plan.clock
                    )
                } else {
                    slotRow["sourceTimeRange"] = NSNull()
                }
                if let region = plannedSlot.focusRegion {
                    slotRow["focusRegion"] = try json(region)
                }
                return slotRow
            }

            var sceneRow: [String: Any] = [
                "sceneID": scene.sceneID,
                "startSeconds": scene.startTime.seconds,
                "endSeconds": scene.endTime.seconds,
                "durationSeconds": scene.duration.seconds,
                "layoutID": scene.layout.id,
                "layoutName": scene.layout.name,
                "transitionIn": transitionJSON(scene.transitionIn),
                "slots": slotsPayload,
            ]
            if let name = scene.name { sceneRow["name"] = name }
            if let focusID = scene.focusSourceID { sceneRow["focusSourceID"] = focusID }
            if let secondaryID = scene.secondarySourceID { sceneRow["secondarySourceID"] = secondaryID }
            if let focusRegion = scene.focusRegion { sceneRow["focusRegion"] = try json(focusRegion) }
            if let card = scene.titleCard { sceneRow["titleCard"] = try json(card) }
            return sceneRow
        }

        let audioVoicesPayload: [[String: Any]] = plan.audioVoices.map { voice in
            [
                "sourceID": voice.sourceID,
                "role": voice.role.rawValue,
                "masterOffsetSeconds": voice.masterOffset.seconds,
                "editedDurationSeconds": voice.editedDuration.seconds,
                "baseGain": voice.baseGain,
                "fadeInSeconds": voice.fadeInDuration,
                "fadeOutSeconds": voice.fadeOutDuration,
                "isPrimaryVoice": voice.isPrimaryVoice,
                "isDucked": voice.isDucked,
            ]
        }

        let resolutionWarnings = CompositeRegions.resolutionWarnings(
            for: plan,
            sourceNaturalSizes: prepared.sourceNaturalSizes
        )
        let durationSeconds = CompositeRegions.durationSecondsMap(
            from: plan.sourceDurations,
            project: plan.project,
            baseDirectory: prepared.baseDirectory
        )
        let privacyIssues = CompositeRegions.privacyIssues(
            in: plan.project,
            sourceDurations: durationSeconds,
            baseDirectory: prepared.baseDirectory
        )
        let privacySuggestionActive = !privacyIssues.isEmpty
        let timingMismatchWarning = CompositePlanner.videoTimingMismatchWarning(
            for: plan.project,
            sourceDurations: plan.sourceDurations,
            sourceEdits: prepared.sourceEdits
        )

        var response: [String: Any] = [
            "projectPath": prepared.projectURL.path,
            "projectID": plan.project.id,
            "name": plan.project.name,
            "durationSeconds": plan.duration.seconds,
            "frameCount": plan.frameCount,
            "canvasSize": [
                "width": Int(plan.canvasSize.width),
                "height": Int(plan.canvasSize.height),
            ],
            "frameRate": [
                "numerator": plan.frameRate.numerator,
                "denominator": plan.frameRate.denominator,
                "value": plan.frameRate.value,
            ],
            "ceilingDB": plan.ceilingDB,
            "workspaceApplied": workspace != nil,
            "appliedSourceEdits": prepared.sourceEdits.keys.sorted(),
            "scenes": scenesPayload,
            "chapters": plan.chapters.map(chapterPayload),
            "audioVoices": audioVoicesPayload,
            "resolutionWarnings": try json(resolutionWarnings),
            "warnings": timingMismatchWarning.map { [$0] } ?? [],
            "privacySuggestionActive": privacySuggestionActive,
            "privacyIssues": try json(privacyIssues),
            "privacyReviewNote": plan.project.privacyReviewNote ?? NSNull(),
        ]
        if let workflow = prepared.workflow {
            response["workflow"] = AutomationCommands.describe(workflow)
        }
        return response
    }

    // MARK: - composite frame

    private static func frame(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let outputURL = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        guard outputURL.pathExtension.lowercased() == "png" else {
            throw CLIError.usage("Composite frame output must be a .png file.")
        }
        let force = command["force"] != nil
        if !force {
            try Render.requireNewFile(outputURL)
        } else {
            try requireNotDirectory(outputURL)
        }
        let timeSeconds = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") } ?? 0

        let prepared = try await prepareExecution(
            projectArgument: command.arguments[1],
            command: command,
            workspace: workspace,
            requireFilesOnDisk: true
        )
        let plan = prepared.plan
        let masterTime = CMTime(seconds: timeSeconds, preferredTimescale: 600)
        let engine = GradeEngine(context: SharedCIContexts.working)

        let image: CIImage
        do {
            image = try await CompositeRender.renderFrame(
                plan: plan,
                at: masterTime,
                baseDirectory: prepared.baseDirectory,
                sourceEdits: prepared.sourceEdits,
                tokenContext: makeTokenContext(for: plan.project, baseDirectory: prepared.baseDirectory),
                engine: engine
            )
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "Composite frame rendering was cancelled.")
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        let canvasRect = CGRect(origin: .zero, size: plan.canvasSize)
        guard let cgImage = engine.context.createCGImage(
            image.cropped(to: canvasRect),
            from: canvasRect,
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        ) else {
            throw CLIError.failed("E_COMPOSITE", "Could not rasterize composited frame to CGImage.")
        }

        try writePNGAtomically(cgImage, to: outputURL, force: force)

        var response: [String: Any] = [
            "path": outputURL.path,
            "output": outputURL.path,
            "width": Int(plan.canvasSize.width),
            "height": Int(plan.canvasSize.height),
            "timeSeconds": timeSeconds,
        ]
        if let workflow = prepared.workflow {
            response["workflow"] = AutomationCommands.describe(workflow)
        }
        return response
    }

    // MARK: - composite run

    private static func runExport(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let outputURL = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        let ext = outputURL.pathExtension.lowercased()
        guard ext == "mp4" || ext == "mov" else {
            throw CLIError.usage("Composite export output must use .mp4 or .mov.")
        }
        let force = command["force"] != nil
        if !force {
            try Render.requireNewFile(outputURL)
        } else {
            try requireNotDirectory(outputURL)
        }

        var isFolder: ObjCBool = false
        let parentDir = outputURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parentDir.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw CLIError.usage("The output folder does not exist: \(parentDir.path).")
        }

        let prepared = try await prepareExecution(
            projectArgument: command.arguments[1],
            command: command,
            workspace: workspace,
            requireFilesOnDisk: true
        )
        let plan = prepared.plan
        guard plan.duration > .zero else {
            throw CLIError.failed("E_COMPOSITE", "Composite project has zero duration; add media or a timed scene before exporting.")
        }
        guard ext == plan.project.output.container.rawValue else {
            throw CLIError.usage(
                "Output extension .\(ext) does not match project container .\(plan.project.output.container.rawValue). " +
                "Update the container with `composite output` or use .\(plan.project.output.container.rawValue)."
            )
        }
        if let blocker = CompositeRegions.exportPrivacyBlocker(for: plan, baseDirectory: prepared.baseDirectory) {
            throw CLIError.failed("E_PRIVACY_CHECK", blocker.message)
        }

        let targetURL: URL
        let stageForReplace = force
        if stageForReplace {
            targetURL = parentDir.appendingPathComponent(
                ".\(outputURL.deletingPathExtension().lastPathComponent).tmp-\(UUID().uuidString).\(ext)"
            )
        } else {
            targetURL = outputURL
        }

        let includeChapters = command["no-chapters"] == nil
        let exportResult: CompositionExportResult
        do {
            exportResult = try await CompositeRender.export(
                plan: plan,
                to: targetURL,
                baseDirectory: prepared.baseDirectory,
                sourceEdits: prepared.sourceEdits,
                tokenContext: makeTokenContext(for: plan.project, baseDirectory: prepared.baseDirectory),
                includeChapters: includeChapters
            )
            if stageForReplace {
                try requireNotDirectory(outputURL)
                if Darwin.rename(targetURL.path, outputURL.path) != 0 {
                    let code = errno
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                        NSLocalizedDescriptionKey: String(cString: strerror(code)),
                    ])
                }
            }
        } catch is CancellationError {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw CLIError.failed("E_CANCELLED", "Composite export was cancelled.")
        } catch let failure as UnifyPublicationFailure where failure.errnoCode == EEXIST {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw CLIError.failed("E_EXISTS", "Output already exists at \(outputURL.path).")
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw CLIError.failed("E_EXISTS", "Output already exists at \(outputURL.path).")
        } catch let refused as CompositeExportPrivacyRefusedError {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw CLIError.failed("E_PRIVACY_CHECK", refused.blocker.message)
        } catch let cliError as CLIError {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw cliError
        } catch {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        var response: [String: Any] = [
            "destination": outputURL.path,
            "output": outputURL.path,
            "durationSeconds": exportResult.duration.seconds,
            "videoFramesWritten": exportResult.videoFramesWritten,
            "audioFramesWritten": exportResult.audioFramesWritten,
            "fileSizeBytes": exportResult.fileSizeBytes,
            "receipt": exportResult.receipt,
            "canvasSize": [
                "width": Int(exportResult.canvasSize.width),
                "height": Int(exportResult.canvasSize.height),
            ],
            "frameRate": [
                "numerator": exportResult.frameRate.numerator,
                "denominator": exportResult.frameRate.denominator,
                "value": exportResult.frameRate.value,
            ],
        ]
        if let workflow = prepared.workflow {
            response["workflow"] = AutomationCommands.describe(workflow)
        }
        return response
    }

    // MARK: - Shared Preparation & Workspace Edits

    private struct PreparedExecution {
        let projectURL: URL
        let baseDirectory: URL
        let plan: CompositePlan
        let sourceEdits: [String: CompositeSourceEditOverrides]
        let sourceNaturalSizes: [String: CGSize]
        let workflow: AutomationWorkflow?
    }

    /// How long each source file that exists plays, by source ID.
    private static func probedDurations(for project: CompositeProject, baseDirectory: URL) async throws -> [String: CMTime] {
        let existing = project.sources.filter {
            FileManager.default.fileExists(atPath: $0.resolvedURL(relativeTo: baseDirectory).path)
        }
        guard !existing.isEmpty else { return [:] }
        let probeProject = CompositeProject(
            name: project.name, sources: existing, sourceSessionDirectory: project.sourceSessionDirectory)
        return try await probeMetadata(for: probeProject, baseDirectory: baseDirectory).compactMapValues { probe in
            probe.duration.flatMap { $0.isNumeric && $0 > .zero ? $0 : nil }
        }
    }

    private static func prepareExecution(
        projectArgument: String,
        command: Invocation,
        workspace: String?,
        requireFilesOnDisk: Bool
    ) async throws -> PreparedExecution {
        var (project, projectURL) = try loadProject(at: projectArgument)
        let baseDirectory = effectiveBaseDirectory(for: project, projectURL: projectURL)

        let workflow = try resolveOptionalWorkflow(command)
        if let workflow {
            let preDurations = try await probedDurations(for: project, baseDirectory: baseDirectory)
            let preEdits: [String: CompositeSourceEditOverrides]
            if let workspace {
                let state = try await WorkspaceLock.acquire(WorkspaceState.path(workspace)).load()
                preEdits = try resolveWorkspaceSourceEdits(
                    for: project.sources,
                    baseDirectory: baseDirectory,
                    sourceDurations: preDurations,
                    state: state
                )
            } else {
                preEdits = [:]
            }
            do {
                project = try workflow.applyingComposite(
                    to: project,
                    sourceDurations: preDurations,
                    sourceEdits: preEdits
                )
            } catch let error as CompositeProjectError {
                throw mapProjectError(error)
            } catch {
                throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
            }
        }

        // Probe sources that exist on disk; fail early if rendering/exporting and files are missing.
        var existingSources: [CompositeSource] = []
        for source in project.sources {
            let resolvedURL = source.resolvedURL(relativeTo: baseDirectory)
            if FileManager.default.fileExists(atPath: resolvedURL.path) {
                existingSources.append(source)
            } else if requireFilesOnDisk {
                throw CLIError.failed("E_MEDIA", "Composite source '\(source.id)' is missing: \(resolvedURL.path).")
            }
        }

        var sourceDurations: [String: CMTime] = [:]
        var sourceNaturalSizes: [String: CGSize] = [:]
        if !existingSources.isEmpty {
            let probeProject = CompositeProject(
                name: project.name,
                sources: existingSources,
                sourceSessionDirectory: project.sourceSessionDirectory
            )
            let probes = try await probeMetadata(for: probeProject, baseDirectory: baseDirectory)
            for idx in project.sources.indices {
                let id = project.sources[idx].id
                guard let probe = probes[id] else { continue }
                project.sources[idx].isStillImage = probe.isStillImage
                project.sources[idx].hasAudio = probe.hasAudio || project.sources[idx].role == .voice || project.sources[idx].role == .music
                if let duration = probe.duration, duration.isNumeric, duration > .zero {
                    sourceDurations[id] = duration
                    if project.sources[idx].durationSeconds == nil {
                        project.sources[idx].durationSeconds = duration.seconds
                    }
                }
                if let size = probe.naturalSize, size.width > 0, size.height > 0 {
                    sourceNaturalSizes[id] = size
                    sourceNaturalSizes[project.sources[idx].path] = size
                    sourceNaturalSizes[probe.url.standardizedFileURL.path] = size
                }
            }
        }

        // Resolve saved per-file edits when `--workspace FILE` is supplied.
        let sourceEdits: [String: CompositeSourceEditOverrides]
        if let workspace {
            let state = try await WorkspaceLock.acquire(WorkspaceState.path(workspace)).load()
            sourceEdits = try resolveWorkspaceSourceEdits(
                for: project.sources,
                baseDirectory: baseDirectory,
                sourceDurations: sourceDurations,
                state: state
            )
        } else {
            sourceEdits = [:]
        }

        let plan: CompositePlan
        do {
            plan = try CompositePlanner.plan(
                project,
                sourceDurations: sourceDurations,
                sourceEdits: sourceEdits
            )
        } catch let error as CompositeProjectError {
            throw mapProjectError(error)
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        return PreparedExecution(
            projectURL: projectURL,
            baseDirectory: baseDirectory,
            plan: plan,
            sourceEdits: sourceEdits,
            sourceNaturalSizes: sourceNaturalSizes,
            workflow: workflow
        )
    }

    static func resolveWorkspaceSourceEdits(
        for sources: [CompositeSource],
        baseDirectory: URL,
        sourceDurations: [String: CMTime],
        state: WorkspaceState
    ) throws -> [String: CompositeSourceEditOverrides] {
        var overrides: [String: CompositeSourceEditOverrides] = [:]
        let styleURLs = state.styleURLs

        for source in sources {
            let url = source.resolvedURL(relativeTo: baseDirectory)
            let path = url.standardizedFileURL.path
            let hasSaved = state.decisions[path] != nil || state.files.contains(path)
            guard hasSaved else { continue }

            let grade: Grade
            do {
                grade = try state.decision(path).grade(library: styleURLs)
            } catch {
                throw CLIError.failed("E_LOOK", "Could not load saved edits for '\(source.id)' (\(path)): \(error.localizedDescription)")
            }

            let dur = sourceDurations[source.id]
                ?? source.durationSeconds.map { TimelineEdits.roundedTime($0) }
            let sourceOverrides = CompositeSourceEditOverrides.from(
                grade: grade,
                sourceDuration: dur
            )
            if !sourceOverrides.isEmpty {
                overrides[source.id] = sourceOverrides
            }
        }
        return overrides
    }

    // MARK: - Helpers

    private static func makeTokenContext(for project: CompositeProject, baseDirectory: URL? = nil) -> TextTokenContext {
        project.tokenContext(baseDirectory: baseDirectory)
    }

    static func loadProject(at rawPath: String) throws -> (project: CompositeProject, url: URL) {
        let url = URL(fileURLWithPath: WorkspaceState.path(rawPath))
        do {
            return (try CompositeProject.load(from: url), url)
        } catch let error as CompositeProjectError {
            throw mapProjectError(error)
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }
    }

    static func saveProject(_ project: CompositeProject, to url: URL) throws {
        do {
            try project.save(to: url)
            if url.lastPathComponent == ProjectPackageLayout.compositeProjectFileName {
                ProjectPackageStore.removeThumbnail(hiddenBy: project, in: url.deletingLastPathComponent())
            }
        } catch let error as CompositeProjectError {
            throw mapProjectError(error)
        } catch {
            throw CLIError.failed("E_IO", error.localizedDescription)
        }
    }

    private static func probeMetadata(
        for project: CompositeProject,
        baseDirectory: URL
    ) async throws -> [String: CompositeSourceProbe] {
        do {
            return try await CompositeRender.probeSourceMetadata(for: project, baseDirectory: baseDirectory)
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "Composite source probing was cancelled.")
        } catch {
            throw CLIError.failed("E_MEDIA", "Could not inspect Composite source media: \(error.localizedDescription)")
        }
    }

    private static func resolveOptionalWorkflow(_ command: Invocation) throws -> AutomationWorkflow? {
        guard let reference = command["workflow"] else {
            if command["saved"] != nil || command["library"] != nil {
                throw CLIError.usage("--saved and --library require --workflow.")
            }
            return nil
        }
        return try AutomationCommands.resolve(
            reference,
            saved: command["saved"] != nil,
            libraryPath: command["library"]
        )
    }

    static func effectiveBaseDirectory(for project: CompositeProject, projectURL: URL) -> URL {
        if let sessionDir = project.sourceSessionDirectory,
           !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        }
        return projectURL.deletingLastPathComponent().standardizedFileURL
    }

    static func requireNotDirectory(_ url: URL) throws {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            throw CLIError.failed("E_IO", "Cannot overwrite directory at '\(url.path)'.")
        }
    }

    private static func writePNGAtomically(_ cgImage: CGImage, to destination: URL, force: Bool) throws {
        try requireNotDirectory(destination)
        let parent = destination.deletingLastPathComponent()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue else {
            throw CLIError.usage("The output folder does not exist: \(parent.path).")
        }

        if force {
            let tempURL = parent.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
            do {
                try writePNG(cgImage, to: tempURL)
                try requireNotDirectory(destination)
                if Darwin.rename(tempURL.path, destination.path) != 0 {
                    let code = errno
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                        NSLocalizedDescriptionKey: String(cString: strerror(code)),
                    ])
                }
            } catch let cliError as CLIError {
                try? FileManager.default.removeItem(at: tempURL)
                throw cliError
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw CLIError.failed("E_IO", "Could not write PNG to '\(destination.path)': \(error.localizedDescription)")
            }
            return
        }

        let staging = try ExportStaging(beside: destination)
        defer { staging.finish() }
        let stagedFile = staging.url.appending(path: "frame.png")
        try staging.requireUnused(stagedFile)
        try writePNG(cgImage, to: stagedFile)
        try staging.recordWritten(stagedFile)
        try Render.withNewOutput(destination) {
            try staging.publish(stagedFile, to: destination)
        }
    }

    private static func writePNG(_ cgImage: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CLIError.failed("E_IO", "Could not create PNG destination at '\(url.path)'.")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw CLIError.failed("E_IO", "Could not finalize PNG at '\(url.path)'.")
        }
    }

    static func requireReadableFile(_ path: String) throws {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, FileManager.default.isReadableFile(atPath: path) else {
            throw CLIError.failed("E_MEDIA", "Source file is missing or unreadable: \(path).")
        }
    }

    private static func parseSourceRole(_ raw: String) throws -> CompositeSourceRole {
        guard let role = CompositeSourceRole(rawValue: raw.lowercased()) else {
            let valid = CompositeSourceRole.allCases.map(\.rawValue).joined(separator: ", ")
            throw CLIError.usage("--role must be one of \(valid).")
        }
        return role
    }

    private static func parseOptionalInputProfile(_ raw: String) throws -> InputProfile? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "none" || lower == "auto" {
            return nil
        }
        if let profile = InputProfile(cliName: lower) ?? InputProfile(rawValue: raw) {
            return profile
        }
        let choices = InputProfile.allCases.map(\.cliName).joined(separator: ", ")
        throw CLIError.usage("--input-profile must be none, auto, or one of \(choices).")
    }

    private static func parseEvenDimension(_ raw: String, label: String, command: Invocation) throws -> Int {
        let value = try command.integer(raw, in: 2...16_384, label: label)
        guard value.isMultiple(of: 2) else {
            throw CLIError.usage("--\(label) must be an even integer.")
        }
        return value
    }

    private static func parseFrameRate(_ raw: String) throws -> FrameRate {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case "23.976", "23.98": return .ntsc23_976
        case "24": return .rate24
        case "25": return .rate25
        case "29.97": return .ntsc29_97
        case "30": return .rate30
        case "47.952": return .ntsc47_952
        case "48": return .rate48
        case "50": return .rate50
        case "59.94": return .ntsc59_94
        case "60": return .rate60
        case "100": return .rate100
        case "119.88": return .ntsc119_88
        default:
            if let whole = Int(trimmed), (1...240).contains(whole) {
                return FrameRate(numerator: whole)
            }
            throw CLIError.usage("--fps must be a valid frame rate (e.g. 23.976, 24, 25, 29.97, 30, 50, 59.94, 60).")
        }
    }

    private static func parseVideoCodec(_ raw: String) throws -> MediaFormats.VideoCodec {
        switch raw.lowercased() {
        case "h264": return .h264
        case "hevc", "h265": return .hevc
        case "hevc10", "hevc-10bit": return .hevc10
        case "prores", "prores-422", "prores422": return .proRes
        case "prores-hq", "prores-422-hq", "prores422hq": return .proResHQ
        default:
            throw CLIError.usage("--codec must be one of h264, hevc, hevc10, prores, prores-hq.")
        }
    }

    private static func parseEndPolicy(_ raw: String) throws -> SourceEndPolicy {
        switch raw.lowercased() {
        case "hold", "holdlastframe", "hold-last-frame": return .holdLastFrame
        case "background", "showbackground", "show-background": return .showBackground
        default:
            throw CLIError.usage("--end-policy must be hold or background.")
        }
    }

    private static func parseTransition(_ command: Invocation) throws -> CompositeTransition? {
        let rawKind = command["transition"]
        let rawSeconds = command["transition-seconds"]
        if rawKind == nil && rawSeconds == nil {
            return nil
        }
        let kind = try command.choice((rawKind ?? "crossfade").lowercased(), from: ["cut", "crossfade"], label: "transition")
        if kind == "cut" {
            if rawSeconds != nil {
                throw CLIError.usage("--transition-seconds requires --transition crossfade.")
            }
            return .cut
        }
        let seconds = try rawSeconds.map { try command.number($0, in: 0...30, label: "transition-seconds") } ?? 0.5
        return .crossfade(durationSeconds: seconds)
    }

    private static func resolvedName(_ requested: String?, fallbackURL: URL) throws -> String {
        if let requested {
            let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CLIError.usage("--name must not be empty.") }
            return trimmed
        }
        let stem = fallbackURL.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "Untitled Composite" : stem
    }

    private static func resolvedNewSceneID(_ requested: String?, in project: CompositeProject) throws -> String {
        let existing = Set(project.scenes.map(\.id))
        if let requested {
            let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CLIError.usage("--id must not be empty.") }
            guard !existing.contains(trimmed) else {
                throw CLIError.usage("A scene with id '\(trimmed)' already exists.")
            }
            return trimmed
        }
        var counter = existing.count + 1
        while existing.contains("scene-\(counter)") {
            counter += 1
        }
        return "scene-\(counter)"
    }

    private static func validatedOptionalSourceID(
        _ raw: String?,
        in project: CompositeProject,
        label: String
    ) throws -> String? {
        guard let raw else { return nil }
        guard project.source(forID: raw) != nil else {
            throw CLIError.usage("Unknown source id '\(raw)' for \(label).")
        }
        return raw
    }

    /// Refuses a length the scene can't have: a title card has limits, and the next scene ends the one before it.
    /// `project` must have its scenes in order.
    private static func requireFullLength(_ seconds: Double, ofScene id: String, in project: CompositeProject) throws {
        guard let index = project.scenes.firstIndex(where: { $0.id == id }) else { return }
        let scene = project.scenes[index]
        let room = project.scenes.indices.contains(index + 1)
            ? project.scenes[index + 1].startSeconds - scene.startSeconds : .infinity
        let applied = min(scene.durationSeconds ?? room, room)
        guard abs(applied - seconds) > 1e-6 else { return }
        // Rounded towards the allowed side, so the length in the message works.
        let limit = (applied * 1000 + (applied < seconds ? 1e-3 : -1e-3))
            .rounded(applied < seconds ? .down : .up) / 1000
        throw CLIError.usage("Scene '\(id)' can last at \(applied < seconds ? "most" : "least") \(limit) seconds here. Nothing was changed.")
    }

    private static func sortScenes(_ project: inout CompositeProject) {
        project.scenes = project.scenes.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.startSeconds != rhs.element.startSeconds {
                    return lhs.element.startSeconds < rhs.element.startSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private static func defaultPrimaryVoiceID(in sources: [CompositeSource]) -> String? {
        if let voice = sources.first(where: { $0.role == .voice && !$0.audioMuted }) { return voice.id }
        if let camera = sources.first(where: { $0.role == .camera && $0.hasAudio && !$0.audioMuted }) { return camera.id }
        return sources.first(where: { $0.hasAudio && $0.role != .music && !$0.audioMuted })?.id
    }

    private static func rectJSON(_ rect: CGRect) -> [String: Double] {
        [
            "x": Double(rect.origin.x),
            "y": Double(rect.origin.y),
            "width": Double(rect.size.width),
            "height": Double(rect.size.height),
        ]
    }

    private static func transitionJSON(_ transition: CompositeTransition) -> [String: Any] {
        switch transition {
        case .cut:
            return ["kind": "cut", "durationSeconds": 0.0]
        case let .crossfade(duration):
            return ["kind": "crossfade", "durationSeconds": duration]
        }
    }

    private static func sourceTimeRangeJSON(
        for sourceID: String,
        sceneStart: CMTime,
        sceneEnd: CMTime,
        clock: MultiSourceTimelineClock
    ) -> [String: Any] {
        let slotID = SourceSlotID(sourceID)
        let startSample = clock.sampleTime(for: slotID, at: sceneStart)
        let endSample = clock.sampleTime(for: slotID, at: sceneEnd)
        let timeline = clock.source(for: slotID)
        let startSeconds: Double
        if let sample = startSample {
            startSeconds = sample.sourceTime.seconds
        } else if let timeline {
            startSeconds = max(0, sceneStart.seconds - timeline.masterOffset.seconds)
        } else {
            startSeconds = 0
        }
        let endSeconds: Double
        if let sample = endSample {
            endSeconds = sample.sourceTime.seconds
        } else if let timeline {
            let localEnd = max(0, sceneEnd.seconds - timeline.masterOffset.seconds)
            endSeconds = min(localEnd, timeline.timeMap.sourceDuration.seconds)
        } else {
            endSeconds = startSeconds
        }
        return [
            "startSeconds": startSeconds,
            "endSeconds": max(startSeconds, endSeconds),
            "isHeldAtEnd": endSample?.isHeld ?? false,
            "isFrozen": startSample?.isFrozen ?? false,
        ]
    }

    // MARK: - Single-Recording Regions Helpers (Plan 81)

    private struct LoadedRegionsFile {
        let stretches: [CompositeRegionStretch]
        let naturalSize: CGSize?
        let durationSeconds: Double?
        let silenceTrimStart: Double?
        let silenceTrimEnd: Double?
        let checkedRanges: [CompositeCheckedTimeRange]?
    }

    private static func detectionResultJSON(_ result: CompositeRegionDetectionResult) throws -> [String: Any] {
        let stretchesPayload: [[String: Any]] = try result.stretches.map { stretch in
            let regionsPayload: [[String: Any]] = try stretch.regions.map { region in
                var item: [String: Any] = [
                    "id": region.id,
                    "role": region.role.rawValue,
                    "rect": try json(region.rect),
                    "pixelSize": [
                        "width": region.pixelSize.width,
                        "height": region.pixelSize.height,
                    ],
                    "confidence": region.confidence,
                    "isPresenter": region.isPresenter,
                ]
                if let label = region.label { item["label"] = label }
                return item
            }
            var row: [String: Any] = [
                "id": stretch.id,
                "startSeconds": stretch.startSeconds,
                "endSeconds": stretch.endSeconds,
                "regions": regionsPayload,
            ]
            if stretch.isUnsure {
                row["isUnsure"] = true
            }
            if let note = stretch.note { row["note"] = note }
            if let sectionID = stretch.sectionID { row["sectionID"] = sectionID }
            return row
        }

        var payload: [String: Any] = [
            "recordingPath": result.recordingPath,
            "frameWidth": result.frameWidth,
            "frameHeight": result.frameHeight,
            "naturalSize": [
                "width": result.frameWidth,
                "height": result.frameHeight,
            ],
            "durationSeconds": result.durationSeconds,
            "sampleCount": result.sampleCount,
            "stretches": stretchesPayload,
            "silenceTrimStart": result.silenceTrimStart ?? NSNull(),
            "silenceTrimEnd": result.silenceTrimEnd ?? NSNull(),
            "checkedRanges": try json(result.checkedRanges),
        ]
        if let fullCount = result.fullAnalysisCount {
            payload["fullAnalysisCount"] = fullCount
        }
        return payload
    }

    private static func writeJSONObjectAtomically(_ object: Any, to destination: URL, force: Bool) throws {
        try requireNotDirectory(destination)
        let data: Data
        do {
            var encoded = try JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            encoded.append(0x0A)
            data = encoded
        } catch {
            throw CLIError.failed("E_IO", "Could not encode JSON for '\(destination.path)': \(error.localizedDescription)")
        }

        if force {
            let parent = destination.deletingLastPathComponent()
            let tempURL = parent.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
            do {
                try data.write(to: tempURL, options: .atomic)
                try requireNotDirectory(destination)
                if Darwin.rename(tempURL.path, destination.path) != 0 {
                    let code = errno
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                        NSLocalizedDescriptionKey: String(cString: strerror(code)),
                    ])
                }
            } catch let cliError as CLIError {
                try? FileManager.default.removeItem(at: tempURL)
                throw cliError
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw CLIError.failed("E_IO", "Could not write JSON to '\(destination.path)': \(error.localizedDescription)")
            }
            return
        }

        let staging = try ExportStaging(beside: destination)
        defer { staging.finish() }
        let stagedFile = staging.url.appending(path: "regions.json")
        try staging.requireUnused(stagedFile)
        try data.write(to: stagedFile)
        try staging.recordWritten(stagedFile)
        try Render.withNewOutput(destination) {
            try staging.publish(stagedFile, to: destination)
        }
    }

    private static func loadRegionsFile(at rawPath: String) throws -> LoadedRegionsFile {
        let resolvedPath = WorkspaceState.path(rawPath)
        let url = URL(fileURLWithPath: resolvedPath)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw CLIError.failed("E_IO", "Could not read regions file '\(resolvedPath)': \(error.localizedDescription)")
        }

        let decoder = JSONDecoder()
        let loaded: LoadedRegionsFile
        if let result = try? decoder.decode(CompositeRegionDetectionResult.self, from: data) {
            let size = (result.frameWidth > 0 && result.frameHeight > 0) ? result.naturalSize : nil
            loaded = LoadedRegionsFile(
                stretches: result.stretches,
                naturalSize: size,
                durationSeconds: result.durationSeconds > 0 ? result.durationSeconds : nil,
                silenceTrimStart: result.silenceTrimStart,
                silenceTrimEnd: result.silenceTrimEnd,
                checkedRanges: result.checkedRanges.isEmpty ? nil : result.checkedRanges
            )
        } else if let stretches = try? decoder.decode([CompositeRegionStretch].self, from: data) {
            loaded = LoadedRegionsFile(
                stretches: stretches,
                naturalSize: nil,
                durationSeconds: stretches.map(\.endSeconds).max(),
                silenceTrimStart: nil,
                silenceTrimEnd: nil,
                checkedRanges: nil
            )
        } else {
            throw CLIError.failed(
                "E_INVALID",
                "Regions file '\(resolvedPath)' must be a CompositeRegionDetectionResult JSON object or an array of stretches."
            )
        }

        try validateRegionStretches(loaded.stretches)
        return loaded
    }

    private static func validateRegionStretches(_ stretches: [CompositeRegionStretch]) throws {
        for stretch in stretches {
            guard !stretch.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError.failed("E_INVALID", "Regions file stretch id must not be empty.")
            }
            guard stretch.startSeconds.isFinite, stretch.startSeconds >= 0,
                  stretch.endSeconds.isFinite, stretch.endSeconds > stretch.startSeconds else {
                throw CLIError.failed(
                    "E_INVALID",
                    "Regions file stretch '\(stretch.id)' must have finite startSeconds < endSeconds."
                )
            }
            for region in stretch.regions {
                guard !region.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CLIError.failed("E_INVALID", "Regions file region id must not be empty.")
                }
                guard isValidRegionRect(region.rect) else {
                    throw CLIError.failed(
                        "E_INVALID",
                        "Regions file region '\(region.id)' rect must be a non-empty normalized rectangle within 0...1."
                    )
                }
                guard region.confidence.isFinite, (0.0...1.0).contains(region.confidence) else {
                    throw CLIError.failed(
                        "E_INVALID",
                        "Regions file region '\(region.id)' confidence must be finite and within 0...1."
                    )
                }
            }
        }
    }

    private static func isValidRegionRect(_ rect: CompositeRect) -> Bool {
        rect.x.isFinite && rect.y.isFinite &&
            rect.width.isFinite && rect.height.isFinite &&
            rect.x >= 0 && rect.y >= 0 &&
            rect.width > 0 && rect.height > 0 &&
            rect.x + rect.width <= 1.0 + 1e-9 &&
            rect.y + rect.height <= 1.0 + 1e-9
    }

    private static func parseFiniteNumber(_ raw: String, label: String) throws -> Double {
        guard let value = Double(raw), value.isFinite else {
            throw CLIError.usage("--\(label) must be a finite number.")
        }
        return value
    }

    private static func parseRegionRole(_ raw: String) throws -> CompositeRegionRole {
        guard let role = CompositeRegionRole(rawValue: raw.lowercased()) else {
            let valid = CompositeRegionRole.allCases.map(\.rawValue).joined(separator: ", ")
            throw CLIError.usage("--role must be one of \(valid).")
        }
        return role
    }

    private static func parseCleanupPreset(_ raw: String) throws -> CompositeCleanupPreset {
        guard let preset = CompositeCleanupPreset(rawValue: raw.lowercased()) else {
            let valid = CompositeCleanupPreset.allCases.map(\.rawValue).joined(separator: ", ")
            throw CLIError.usage("--preset must be one of \(valid).")
        }
        return preset
    }

    private static func parseHideOthers(_ raw: String) throws -> Bool {
        switch raw.lowercased() {
        case "cover", "on", "true":
            return true
        case "off", "none", "false":
            return false
        default:
            throw CLIError.usage("--hide-others must be cover or off.")
        }
    }

    private static func probeNaturalSizesAndDurations(
        for project: CompositeProject,
        baseDirectory: URL
    ) async -> (naturalSizes: [String: CGSize], sourceDurations: [String: CMTime]) {
        let (probes, _) = await CompositeRender.probeSourceMetadataResilient(for: project, baseDirectory: baseDirectory)
        var naturalSizes: [String: CGSize] = [:]
        var sourceDurations: [String: CMTime] = [:]
        for source in project.sources {
            guard let probe = probes[source.id] else { continue }
            if let size = probe.naturalSize, size.width > 0, size.height > 0 {
                naturalSizes[source.id] = size
                naturalSizes[source.path] = size
                naturalSizes[probe.url.standardizedFileURL.path] = size
            }
            if let dur = probe.duration, dur.isNumeric, dur > .zero {
                sourceDurations[source.id] = dur
            }
        }
        // Also probe any ignoreRegion parent paths that weren't already covered by project.sources.
        for ignore in project.ignoreRegions {
            let url = CompositeSource.resolveFilePath(ignore.sourcePath, relativeTo: baseDirectory)
            let canonical = url.standardizedFileURL.path
            if naturalSizes[ignore.sourcePath] != nil || naturalSizes[canonical] != nil {
                continue
            }
            guard FileManager.default.fileExists(atPath: canonical) else { continue }
            let probeSource = CompositeSource(id: ignore.id, path: ignore.sourcePath, role: .screen)
            if let probed = try? await CompositeRender.probeSource(probeSource, baseDirectory: baseDirectory),
               let size = probed.naturalSize, size.width > 0, size.height > 0 {
                naturalSizes[ignore.sourcePath] = size
                naturalSizes[canonical] = size
            }
        }
        return (naturalSizes, sourceDurations)
    }

    private static func buildRegionEntries(
        for project: CompositeProject,
        baseDirectory: URL,
        naturalSizes: [String: CGSize]
    ) throws -> [[String: Any]] {
        var entries: [[String: Any]] = []
        for source in project.sources {
            guard let region = source.region else { continue }
            let canonical = source.resolvedURL(relativeTo: baseDirectory).standardizedFileURL.path
            let natural = naturalSizes[source.id] ?? naturalSizes[source.path] ?? naturalSizes[canonical]
            let px = CompositeProject.regionPixelSize(for: region.rect, naturalSize: natural)
            var item: [String: Any] = [
                "id": source.id,
                "role": source.role.rawValue,
                "sourcePath": source.path,
                "rect": try json(region.rect),
                "pixelSize": [
                    "width": px.width,
                    "height": px.height,
                ],
                "startSeconds": region.startSeconds ?? NSNull(),
                "endSeconds": region.endSeconds ?? NSNull(),
                "label": (source.label ?? region.label) ?? NSNull(),
                "isPresenter": CompositeRegions.isConfirmedPresenter(source, in: project, baseDirectory: baseDirectory),
            ]
            if let conf = region.confidence {
                item["confidence"] = conf
            }
            entries.append(item)
        }
        for ignore in project.ignoreRegions {
            let canonical = CompositeRegions.canonicalFilePath(ignore.sourcePath, relativeTo: baseDirectory)
            let natural = naturalSizes[ignore.sourcePath] ?? naturalSizes[canonical]
            let px = CompositeProject.regionPixelSize(for: ignore.rect, naturalSize: natural)
            entries.append([
                "id": ignore.id,
                "role": CompositeRegionRole.ignore.rawValue,
                "sourcePath": ignore.sourcePath,
                "rect": try json(ignore.rect),
                "pixelSize": [
                    "width": px.width,
                    "height": px.height,
                ],
                "startSeconds": ignore.startSeconds ?? NSNull(),
                "endSeconds": ignore.endSeconds ?? NSNull(),
                "label": ignore.label ?? NSNull(),
                "isPresenter": false,
            ])
        }
        return entries
    }

    static func mapProjectError(_ error: CompositeProjectError) -> CLIError {
        switch error {
        case .ioFailed:
            return .failed("E_IO", error.localizedDescription)
        case .unsupportedVersion, .validationFailed:
            return .failed("E_INVALID", error.localizedDescription)
        }
    }
}
