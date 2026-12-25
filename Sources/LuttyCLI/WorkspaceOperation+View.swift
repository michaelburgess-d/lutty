import CoreImage
import CoreMedia
import Foundation
import LuttyCore
import LuttyTimeline

extension WorkspaceOperation {
    func renderFrame() async throws -> [String: Any] {
        let file = try state.item()
        let render = Render()
        var grade = try state.decision(file).grade(library: state.styleURLs)
        let output: String
        if id == "look preview" {
            var decision = state.decision(file)
            decision.look = try state.creative(args[0])
            grade = try decision.grade(library: state.styleURLs)
            if let strength = command["strength"] { grade.strength = try parseStrength(strength) }
            output = WorkspaceState.path(args[1])
        } else if id == "look compare" {
            _ = try command.choice(args[0], from: ["creative", "normalized"], label: "compare mode")
            grade.look = nil
            grade.styleLayers = []
            if args[0] == "normalized" { grade.autoMode = .off; grade.autoAdjustment = nil }
            output = WorkspaceState.path(args[1])
        } else {
            output = WorkspaceState.path(args[0])
        }
        let fileURL = URL(fileURLWithPath: file)
        let time = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
            ?? (GradeEngine.isVideo(fileURL) ? state.transport.time : nil)
        grade.textTokenContext = await TextCommands.tokenContext(for: file, in: state, overlays: grade.textOverlays)
        let replacementSession = GradeEngine.isVideo(fileURL)
            ? try await PictureReplacementRenderer.openForExport(of: grade, clipURL: fileURL) : nil
        defer { replacementSession?.close() }
        grade = try await render.prepare(grade, source: file)
        grade.pictureReplacementSession = replacementSession
        let frame = try await render.frame(file, at: time, grade: grade)
        var image = render.graded(frame, with: grade)
        try replacementSession?.checkFailure()
        if id == "view render" {
            let w = try command.integer(command["width"] ?? "960", in: 1...4096, label: "width")
            let h = try command.integer(command["height"] ?? "540", in: 1...4096, label: "height")
            let zoom = state.view.zoomMode == "actual" ? min(8, max(image.extent.width / Double(w), image.extent.height / Double(h))) : state.view.zoom
            // `--width` and `--height` are the canvas. The picture sits where the app's viewer would put it for this
            // layout (`pictureAnchor` in `view layout`).
            image = render.engine.viewport(image, size: CGSize(width: w, height: h), zoom: zoom,
                                           pan: CGSize(width: state.view.pan[0], height: state.view.pan[1]),
                                           anchor: PreviewLayout.resolve(columnLayoutInputs).pictureAnchor)
        } else if let value = command["long-edge"] {
            let edge = try command.integer(value, in: 1...4096, label: "long edge")
            let scale = min(1, Double(edge) / max(image.extent.width, image.extent.height))
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .cropped(to: CGRect(x: 0, y: 0, width: floor(image.extent.width * scale),
                                    height: floor(image.extent.height * scale)))
        }
        try render.write(image, to: output)
        return render.stillResult(image, file: output, time: frame.time)
    }

