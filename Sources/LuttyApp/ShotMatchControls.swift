import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

// Shot Match UI (Plan 31, Stages 3–4): Styles' Match to… button and reference picker, the Match Layer card,
// the media selector's match commands and Batch's Match section. Every commit goes through the Workspace API in
// `WorkspaceShotMatch.swift`, so each is one undo step, recorded by Automation and mirrored by `grade match`.

// MARK: - Workspace entry points

@MainActor
extension Workspace {
    /// Opens Styles' Match to… picker (`⌥M`, the palette and the tutorial use this too). Styles, its inspector and
    /// the Style Controls section are shown first, so the popover has its button to anchor to.
    func openMatchPicker(pendingReference: URL? = nil) {
        guard selection != nil else {
            status = "Select a photo or video to match."
            return
        }
        if page != .looks { page = .looks }
        if !layout.inspector { layout.inspector = true }
        LuttySectionRegistry.open("styles.controls")
        if let pendingReference { shotMatchState.pendingReference = pendingReference }
        shotMatchState.errorMessage = nil
        shotMatchState.isPickerPresented = true
        tutorials.perform(.openMatchPicker)
    }

    /// Matches the current item (or the active shot) to `reference` from a picker or menu, then shows the Match
    /// Layer card and the side-by-side comparison.
    func matchCurrent(to reference: ShotMatchReferenceSource, referenceMode: ShotMatchReference.Mode = .graded) {
        shotMatchState.isPickerPresented = false
        shotMatchState.pendingReference = nil
        LuttySectionRegistry.open("styles.layers")
        applyShotMatch(from: reference, referenceMode: referenceMode)
        // Only a match that actually started counts; a refused one has already set its error message.
        if shotMatchState.isRunning { tutorials.perform(.selectMatchReference) }
    }

    /// Asks for an external still with the standard open panel. Nil when cancelled.
    static func chooseMatchReferenceStill() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose a Reference Still"
        panel.message = "Match colour and exposure to a JPEG, PNG, TIFF, HEIF or RAW image."
        panel.prompt = "Use as Reference"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image, .rawImage, .movie]
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Whether the media selector's Match All Selected to This applies to `url`: two or more selected, at least one
    /// other than the clicked hero.
    func canMatchSelection(to url: URL) -> Bool {
        batchSelection.count >= 2 && batchSelection.contains { $0 != url }
    }
}

// MARK: - Formatting

enum ShotMatchFormat {
    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    static func ev(_ value: Double) -> String {
        value.formatted(.number.sign(strategy: .always(includingZero: false)).precision(.fractionLength(2))) + " EV"
    }

    /// Warmth, tint and contrast in the Picture sliders' ±100 display scale.
    static func signed(_ value: Double) -> String {
        let scaled = Int((value * 100).rounded())
        return scaled > 0 ? "+\(scaled)" : "\(scaled)"
    }

    static func time(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let minutes = Int(clamped) / 60
        let rest = clamped - Double(minutes * 60)
        return String(format: "%02d:%05.2f", minutes, rest)
    }

    static func modeTitle(_ mode: ShotMatchReference.Mode) -> String {
        mode == .graded ? "Graded" : "Source"
    }

    static func referenceName(_ reference: ShotMatchReference) -> String {
        if let summary = reference.sourceSummary, !summary.isEmpty { return summary }
        return reference.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Reference"
    }

    static func fineTuneSummary(_ parameters: ShotMatchParameters) -> String {
        "EV \(parameters.effectiveExposureEV.formatted(.number.sign(strategy: .always(includingZero: false)).precision(.fractionLength(2))))"
            + " · Warm \(signed(parameters.effectiveWarmth)) · Tint \(signed(parameters.effectiveTint))"
    }
}

// MARK: - Match to… (beside Auto)