    mutating func changeView() throws -> (Any, WorkspaceState?) {
        switch id {
        case "view status": return (try json(state.view), nil)
        case "view page":
            let page = WorkspaceState.ViewState.page(named: args[0])
            let resolvedPage = try command.choice(page, from: WorkspaceState.ViewState.pages, label: "page")
            let section = try command["section"].map {
                try command.choice($0.lowercased(), from: WorkspaceState.ViewState.recordSections, label: "section")
            }
            if section != nil && resolvedPage != "record" {
                throw CLIError.usage("--section is only supported with view page record.")
            }
            state.view.navigate(to: resolvedPage)
            if resolvedPage == "record" {
                state.view.recordSection = section ?? state.view.recordSection ?? "capture"
            }
        case "view fullscreen":
            let choice = try command.choice(args[0], from: ["on", "off", "toggle"], label: "full screen")
            let show = choice == "on" || (choice == "toggle" && state.view.previewMode != .fullscreen)
            if show, state.current == nil { throw CLIError.usage("Select media before opening full-screen preview.") }
            state.view.setFullscreen(show)
            return (["previewMode": (state.view.previewMode ?? .editor).rawValue, "page": state.view.page], state)
        case "view gallery":
            // An alias for `view selector strip|rows`.
            let mode = try command.choice(args[0], from: PreviewGallery.allCases.map(\.rawValue), label: "media gallery")
            let gallery = PreviewGallery(rawValue: mode) ?? .filmstrip
            state.view.updateLayout { $0.setSelector(SelectorSize(gallery: gallery)) }
        case "view selector":
            let size = try command.choice(args[0], from: SelectorSize.allCases.map(\.rawValue), label: "selector size")
            let range = LayoutPreferences.gridFractionRange
            let fraction = try command["fraction"].map { try command.number($0, in: range, label: "grid fraction") }
            let video = try command["video"].map { try command.choice($0, from: ["row", "full"], label: "video strip") }
            if video != nil, size != SelectorSize.strip.rawValue {
                throw CLIError.usage("--video chooses the strip a video gets, so it needs view selector strip.")
            }
            state.view.updateLayout { preferences in
                preferences.setSelector(SelectorSize(rawValue: size) ?? .strip)
                if let video { preferences.setFullStripForVideo(video == "full") }
                if let fraction { preferences.setGridFraction(fraction) }
            }
        case "view lanes":
            let choice = try command.choice(args[0], from: ["on", "off", "toggle"], label: LayoutRegion.lanes.rawValue)
            let currentEffective = WorkspaceSurface.effectiveLanes(
                for: state.view.page,
                storedLanes: state.view.layoutPreferences.lanes,
                lanesOverride: state.view.surfaceLanesOverride
            )
            let nextLanes: Bool = switch choice {
            case "on": true
            case "off": false
            default: !currentEffective
            }
            state.view.updateLayout { $0.setShown(nextLanes, .lanes) }
            state.view.surfaceLanesOverride = WorkspaceSurface.lanesStartHidden(page: state.view.page) ? nextLanes : nil
        case "view inspector":
            let choice = try command.choice(args[0], from: ["on", "off", "toggle"], label: LayoutRegion.inspector.rawValue)
            state.view.inspectorAutoRevealed = nil
            state.view.updateLayout { preferences in
                switch choice {
                case "on": preferences.setShown(true, .inspector)
                case "off": preferences.setShown(false, .inspector)
                default: preferences.toggle(.inspector)
                }
            }
        case "view preview":
            let mode = try command.choice(args[0], from: PreviewArrangement.allCases.map(\.rawValue), label: "preview arrangement")
            let choices = LayoutPreferences.multiPerPageChoices.map(String.init)
            let perPage = try command["per-page"].map { Int(try command.choice($0, from: choices, label: "cells per page"))! }
            let page = try command["page"].map { try command.integer($0, in: 1...10_000, label: "page") }
            let style: MultiPreviewStyle? = try command["style"].map { raw in
                let chosen = try command.choice(raw, from: ["compare", "profile-grid"], label: "preview style")
                return chosen == "profile-grid" ? .profileGrid : .compare
            }
            let gridAspect: ProfileGridAspect? = try command["grid-aspect"].map { raw in
                let chosen = try command.choice(raw, from: ProfileGridAspect.allCases.map(\.rawValue), label: "grid aspect")
                return ProfileGridAspect(rawValue: chosen) ?? .threeByFour
            }
            let previous = state.view.layoutPreferences.multiPerPage
            state.view.updateLayout { preferences in
                preferences.setArrangement(PreviewArrangement(rawValue: mode) ?? .single)
                if let perPage { preferences.setMultiPerPage(perPage) }
                if let style { preferences.setMultiStyle(style) }
                if let gridAspect { preferences.setProfileGridAspect(gridAspect) }
            }
            if let page {
                state.view.multiPage = page
            } else if let perPage, perPage != previous {
                state.view.multiPage = nil
            }
        case "view overlay":
            // Only Info is an overlay. The preview's controls sit in a row below the preview and do not move, so the
            // retired `controls` name is a usage error like any other unknown overlay.
            let name = try command.choice(args[0], from: PreviewOverlay.allCases.map(\.rawValue), label: "overlay")
            let overlay = PreviewOverlay(rawValue: name) ?? .info
            let anchor = try command["anchor"].map {
                OverlayAnchor(rawValue: try command.choice($0, from: OverlayAnchor.allCases.map(\.rawValue), label: "anchor"))!
            }
            let hidden = try command["hidden"].map { try command.choice($0, from: ["on", "off"], label: "hidden") == "on" }
            state.view.updateLayout { preferences in
                if let anchor { preferences.moveOverlay(overlay, to: anchor) }
                if let hidden { preferences.setOverlayHidden(hidden, for: overlay) }
            }
        case "view safe-zone":
            let name = try command.choice(args[0], from: SafeZoneGuide.allCases.map(\.rawValue), label: "safe-zone guide")
            let guide = SafeZoneGuide(rawValue: name) ?? .off
            let gridCrop = try command["grid-crop"].map {
                try command.choice($0, from: ["on", "off"], label: "grid crop") == "on"
            }
            state.view.updateLayout { preferences in
                preferences.setSafeZoneGuide(guide)
                if let gridCrop { preferences.setShowReelGridCrop(gridCrop) }
            }
        case "view layout-reset":
            state.view.resetLayout()
            _ = try? SettingsStore.shared.reset(key: "appearance.layout.side")
        case "view zoom":
            switch args[0] {
            case "fit", "actual", "toggle":
                state.view.zoomMode = args[0] == "toggle" ? (state.view.zoomMode == "actual" ? "fit" : "actual") : args[0]
                state.view.zoom = 1
                state.view.pan = [0, 0]
            default:
                state.view.zoom = try command.number(args[0], in: 1...8, label: "zoom")
                state.view.zoomMode = "factor"
            }
        case "view pan":
            state.view.pan = try args.map { try command.number($0, in: -20_000...20_000, label: "pan") }
        default: break
        }
        return (try json(state.view), state)
    }

    /// Explicit workspace facts fed to the shared Core column-layout resolver (`PreviewLayout`). `view layout`
    /// measures the column from these, and `view render` places the picture by the same resolved `pictureAnchor`.
    /// The CLI does not open AVAssets to probe clip duration, so `durationReady` stays `true`.
    private var columnLayoutInputs: PreviewLayout.Inputs {
        let source = state.current.map { URL(fileURLWithPath: $0) }
        let hasMoments = state.current.map {
            state.moments(for: $0).moments.contains { $0.state != .dismissed }
        } ?? false
        let recordSection: RecordSection? = state.view.page == "record"
            ? (RecordSection(rawValue: state.view.recordSection ?? "capture") ?? .capture)
            : nil
        let recordPhase: RecordPhaseKind? = state.view.page == "record" ? .idle : nil
        var preferences = state.view.layoutPreferences
        if SettingsStore.shared.isOverridden("appearance.layout.side"),
           let side = SettingsStore.shared.string(for: "appearance.layout.side").flatMap(LayoutSide.init(rawValue:)) {
            preferences.setSide(side)
        }
        return PreviewLayout.Inputs(
            page: state.view.page,
            preferences: preferences,
            mode: state.view.previewMode ?? .editor,
            media: PreviewMediaKind(url: source),
            hasLibraryMedia: !state.files.isEmpty,
            hasStoredMoments: hasMoments,
            durationReady: true,
            recordSection: recordSection,
            recordPhase: recordPhase,
            lanesOverride: state.view.surfaceLanesOverride
        )
    }