/// The Match to… button beside Auto in Style Controls, with its reference picker popover. In Shot scope it matches
/// only the shot under the playhead (`Workspace.activeShotMatchScopeSectionID`).
struct MatchToReferenceButton: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        let shotTitle = workspace.activeShotPictureShot.map { "Shot \($0.index)" }
        let scope = workspace.activeShotMatchScopeSectionID == nil ? "this item" : (shotTitle ?? "this shot")
        HStack(spacing: 4) {
            LuttyIconButton(title: "Match to…", systemImage: "rectangle.split.2x1",
                            detail: "Match exposure, white balance, and colour of \(scope) to a reference frame. "
                                + "On-device · Classical Oklab + Vision.",
                            shortcut: .matchToReference, showsTitle: true) {
                if workspace.shotMatchState.isPickerPresented {
                    workspace.shotMatchState.isPickerPresented = false
                } else {
                    workspace.openMatchPicker()
                }
            }
            .accessibilityLabel("Match to Reference")
            .accessibilityValue(workspace.activeShotMatchScopeSectionID == nil ? "Clip" : (shotTitle ?? "Shot"))
            .disabled(workspace.selection == nil || !workspace.canEditActiveShotMatch
                      || workspace.shotMatchState.isRunning)
            .popover(isPresented: Binding(get: { workspace.shotMatchState.isPickerPresented },
                                          set: { workspace.shotMatchState.isPickerPresented = $0 }),
                     arrowEdge: .bottom) {
                MatchReferencePickerPopover(workspace: workspace)
            }
            .tutorialTarget(tutorials.expected == .selectMatchReference ? .selectMatchReference : .openMatchPicker)
            if workspace.shotMatchState.showSpinner, workspace.shotMatchState.phase == .matchingSingle {
                ProgressView().controlSize(.small).accessibilityLabel("Matching")
            }
        }
    }
}