    mutating func previewLayout() async throws -> (Any, WorkspaceState?) {
        let width = try command.number(command["width"] ?? "800", in: 1...32_768, label: "width")
        let height = try command.number(command["height"] ?? "600", in: 1...32_768, label: "height")
        var updatedState: WorkspaceState? = nil
        if let rawInspectorWidth = command["inspector-width"] {
            let trimmed = rawInspectorWidth.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed == "auto" {
                state.view.updateLayout { $0.setInspectorWidth(nil) }
            } else if let parsed = Double(trimmed), parsed.isFinite, parsed > 0 {
                state.view.updateLayout { $0.setInspectorWidth(parsed) }
            } else {
                throw CLIError.usage(
                    "inspector-width must be a positive finite number in points " +
                    "(clamped to \(Int(LayoutPreferences.inspectorWidthRange.lowerBound))...\(Int(LayoutPreferences.inspectorWidthRange.upperBound))) or auto."
                )
            }
            updatedState = state
        }
        let effectivePage: String
        if let rawPage = command["page"] {
            let normalized = WorkspaceState.ViewState.page(named: rawPage)
            effectivePage = try command.choice(normalized, from: WorkspaceState.ViewState.pages, label: "page")
        } else {
            effectivePage = state.view.page
        }
        let requestedRecordSection: RecordSection? = try command["record-section"].map { raw in
            let chosen = try command.choice(raw.lowercased(), from: RecordSection.allCases.map(\.rawValue), label: "record-section")
            return RecordSection(rawValue: chosen) ?? .capture
        }
        let requestedRecordPhase: RecordPhaseKind? = try command["record-phase"].map { raw in
            let chosen = try command.choice(raw.lowercased(), from: RecordPhaseKind.allCases.map(\.rawValue), label: "record-phase")
            return RecordPhaseKind(rawValue: chosen) ?? .idle
        }
        if (requestedRecordSection != nil || requestedRecordPhase != nil) && effectivePage != "record" {
            throw CLIError.usage("--record-section and --record-phase require --page record (or an active record page).")
        }
        var effectiveInputs = columnLayoutInputs
        effectiveInputs.page = effectivePage
        if effectivePage != state.view.page {
            effectiveInputs.lanesOverride = nil
        }
        if effectivePage == "record" {
            effectiveInputs.recordSection = requestedRecordSection
                ?? RecordSection(rawValue: state.view.recordSection ?? "capture")
                ?? .capture
            effectiveInputs.recordPhase = requestedRecordPhase ?? .idle
        } else {
            effectiveInputs.recordSection = nil
            effectiveInputs.recordPhase = nil
        }
        // Every tab shares one left-hand column: its content above one tray. `--width` and `--height` are the
        // column dimensions directly (never reduced by inspector width).
        let preview = PreviewLayout(in: CGSize(width: width, height: height), inputs: effectiveInputs)
        let preferences = preview.preferences
        let gallery = state.view.gallery
        let timelineHeightClass: NLELane.HeightClass = height < 800 ? .compact : .standard
        var layout: [String: Any] = [
            "page": effectivePage, "surface": preview.surface.rawValue, "previewMode": preview.mode.rawValue,
            "showsInspector": preview.showsInspector,
            "showsRail": preview.showsRail, "showsFilmstrip": preview.showsSelector,
            "showsTransport": preview.showsTransport, "trayTransport": preview.transport.rawValue,
            "traySelector": preview.selectorRole.rawValue,
            "selectorRole": preview.selectorRole.rawValue,
            "showsLanes": preview.showsLanes,
            "lanesHeight": preview.lanesHeight,
            "timelineHeightClass": timelineHeightClass.rawValue,
            "showsStyleCarousel": preview.showsStyleCarousel,
            "previewGallery": gallery.rawValue,
            "side": preview.side.rawValue,
            "inspectorWidth": preview.inspectorWidth.map { $0 as Any } ?? NSNull(),
            "statusTrays": "split",
            // `canvasHeight` is the primary content above the tray: the preview canvas on every stage tab (editing
            // tabs, Record, Batch, AI Generation, Workflows, Settings and Help) or the Unify preview and storyboard.
            "canvasHeight": preview.canvasHeight, "filmstripHeight": preview.filmstripHeight,
            "styleCarouselHeight": preview.styleCarouselHeight,
            "trayTop": preview.trayTop, "trayHeight": preview.trayHeight,
            // The preview's controls (Single | Multi, Enhance, Clean Up, Expand Preview and Full Screen) sit below
            // the canvas on the tabs that show it: in a clip's transport row, or in a row of their own for a still
            // or no media. `previewControlsHeight` is that own row's height, and 0 when the transport row holds them.
            "showsPreviewControls": preview.showsPreviewControls, "previewControlsHeight": preview.controlsRowHeight,
            // Where a fitted picture shorter than the canvas sits: `bottom` (on the transport or controls row) while
            // the tray shows the lanes or the selector, `center` otherwise and in full screen. `view render` uses it.
            "pictureAnchor": preview.pictureAnchor.rawValue,
        ]
        if effectivePage == "record" {
            layout["recordSection"] = (effectiveInputs.recordSection ?? .capture).rawValue
            layout["recordPhase"] = (effectiveInputs.recordPhase ?? .idle).rawValue
        }
        if let top = preview.previewControlsTop { layout["previewControlsTop"] = top }
        layout["selector"] = preview.selector.rawValue
        layout["usesMediaRow"] = preview.usesMediaRow
        layout["fullStripForVideo"] = preferences.fullStripForVideo
        if preview.selector == .grid { layout["gridFraction"] = preferences.gridFraction }
        layout["lanes"] = preview.effectiveLanes
        layout["infoArea"] = await buildInfoArea(page: effectivePage)
        layout["previewArrangement"] = preferences.arrangement.rawValue
        layout["multiPerPage"] = preferences.multiPerPage
        layout["multiStyle"] = preferences.multiStyle.rawValue
        layout["profileGridAspect"] = preferences.profileGridAspect.rawValue
        layout["overlays"] = Dictionary(uniqueKeysWithValues: PreviewOverlay.allCases.map { overlay in
            let placement = preferences.placement(for: overlay)
            return (overlay.rawValue, ["anchor": placement.anchor.rawValue, "hidden": placement.hidden] as [String: Any])
        })
        let explicitPreset = try command["preset"].map { try Preset.named($0) }
        let safeZonePreset = explicitPreset?.id ?? (preferences.safeZoneGuide == .followExportPreset ? state.lastExport?.preset : nil)
        let safeZoneBasePreset: String?
        if let explicitPreset {
            safeZoneBasePreset = explicitPreset.basePreset ?? explicitPreset.id
        } else if let safeZonePreset, safeZonePreset.hasPrefix(UserExportPreset.idPrefix) {
            safeZoneBasePreset = UserExportPresetStore.shared.preset(id: safeZonePreset)?.basePreset
        } else {
            safeZoneBasePreset = safeZonePreset
        }
        let resolvedSafeZone = preferences.safeZoneGuide.resolved(forExportPreset: safeZonePreset)
        layout["safeZoneGuide"] = preferences.safeZoneGuide.rawValue
        layout["safeZoneResolved"] = resolvedSafeZone.rawValue
        layout["safeZoneActive"] = resolvedSafeZone != .off
        layout["showReelGridCrop"] = preferences.showReelGridCrop
        if resolvedSafeZone != .off {
            let referenceFrame: CGRect = switch safeZoneBasePreset {
            case "instagram-feed": CGRect(x: 0, y: 0, width: 1080, height: 1350)
            case "instagram-portrait": CGRect(x: 0, y: 0, width: 1080, height: 1440)
            default: CGRect(x: 0, y: 0, width: 1080, height: 1920)
            }
            if let geometry = SafeZoneLayout.regions(
                for: preferences.safeZoneGuide,
                in: referenceFrame,
                exportPreset: safeZonePreset,
                showGridCrop: preferences.showReelGridCrop,
                topLeftOrigin: false
            ) {
                func normalized(_ rect: CGRect) -> [Double] {
                    [
                        Double(rect.minX / referenceFrame.width),
                        Double(rect.minY / referenceFrame.height),
                        Double(rect.width / referenceFrame.width),
                        Double(rect.height / referenceFrame.height),
                    ]
                }
                layout["safeRect"] = normalized(geometry.safeRect)
                layout["excludedRects"] = geometry.excludedRects.map { region -> [String: Any] in
                    ["role": region.role.rawValue, "rect": normalized(region.rect)]
                }
                if let gridRect = geometry.gridCropRect {
                    layout["gridCropRect"] = normalized(gridRect)
                }
                if let squareRect = geometry.squareCropRect {
                    layout["squareCropRect"] = normalized(squareRect)
                }
            }
        }
        if preview.showsSelector { layout["mediaSelectorTop"] = preview.mediaSelectorTop }
        // Hidden regions take no room and come back from the status line (Show Media, Show Timeline), which stays
        // on screen while either is hidden.
        layout["selectorCollapsed"] = preview.selectorCollapsed
        layout["lanesCollapsed"] = preview.lanesCollapsed
        if preview.showsSelector {
            if let rows = preview.selector.rowCount {
                layout["galleryRows"] = rows
            }
            layout["galleryThumbnailScale"] = preview.selector.thumbnailScale
        }
        if let shown = state.multiPreview(in: CGSize(width: width, height: preview.canvasHeight)) {
            let (multi, files) = shown
            layout["multiColumns"] = multi.columns
            layout["multiRows"] = multi.rows
            layout["multiCells"] = multi.cells.map { [$0.minX, $0.minY, $0.width, $0.height] }
            layout["multiPage"] = multi.page + 1
            layout["multiPages"] = multi.pageCount
            layout["multiFiles"] = files
        }
        if let profileGrid = state.profileGridPreview(in: CGSize(width: width, height: preview.canvasHeight)) {
            let (grid, files) = profileGrid
            layout["profileGridColumns"] = grid.columns
            layout["profileGridRows"] = grid.rows
            layout["profileGridCells"] = grid.cells.map { [$0.minX, $0.minY, $0.width, $0.height] }
            layout["profileGridFiles"] = files
            layout["profileGridContentHeight"] = Double(grid.contentHeight)
        }
        if preview.showsStyleCarousel { layout["styleCarouselTop"] = preview.styleCarouselTop }
        if preview.showsTransport { layout["transportTop"] = preview.transportTop }
        if let momentsLaneTop = preview.momentsLaneTop {
            layout["momentsLaneTop"] = momentsLaneTop
            layout["momentsLaneHeight"] = preview.momentsLaneHeight
        }
        if let timelineTop = preview.timelineTop { layout["timelineTop"] = timelineTop }
        if let audioLaneTop = preview.audioLaneTop { layout["audioLaneTop"] = audioLaneTop }
        return (layout, updatedState)
    }

    private func buildInfoArea(page: String) async -> [String: Any] {
        let isReferenceTab = page == "settings" || page == "help" || page == "updates"

        let currentEditInput: EditSummaryInput? = state.current.map { current in
            let grade = (try? state.decision(current).grade(library: state.styleURLs)) ?? Grade()
            let untouched = (try? AdditionalCommands.defaultDecision(current, state: state)
                .grade(library: state.styleURLs)) ?? Grade()
            return EditSummaryInput(
                grade: grade, moments: state.moments(for: current),
                sourceDefault: EditState.SourceDefault(untouched: untouched, source: URL(fileURLWithPath: current))
            )
        }

        let identityValue: Any
        if let current = state.current {
            let url = URL(fileURLWithPath: current)
            let isEdited = currentEditInput.map(EditSummaryGenerator.isEdited) ?? false
            identityValue = [
                "fileName": url.lastPathComponent,
                "path": current,
                "mediaKind": PreviewMediaKind(url: url).rawValue,
                "isEdited": isEdited,
                "muted": isReferenceTab,
            ] as [String: Any]
        } else {
            identityValue = NSNull()
        }

        let scopeValue: Any
        let appliedValue: [[String: Any]]
        let progressValue: Any
        let recoveryValue: [String]

        if isReferenceTab {
            scopeValue = NSNull()
            appliedValue = []
            progressValue = NSNull()
            recoveryValue = []
        } else {
            let filteredFiles = state.filtered()
            let filterActive = state.filter.kind != "all" || !state.filter.search.isEmpty || state.filter.mark != nil
            let selectedCount = state.selected.count
            let totalCount = state.pictures.count
            let shownCount: Int? = (filterActive || filteredFiles.count != totalCount) ? filteredFiles.count : nil
            if selectedCount == 0 && shownCount == nil && !filterActive {
                scopeValue = NSNull()
            } else {
                var parts: [String] = []
                if selectedCount > 0 { parts.append("\(selectedCount) selected") }
                if let shownCount { parts.append("\(shownCount) of \(totalCount) shown") }
                if filterActive { parts.append("Filtered") }
                var scope: [String: Any] = [
                    "selectedCount": selectedCount,
                    "totalCount": totalCount,
                    "filtered": filterActive,
                    "summary": parts.joined(separator: " · "),
                ]
                if let shownCount { scope["shownCount"] = shownCount }
                scopeValue = scope
            }

            if let currentEditInput {
                let line = EditSummaryGenerator.editsLine(for: currentEditInput)
                appliedValue = line.segments.map { segment in
                    [
                        "title": segment.title,
                        "sectionID": segment.sectionID,
                        "scope": segment.scope.rawValue,
                    ] as [String: Any]
                }
            } else {
                appliedValue = []
            }

            let activeStatuses: Set<String> = ["queued", "running", "cancelling", "waiting", "rendering", "publishing"]
            let activeExports = state.jobs.count { activeStatuses.contains($0.status.lowercased()) }
            let pausedExports = state.jobs.count { $0.status.lowercased() == "paused" }
            let schedulerSummary = await AnalysisScheduler.shared.statusSummary()
            let totalActive = activeExports + schedulerSummary.activeCount
            let totalPaused = pausedExports + schedulerSummary.pausedCount
            if totalActive == 0 && totalPaused == 0 {
                progressValue = NSNull()
            } else {
                var parts: [String] = []
                if totalActive > 0 { parts.append(totalActive == 1 ? "1 job" : "\(totalActive) jobs") }
                if totalPaused > 0 { parts.append("\(totalPaused) paused") }
                progressValue = [
                    "summary": parts.joined(separator: " · "),
                    "activeCount": totalActive,
                    "pausedCount": totalPaused,
                    "isPaused": totalActive == 0 && totalPaused > 0,
                ] as [String: Any]
            }

            var recovery: [String] = []
            let missingCount = state.files.count { !VirtualCopyKey.isCopy($0) && !FileManager.default.fileExists(atPath: $0) }
            if missingCount > 0 {
                recovery.append(missingCount == 1 ? "1 missing media file" : "\(missingCount) missing media files")
            }
            if let pausedVolumes = state.pausedExportVolumes, !pausedVolumes.isEmpty {
                recovery.append("Exports paused — low disk space")
            }
            recoveryValue = recovery
        }

        let versionValue = Self.runningVersionLabel()
        return [
            "identity": identityValue,
            "scope": scopeValue,
            "applied": appliedValue,
            "mode": NSNull(),
            "progress": progressValue,
            "recovery": recoveryValue,
            "version": versionValue,
        ]
    }