/// Progress, failure and cancellation notes for Shot Match, under the Auto row. A first match has no card yet, so
/// its spinner, error and cancel live here.
struct ShotMatchStatusNotes: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let state = workspace.shotMatchState
        if state.phase == .matchingSingle, state.showSpinner {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("Matching…").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
                LuttyIconButton(title: "Cancel Match", systemImage: "xmark.circle",
                                detail: "Stop matching. Nothing is changed.", showsTitle: true,
                                action: workspace.cancelShotMatch)
            }
            .accessibilityElement(children: .contain)
        } else if let error = state.errorMessage {
            VStack(alignment: .leading, spacing: 6) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                LuttyIconButton(title: "Pick Another Reference…", systemImage: "photo.on.rectangle",
                                detail: "Choose a different reference frame.", showsTitle: true) {
                    workspace.openMatchPicker()
                }
                .disabled(workspace.selection == nil)
            }
        } else if let summary = state.lastSummary, state.phase == .idle, summary.contains("cancelled") {
            Text(summary).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Reference picker

/// The Pick Reference popover: a library item, a frame of this clip (the playhead or another shot), or an imported
/// still. Choosing one starts the match at once and opens the side-by-side comparison.
struct MatchReferencePickerPopover: View {
    @ObservedObject var workspace: Workspace
    /// Popover-local choices. The repo builds without Xcode's SwiftUI macro plugin, so no `@State`.
    @MainActor private final class Choices: ObservableObject {
        @Published var includeGrade = true
        @Published var filter = ""
    }

    @StateObject private var choices = Choices()

    private var mode: ShotMatchReference.Mode { choices.includeGrade ? .graded : .source }
    private var filter: String { choices.filter }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(LuttyTheme.bodyFont.weight(.semibold))
                Text("On-device · Classical Oklab + Vision")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            }
            if let pending = workspace.shotMatchState.pendingReference {
                LuttyIconButton(title: "Match to \(workspace.mediaTitle(pending))", systemImage: "checkmark.circle",
                                detail: "Use the item you chose in the media selector as the reference.",
                                prominent: true, showsTitle: true) {
                    workspace.matchCurrent(to: .file(url: pending), referenceMode: mode)
                }
            }
            librarySection
            if workspace.isVideo { thisClipSection }
            Divider()
            LuttyIconButton(title: "Import Still Reference…", systemImage: "square.and.arrow.down",
                            detail: "Choose an external JPEG, PNG, TIFF, HEIF or RAW frame.", showsTitle: true) {
                workspace.shotMatchState.isPickerPresented = false
                guard let url = Workspace.chooseMatchReferenceStill() else { return }
                workspace.matchCurrent(to: .file(url: url), referenceMode: mode)
            }
            Toggle("Include Reference Grade", isOn: $choices.includeGrade)
                .toggleStyle(.checkbox)
                .font(LuttyTheme.secondaryFont)
                .optionTooltip("Include Reference Grade",
                               detail: "Match to the reference's graded look. Off matches its ungraded camera image, "
                                   + "so you can match exposure and white balance first and share a style afterwards.")
                .accessibilityLabel("Match Reference Grade Mode")
                .accessibilityValue(choices.includeGrade ? "Graded" : "Source")
        }
        .padding(14)
        .frame(width: 300)
        .onDisappear { workspace.shotMatchState.pendingReference = nil }
    }

    private var title: String {
        if let sectionID = workspace.activeShotMatchScopeSectionID,
           let shot = workspace.shotPictureShots.first(where: { $0.sectionID == sectionID }) {
            return "Match Shot \(shot.index) to…"
        }
        return "Match to…"
    }

    private var candidates: [URL] {
        let others = workspace.media.filter { $0 != workspace.selection }
        guard !filter.isEmpty else { return others }
        return others.filter { workspace.mediaTitle($0).localizedCaseInsensitiveContains(filter) }
    }

    @ViewBuilder private var librarySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("From Library").font(LuttyTheme.secondaryFont.weight(.semibold))
            let others = workspace.media.filter { $0 != workspace.selection }
            if others.isEmpty {
                Text("Add another photo or clip, or match to another frame in this clip or import a still reference.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if others.count > 8 {
                    TextField("Filter library", text: $choices.filter)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Filter Library References")
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(candidates, id: \.self) { url in
                            libraryRow(url)
                        }
                    }
                }
                .frame(maxHeight: 200)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Library References")
            }
        }
    }

    private func libraryRow(_ url: URL) -> some View {
        let video = GradeEngine.isVideo(url)
        let guided = workspace.tutorials.expected == .selectMatchReference && workspace.tutorials.isTutorialSample(url)
        return Button {
            workspace.matchCurrent(to: .file(url: url), referenceMode: mode)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: video ? "film" : "photo").frame(width: 18).foregroundStyle(LuttyTheme.secondary)
                Text(workspace.mediaTitle(url)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(LuttyTheme.secondaryFont)
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background { if guided { LuttyTheme.optionSurface(selected: true, cornerRadius: 5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(workspace.mediaTitle(url))
        .accessibilityValue(video ? "Video" : "Photo")
        .accessibilityHint("Matches the current item to this \(video ? "clip's representative frames" : "photo").")
        .help(video ? "Match to this clip's representative frames." : "Match to this photo.")
    }

    @ViewBuilder private var thisClipSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Frame in This Clip").font(LuttyTheme.secondaryFont.weight(.semibold))
            if let selection = workspace.selection {
                LuttyIconButton(title: "Frame at Playhead (\(ShotMatchFormat.time(workspace.playhead)))",
                                systemImage: "camera.viewfinder",
                                detail: "Use the frame under the playhead as the reference.", showsTitle: true) {
                    workspace.matchCurrent(to: .file(url: selection, frameTime: workspace.playhead), referenceMode: mode)
                }
            }
            let activeShot = workspace.activeShotMatchScopeSectionID
            let shots = workspace.shotPictureShots.filter { $0.sectionID != activeShot }
            if workspace.shotPictureShots.count > 1 {
                ForEach(shots, id: \.sectionID) { shot in
                    LuttyIconButton(title: "Shot \(shot.index)", systemImage: "film.stack",
                                    detail: "Use the middle frame of Shot \(shot.index) as the reference.",
                                    showsTitle: true) {
                        workspace.matchCurrent(to: .shotInCurrentClip(sectionID: shot.sectionID), referenceMode: mode)
                    }
                }
            }
        }
    }
}

// MARK: - Match Layer card

/// The Match Layer card above the style layer stack: enable, reference summary, compare, recompute and remove in
/// its header; Strength, Tone, Color and Skin-Aware; and a Match Fine-Tune group whose sliders reset to the computed
/// match. Sliders coalesce each drag into one undo entry through `Workspace.sliderEditing`, as Style Controls do.
struct MatchLayerCard: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        if let layer = workspace.activeShotMatch {
            card(layer, shotID: workspace.activeShotMatchScopeSectionID)
                .disabled(workspace.selection == nil || !workspace.canEditActiveShotMatch)
        }
    }

    private var scopeTitle: String {
        guard workspace.activeShotMatchScopeSectionID != nil else { return "Shot Match" }
        return workspace.activeShotPictureShot.map { "Shot \($0.index) Match" } ?? "Shot Match"
    }

    private func card(_ layer: ShotMatchLayer, shotID: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(layer, shotID: shotID)
            referenceRow(layer)
            if workspace.shotMatchState.phase == .matchingSingle, workspace.shotMatchState.showSpinner {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Recomputing…").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            Group {
                LuttySlider(title: "Strength", value: binding(layer.options.strength) {
                                workspace.setShotMatchStrength($0, shotSectionID: shotID)
                            },
                            range: ShotMatchOptions.strengthRange, readout: ShotMatchFormat.percent(layer.options.strength),
                            resetTo: 1, accessibilityTitle: "Match Strength",
                            onEditingChanged: { editing in
                                workspace.sliderEditing(editing)
                                if !editing { tutorials.perform(.adjustMatchStrength) }
                            })
                    .optionTooltip("Strength", detail: "Overall blend of the computed match correction.")
                    .tutorialTarget(.adjustMatchStrength)
                LuttySlider(title: "Tone Match", value: binding(layer.options.toneStrength) {
                                workspace.setShotMatchToneStrength($0, shotSectionID: shotID)
                            },
                            range: ShotMatchOptions.unitRange, readout: ShotMatchFormat.percent(layer.options.toneStrength),
                            resetTo: 1, accessibilityTitle: "Match Tone Strength",
                            onEditingChanged: workspace.sliderEditing)
                    .optionTooltip("Tone Match",
                                   detail: "Blend exposure and tonal curve transfer independently of colour.")
                LuttySlider(title: "Color Match", value: binding(layer.options.colorStrength) {
                                workspace.setShotMatchColorStrength($0, shotSectionID: shotID)
                            },
                            range: ShotMatchOptions.unitRange, readout: ShotMatchFormat.percent(layer.options.colorStrength),
                            resetTo: 1, accessibilityTitle: "Match Color Strength",
                            onEditingChanged: workspace.sliderEditing)
                    .optionTooltip("Color Match",
                                   detail: "Blend white balance and Oklab colour transfer independently of tone.")
                skinRows(layer, shotID: shotID)
                fineTune(layer, shotID: shotID)
            }
            .disabled(!layer.options.enabled)
            .opacity(layer.options.enabled ? 1 : 0.6)
        }
        .padding(10)
        .background { LuttyTheme.optionSurface(selected: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(scopeTitle)
        .accessibilityIdentifier("lutty.shotMatch.card")
    }

    private func header(_ layer: ShotMatchLayer, shotID: UUID?) -> some View {
        HStack(spacing: 6) {
            Toggle(isOn: Binding(get: { layer.options.enabled },
                                 set: { workspace.setShotMatchEnabled($0, shotSectionID: shotID) })) {
                Text(scopeTitle).font(LuttyTheme.secondaryFont.weight(.semibold)).lineLimit(1)
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel("Enable Shot Match")
            .optionTooltip("Enable Shot Match", detail: "Toggle the Shot Match layer on or off. Its values are kept.")
            Spacer(minLength: 4)
            let comparing = workspace.isComparingMatchReference
            LuttyIconButton(title: "Toggle Match Reference View", systemImage: "rectangle.split.2x1",
                            detail: "Compare the current item side by side with the match reference.",
                            shortcut: .toggleMatchReference, prominent: comparing,
                            action: workspace.toggleMatchReferenceComparison)
                .accessibilityValue(comparing ? "On" : "Off")
                .accessibilityAddTraits(comparing ? .isSelected : [])
            let stale = workspace.isActiveShotMatchStale
            LuttyIconButton(title: "Recompute Shot Match", systemImage: "arrow.clockwise",
                            detail: stale ? "Reference grade changed — click to update match."
                                : "Recompute the match using the latest reference grade and current frame.") {
                workspace.recomputeActiveShotMatch()
            }
            .overlay(alignment: .topTrailing) {
                if stale {
                    Circle().fill(Color.orange).frame(width: 7, height: 7).offset(x: -3, y: 3)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(stale ? "Reference grade changed" : "")
            .disabled(layer.reference.path == nil || workspace.shotMatchState.isRunning)
            LuttyIconButton(title: "Remove Shot Match", systemImage: "xmark",
                            detail: "Remove the Match Layer. Undo restores it.") {
                workspace.removeShotMatch(shotSectionID: shotID)
            }
        }
    }

    private func referenceRow(_ layer: ShotMatchLayer) -> some View {
        let session = workspace.matchReferenceSession
        let name = ShotMatchFormat.referenceName(layer.reference)
        let mode = ShotMatchFormat.modeTitle(layer.reference.referenceMode)
        let time = layer.reference.frameTime.map { " · " + ShotMatchFormat.time($0) } ?? ""
        return HStack(spacing: 8) {
            if let thumbnail = session?.thumbnailImage {
                Image(decorative: thumbnail, scale: 1)
                    .resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 36, height: 24).clipShape(RoundedRectangle(cornerRadius: 3))
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "photo").frame(width: 36, height: 24).foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Text(mode + time).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
            }
            .font(LuttyTheme.secondaryFont)
            Spacer(minLength: 0)
            LuttyIconMenu(title: "Match Reference Grade Mode", systemImage: "ellipsis",
                          detail: "Match to the reference's graded look or its ungraded camera image.") {
                Picker("Reference", selection: Binding(get: { layer.reference.referenceMode },
                                                       set: { workspace.setMatchReferenceMode($0) })) {
                    Text("Graded").tag(ShotMatchReference.Mode.graded)
                    Text("Source").tag(ShotMatchReference.Mode.source)
                }
                .pickerStyle(.inline)
                Divider()
                Button("Pick Another Reference…") { workspace.openMatchPicker() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reference \(name), \(mode)")
    }

    @ViewBuilder private func skinRows(_ layer: ShotMatchLayer, shotID: UUID?) -> some View {
        let noFace = layer.reference.facesDetected == 0
        Toggle(isOn: Binding(get: { layer.options.skinAware },
                             set: { workspace.setShotMatchSkinAware($0, shotSectionID: shotID) })) {
            Text(noFace ? "Skin-Aware (hue prior · no face detected)" : "Skin-Aware")
                .font(LuttyTheme.secondaryFont).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        .accessibilityLabel("Skin-Aware Match")
        .accessibilityValue(noFace ? "Hue prior, no face detected" : "")
        .optionTooltip("Skin-Aware", detail: noFace
            ? "No face was found in the reference, so skin is protected with an Oklab skin-hue prior."
            : "Use detected face regions to align or protect skin tones.")
        if layer.options.skinAware {
            LuttySlider(title: "Skin Protection", value: binding(layer.options.skinProtection) {
                            workspace.setShotMatchSkinProtection($0, shotSectionID: shotID)
                        },
                        range: ShotMatchOptions.unitRange, readout: ShotMatchFormat.percent(layer.options.skinProtection),
                        resetTo: 0.65, accessibilityTitle: "Skin Protection", onEditingChanged: workspace.sliderEditing)
                .optionTooltip("Skin Protection", detail: "How strongly skin tones keep their own hue.")
        }
    }

    private func fineTune(_ layer: ShotMatchLayer, shotID: UUID?) -> some View {
        let parameters = layer.parameters
        return LuttyDisclosure("Match Fine-Tune", id: "styles.matchFineTune",
                               detail: ShotMatchFormat.fineTuneSummary(parameters), level: .group,
                               defaultExpanded: false) {
            VStack(alignment: .leading, spacing: 8) {
                LuttySlider(title: "Exposure", value: binding(parameters.effectiveExposureEV) {
                                workspace.setShotMatchFineTune(exposureEV: $0, shotSectionID: shotID)
                            },
                            range: ShotMatchParameters.effectiveExposureRange,
                            readout: ShotMatchFormat.ev(parameters.effectiveExposureEV),
                            resetTo: parameters.exposureEV, accessibilityTitle: "Match Exposure",
                            onEditingChanged: workspace.sliderEditing)
                LuttySlider(title: "Warmth", value: binding(parameters.effectiveWarmth) {
                                workspace.setShotMatchFineTune(warmth: $0, shotSectionID: shotID)
                            },
                            range: ShotMatchParameters.effectiveWhiteBalanceRange,
                            readout: ShotMatchFormat.signed(parameters.effectiveWarmth),
                            resetTo: parameters.warmth, accessibilityTitle: "Match Warmth",
                            onEditingChanged: workspace.sliderEditing)
                LuttySlider(title: "Tint", value: binding(parameters.effectiveTint) {
                                workspace.setShotMatchFineTune(tint: $0, shotSectionID: shotID)
                            },
                            range: ShotMatchParameters.effectiveWhiteBalanceRange,
                            readout: ShotMatchFormat.signed(parameters.effectiveTint),
                            resetTo: parameters.tint, accessibilityTitle: "Match Tint",
                            onEditingChanged: workspace.sliderEditing)
                LuttySlider(title: "Contrast", value: binding(parameters.effectiveContrast) {
                                workspace.setShotMatchFineTune(contrast: $0, shotSectionID: shotID)
                            },
                            range: ShotMatchParameters.bipolarRange,
                            readout: ShotMatchFormat.signed(parameters.effectiveContrast),
                            resetTo: parameters.contrast, accessibilityTitle: "Match Contrast",
                            onEditingChanged: workspace.sliderEditing)
                LuttyIconButton(title: "Reset to Computed Match", systemImage: "arrow.counterclockwise",
                                detail: "Return Exposure, Warmth, Tint and Contrast to the computed match values.",
                                showsTitle: true) {
                    workspace.resetShotMatchFineTune(shotSectionID: shotID)
                }
                .disabled(!parameters.hasFineTune)
            }
        }
        .optionTooltip("Fine-Tune Match Parameters",
                       detail: "Edit the computed exposure, warmth, tint, and contrast offsets directly. These are "
                           + "part of the match, separate from the Style Controls sliders.")
    }

    private func binding(_ value: Double, set: @escaping @MainActor @Sendable (Double) -> Void) -> Binding<Double> {
        // SwiftUI calls a binding's setter on the main actor.
        Binding(get: { value }, set: { newValue in MainActor.assumeIsolated { set(newValue) } })
    }
}

// MARK: - Media selector menu

/// Shot Match commands in a media selector tile's context menu.
struct ShotMatchTileMenuItems: View {
    @ObservedObject var workspace: Workspace
    let url: URL

    var body: some View {
        let current = workspace.selection
        Button("Use as Match Reference") {
            workspace.openMatchPicker(pendingReference: url)
        }
        .disabled(current == nil || workspace.shotMatchState.isRunning)
        .help("Choose this item as the reference in the Match to… picker.")
        Button("Match Current Item to This") {
            workspace.matchCurrent(to: .file(url: url))
        }
        .disabled(current == nil || current == url || !workspace.canEditActiveShotMatch
                  || workspace.shotMatchState.isRunning)
        .help("Compute and apply a Match Layer on the item in the preview, using this item as the reference.")
        if workspace.batchSelection.count >= 2 {
            Button("Match All Selected to This") {
                workspace.matchSelectedMedia(to: .file(url: url), targets: workspace.batchSelection)
            }
            .disabled(!workspace.canMatchSelection(to: url) || workspace.shotMatchState.isRunning)
            .help("Match every selected item to this reference frame. One Undo restores them all.")
            .accessibilityLabel("Match All Selected to This")
        }
    }
}

// MARK: - Batch

/// Batch's Match section: match the selection to the current item or a still, or clear their matches. Progress and
/// Cancel come from the Workspace job, which also shows in the Jobs tray.
struct MatchBatchControls: View {
    @ObservedObject var workspace: Workspace

    private var targets: Set<URL> { workspace.batchSelection }

    var body: some View {
        let state = workspace.shotMatchState
        let count = targets.count
        Text("Match the colour and exposure of the selected files to one reference frame. Each file gets its own "
             + "editable Match Layer, and one Undo restores them all.")
            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if case .matchingBatch(let completed, let total) = state.phase {
            HStack(spacing: 8) {
                ProgressView(value: Double(completed), total: Double(max(total, 1)))
                    .frame(maxWidth: 120)
                    .accessibilityLabel("Matching the selection")
                    .accessibilityValue("\(completed) of \(total)")
                Text("Matching \(min(completed + 1, total)) of \(total)…")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                LuttyIconButton(title: "Cancel Match", systemImage: "xmark.circle",
                                detail: "Stop matching. Nothing is changed until every file is matched.",
                                showsTitle: true, action: workspace.cancelShotMatch)
            }
        } else {
            let active = workspace.selection
            let others = active.map { hero in targets.filter { $0 != hero }.count } ?? 0
            LuttyIconButton(title: "Match All Selected to Active", systemImage: "rectangle.split.2x1",
                            detail: active == nil ? "Show the reference file in the preview first."
                                : "Match the \(others) other selected \(others == 1 ? "file" : "files") to "
                                    + "\(workspace.mediaTitle(active!)).",
                            showsTitle: true) {
                guard let active else { return }
                workspace.matchSelectedMedia(to: .file(url: active), targets: targets)
            }
            .disabled(active == nil || others == 0 || state.isRunning)
            .accessibilityIdentifier("lutty.batch.matchToActive")
            HStack(spacing: 8) {
                LuttyIconButton(title: "Match to Still…", systemImage: "photo.on.rectangle",
                                detail: "Choose a still image and match every selected file to it.", showsTitle: true) {
                    guard let url = Workspace.chooseMatchReferenceStill() else { return }
                    workspace.matchSelectedMedia(to: .file(url: url), targets: targets)
                }
                .disabled(count == 0 || state.isRunning)
                LuttyIconButton(title: "Clear Match", systemImage: "xmark.circle",
                                detail: "Remove the clip-level Match Layer from every selected file. One Undo restores them.",
                                showsTitle: true) {
                    workspace.removeShotMatchFromSelection(targets)
                }
                .disabled(count == 0 || state.isRunning)
            }
        }
        if let error = state.errorMessage, !state.isRunning {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(LuttyTheme.secondaryFont).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else if let summary = state.lastSummary, !state.isRunning {
            Text(summary).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("lutty.batch.matchSummary")
        }
    }
}