    private static func runningVersionLabel(bundle: Bundle = .main) -> String {
        let shortVersion = ReleaseChangelog.bundleShortVersion(bundle: bundle)
        let rawBuild = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSHA = (bundle.object(forInfoDictionaryKey: "LuttyGitSHA") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let buildNumber: String? = if let rawBuild, !rawBuild.isEmpty, rawBuild != "0" {
            rawBuild
        } else if let rawSHA, !rawSHA.isEmpty {
            rawSHA
        } else {
            nil
        }
        if let shortVersion, shortVersion.lowercased() != "dev" {
            let normalized: String
            if shortVersion.count >= 2,
               shortVersion.first == "v" || shortVersion.first == "V",
               let second = shortVersion.dropFirst().first, second.isNumber {
                normalized = String(shortVersion.dropFirst())
            } else {
                normalized = shortVersion
            }
            return "v\(normalized)"
        }
        if let buildNumber {
            return "dev (\(buildNumber))"
        }
        return "dev"
    }

    mutating func transport() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "transport status":
            var result = try json(state.transport) as! [String: Any]
            if let selected = state.current, GradeEngine.isVideo(URL(fileURLWithPath: selected)) {
                let url = URL(fileURLWithPath: selected)
                let edits = state.decision(selected).timeline ?? TimelineEdits()
                if edits.hasRetimeEdits {
                    let frames = try await VideoFrameTimeline.load(from: url)
                    result["duration"] = try await frames.retimedSegments(for: edits).last?.end
                    result["fps"] = await frames.fps
                } else {
                    let info = try await GradeEngine.videoInfo(url)
                    result["duration"] = edits.duration(sourceDuration: info.duration)
                    result["fps"] = info.fps
                }
            }
            return (result, nil)
        case "transport speed":
            _ = try state.video()
            let speed = try command.number(args[0], in: -8...8, label: "speed")
            guard (PlaybackRates.forward + [4, 8]).contains(abs(speed)) else {
                throw CLIError.usage("Use 0.1, 0.33, 1, 1.5, 2, or 3 for forward playback. Reverse and 4×/8× are planned.")
            }
            state.transport.speed = speed
        case "transport pause":
            state.transport.playing = false
        case "transport play":
            let video = try state.video()
            let seconds = try command.number(command["seconds"] ?? "0.35", in: 0.15...30, label: "seconds")
            let result = try await Playback.play(video, from: state.transport.time,
                                                 rate: state.transport.speed, seconds: seconds,
                                                 timeline: state.decision(video.path).timeline ?? TimelineEdits())
            state.transport.time = result.position
            state.transport.playing = false
            return (try json(result), state)
        default:
            let file = try state.video()
            let info = try await GradeEngine.videoInfo(file)
            let render = Render()
            let grade = try state.decision(file.path).grade(library: state.styleURLs)
            let frames = grade.timeline.hasRetimeEdits ? try await VideoFrameTimeline.load(from: file) : nil
            let retimedEnd = try await frames?.retimedSegments(for: grade.timeline).last?.endTime
            let duration = retimedEnd?.seconds ?? grade.timeline.duration(sourceDuration: info.duration)
            let time: Double
            if id == "transport step" {
                let steps = try command.integer(args[0], in: -10_000...10_000, label: "frames")
                if let frames, let retimedEnd {
                    guard let sample = await frames.retimedTime(from: state.transport.time, by: steps, end: retimedEnd) else {
                        throw CLIError.failed("E_PLAYBACK", "Could not step on the retimed frame grid.")
                    }
                    time = sample.seconds
                } else if grade.timeline.changesPlayback {
                    time = min(duration, max(0, state.transport.time + Double(steps) / info.fps))
                } else {
                    let timeline = try await VideoFrameTimeline.load(from: file)
                    time = try await timeline.steppedTime(from: state.transport.time, by: steps)
                }
            } else {
                time = try command.number(args[0], in: 0...duration, label: "time")
            }
            let frame = try await render.frame(file.path, at: time, grade: grade, scrub: true)
            state.transport.time = frame.time ?? time
            state.transport.playing = false
            var status: [String: Any] = ["time": state.transport.time, "duration": duration, "speed": state.transport.speed]
            if id == "transport scrub", args.count == 2 {
                let output = WorkspaceState.path(args[1])
                var scrubbedGrade = grade
                scrubbedGrade.textTokenContext = await TextCommands.tokenContext(
                    for: file.path, in: state, overlays: scrubbedGrade.textOverlays
                )
                let readyGrade = try await render.prepare(scrubbedGrade, source: file.path)
                let graded = render.graded(frame, with: readyGrade)
                try render.write(graded, to: output)
                status["output"] = output
            }
            return (status, state)
        }
        return (try json(state.transport), state)
    }
}
