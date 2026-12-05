import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

struct UnifyPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace, unify: UnifyWorkspace) {
        self.workspace = workspace
        self.unify = unify
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    private var recipe: UnifyRecipe { unify.options.recipe }

    var body: some View {
        // The reel's status, draft and export. A tutorial step that plays or exports the draft holds it open.
        LuttyDisclosure("Reel", id: "unify.reel", systemImage: "film.stack", revealed: revealsReel) {
            UnifyWorkflowControls(workspace: workspace, unify: unify, automation: workspace.automation)
            actions
        }
        styleGrid
        LuttyDisclosure("Pacing", id: "unify.pacing") { pacing }
        LuttyDisclosure("Transitions and Motion", id: "unify.transitions") { transitions }
        LuttyDisclosure("Look", id: "unify.look") { look }
        LuttyDisclosure("Titles and Captions", id: "unify.cards") { cards }
        LuttyDisclosure("Audio", id: "unify.audio") { audio }
        LuttyDisclosure("Format", id: "unify.format") { format }
    }

    private var revealsReel: Bool {
        tutorials.expected == .reelDraft || tutorials.expected == .reelExport
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        Text(statusText).font(LuttyTheme.secondaryFont).foregroundStyle(failed ? Color.yellow : LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        if unify.isStale {
            note("The storyboard shows the last plan that worked. Playing and exporting resume once it updates.")
        }
        HStack(spacing: 8) {
            switch unify.draft {
            case let .rendering(fraction):
                ProgressView(value: fraction).frame(maxWidth: 120).accessibilityLabel("Draft progress")
                LuttyIconButton(title: "Cancel Draft", systemImage: "xmark", action: unify.cancelDraft)
            default:
                LuttyIconButton(title: unify.draftIsCurrent ? "Play Draft" : "Render and Play Draft", systemImage: "play.fill",
                                detail: unify.draftIsCurrent ? "Play the draft from the beginning."
                                    : "Render a half-size preview of the storyboard and play it here.",
                                showsTitle: true) {
                    unify.playDraft()
                    workspace.tutorials.perform(.reelDraft)
                }
                    .disabled(!unify.canRender)
                    .tutorialTarget(.reelDraft)
            }
            LuttyIconButton(title: "Export Video…", systemImage: "square.and.arrow.up",
                            detail: "Render the full-size MP4 in the background.", prominent: true, showsTitle: true) {
                unify.chooseExportDestination(defaultFolder: workspace.currentFolder) { [weak tutorials = workspace.tutorials] export in
                    if let tutorials { Self.report(export, to: tutorials) }
                }
            }
                .disabled(!unify.canRender)
                .tutorialTarget(.reelExport)
        }
        if case let .failed(message) = unify.draft {
            Label(message, systemImage: "exclamationmark.triangle").font(LuttyTheme.secondaryFont).foregroundStyle(.yellow)
        }
        ForEach(unify.exports) { export in exportRow(export) }
    }

    private var failed: Bool {
        if case .failed = unify.status { return true }
        return false
    }

    /// Reports an export started from Export Video… to the guided tutorial. Only the export the tutorial waits for
    /// can finish it; a refused export shows its reason in the tutorial's callout.
    private static func report(_ export: UnifyWorkspace.Export, to tutorials: GuidedTutorials) {
        let waitingForThis = tutorials.run?.pendingReel == export.destination
        switch export.state {
        case .preparing, .rendering:
            tutorials.reelExportStarted(destination: export.destination)
        case .completed:
            if waitingForThis { tutorials.reelExportFinished(success: true, message: nil, savedTo: export.savedTo) }
        case .cancelled:
            if waitingForThis {
                tutorials.reelExportFinished(success: false,
                                             message: "The export was cancelled. Click Export Video… to try again.")
            }
        case let .failed(message):
            if waitingForThis {
                tutorials.reelExportFinished(success: false, message: message)
            } else if tutorials.expected == .reelExport, tutorials.run?.isWaiting == false {
                // Refused before it was queued, such as a file that cannot be replaced.
                tutorials.exportFailed(message)
            }
        }
    }

    private var statusText: String {
        switch unify.status {
        case .empty: "No photos or videos selected yet."
        case let .analyzing(done, total): "Analyzing \(min(done + 1, total)) of \(total)…"
        case .planning: "Planning the storyboard…"
        case let .failed(message): message
        case .ready:
            unify.plan.map {
                "\(UnifyFormat.count($0.segments.count, "segment")) · \(UnifyFormat.duration($0.duration)) · \($0.width)×\($0.height)"
            } ?? ""
        }
    }

    private func exportRow(_ export: UnifyWorkspace.Export) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: exportSymbol(export.state)).foregroundStyle(exportColor(export)).accessibilityHidden(true)
                Text(export.output.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .help(export.output.path)
                Spacer(minLength: 0)
                if export.state.isActive {
                    LuttyIconButton(title: "Cancel Export", systemImage: "xmark", detail: export.destination.lastPathComponent) {
                        unify.cancelExport(export.id)
                    }
                } else {
                    if export.state == .completed {
                        LuttyIconButton(title: "Reveal in Finder", systemImage: "magnifyingglass",
                                        detail: export.output.lastPathComponent) {
                            NSWorkspace.shared.activateFileViewerSelecting([export.output])
                        }
                    } else if let remaining = export.remaining {
                        LuttyIconButton(title: "Show in Finder", systemImage: "magnifyingglass",
                                        detail: "Show what was left at \(remaining.lastPathComponent).") {
                            NSWorkspace.shared.activateFileViewerSelecting([remaining])
                        }
                    }
                    LuttyIconButton(title: "Dismiss", systemImage: "minus.circle",
                                    detail: "Remove this row. The file is not deleted.") { unify.dismissExport(export.id) }
                }
            }
            switch export.state {
            case .preparing: ProgressView().controlSize(.small).accessibilityLabel("Preparing")
            case .rendering: ProgressView(value: export.fraction).accessibilityLabel("Export progress")
            case .completed:
                if let notice = export.notice {
                    Label(notice, systemImage: "arrow.turn.down.right").font(LuttyTheme.secondaryFont).foregroundStyle(.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Text(export.summary ?? "Finished").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            case .cancelled: Text("Cancelled before the video was saved.").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            case let .failed(message):
                Text(message).font(LuttyTheme.secondaryFont).foregroundStyle(.yellow).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 7) }
    }

    private func exportSymbol(_ state: UnifyWorkspace.Export.State) -> String {
        switch state {
        case .preparing, .rendering: "film.stack"
        case .completed: "checkmark.circle.fill"
        case .cancelled: "xmark.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private func exportColor(_ export: UnifyWorkspace.Export) -> Color {
        switch export.state {
        case .completed: export.notice == nil ? .green : .yellow
        case .failed: .yellow
        default: LuttyTheme.secondary
        }
    }

    // MARK: Styles

    /// The style tiles, then the two choices that work with any style. A tutorial step that chooses a style
    /// holds the section open.
    private var styleGrid: some View {
        let choosing: Bool = if case .reelStyle = tutorials.expected { true } else { false }
        return LuttyDisclosure("Style", id: "unify.style", revealed: choosing) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                ForEach(UnifyStyle.allCases) { style in
                    let selected = unify.options.style == style
                    Button {
                        unify.choose(style)
                        workspace.tutorials.perform(.reelStyle(style))
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: style.icon).font(.system(size: 20)).frame(height: 24)
                            Text(style.title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 62)
                        .background { LuttyTheme.optionSurface(selected: selected) }
                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(style.title)
                    .accessibilityHint(style.detail)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .optionTooltip(style.title, detail: style.detail)
                    .tutorialTarget(.reelStyle(style))
                }
            }
            Text(unify.options.style.detail).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            comparisonAndBeats
            // With the style it returns to, so it is never a loose control between sections.
            if !unify.usesStyleDefaults {
                LuttyIconButton(title: "Use \(unify.options.style.title) Defaults", systemImage: "arrow.counterclockwise",
                                detail: "Return pacing, transitions, motion, Before / After, Beat Sync and clip audio "
                                    + "to the style’s settings.",
                                showsTitle: true, action: unify.useStyleDefaults)
            }
        }
    }

    @ViewBuilder
    private var comparisonAndBeats: some View {
        let style = unify.options.style
        overridable(Toggle("Before / After wipe", isOn: Binding(get: { recipe.beforeAfter },
                                                               set: { unify.options.beforeAfter = $0 }))
                        .help("Show each shot as the original, then wipe to the finished grade. Works with any style."),
                    name: "Before / After", isOverridden: unify.options.beforeAfter != nil,
                    styleValue: style.recipe.beforeAfter) { unify.options.beforeAfter = nil }
        if recipe.beforeAfter {
            note(unify.options.styling == .vibe
                 ? "Files without edits show an automatic enhancement as their After."
                 : "Files without edits show no change, because Keep Each File’s Edits is on.")
        }
        overridable(Toggle("Beat Sync", isOn: Binding(get: { recipe.beatSync }, set: { unify.options.beatSync = $0 }))
                        .help("Land every cut on a beat of the soundtrack. Works with any style."),
                    name: "Beat Sync", isOverridden: unify.options.beatSync != nil,
                    styleValue: style.recipe.beatSync) { unify.options.beatSync = nil }
        if recipe.beatSync {
            // The soundtrack is chosen here too, so Beat Sync can be set up in one place.
            soundtrackRow(showsIssue: true).padding(.leading, 12)
            if unify.options.audio.soundtrack == nil {
                note("Choose a soundtrack for the cuts to follow. Until then, cuts use regular pacing.")
            } else if let plan = unify.plan, unify.soundtrackIssue == nil, !unify.isStale {
                note(plan.beatSynced
                     ? "Cuts land on beats at \(plan.tempo.map { String(format: "%.0f BPM", $0) } ?? "the detected tempo")."
                     : "No steady beat was found in the soundtrack, so cuts use regular pacing.")
            }
        }
    }

    /// A choice that overrides the style. It is kept when the style changes, so offer to follow the style again.
    private func overridable<Content: View>(_ content: Content, name: String, isOverridden: Bool, styleValue: Bool,
                                            reset: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            content
            if isOverridden {
                Spacer(minLength: 0)
                LuttyIconButton(title: "Follow Style for \(name)", systemImage: "arrow.uturn.backward",
                                detail: "Your choice is kept when you change style. \(unify.options.style.title) has \(name) "
                                    + (styleValue ? "on." : "off."),
                                action: reset)
            }
        }
    }

    // MARK: Option sections

    @ViewBuilder
    private var pacing: some View {
        secondsSlider("Photo duration", value: recipe.photoSeconds, range: 0.5...20,
                      set: { unify.options.photoSeconds = $0 }, reset: unify.options.photoSeconds == nil) {
            unify.options.photoSeconds = nil
        }
        LuttyPicker("Clips", selection: $unify.options.fullClips,
                    choices: [.init(false, "Capped length"), .init(true, "Full length")])
        if !unify.options.fullClips {
            secondsSlider("Longest clip", value: recipe.maxClipSeconds, range: 1...60,
                          set: { unify.options.maxClipSeconds = $0 }, reset: unify.options.maxClipSeconds == nil) {
                unify.options.maxClipSeconds = nil
            }
        }
        LuttyPicker("Clip trim", selection: $unify.options.trim.mode, choices: [
            .init(.none, "None"), .init(.fixed, "Fixed seconds"), .init(.audio, "Trim silence"),
        ])
        if unify.options.trim.mode == .fixed {
            secondsSlider("Trim start", value: unify.options.trim.startSeconds, range: 0...10,
                          set: { unify.options.trim.startSeconds = $0 }, reset: unify.options.trim.startSeconds == 0) {
                unify.options.trim.startSeconds = 0
            }
            secondsSlider("Trim end", value: unify.options.trim.endSeconds, range: 0...10,
                          set: { unify.options.trim.endSeconds = $0 }, reset: unify.options.trim.endSeconds == 0) {
                unify.options.trim.endSeconds = 0
            }
        }
        let styleTarget = unify.options.style.recipe.targetSeconds
        Toggle("Fit to a target length", isOn: Binding(
            get: { recipe.targetSeconds != nil },
            set: { unify.options.targetSeconds = $0 ? (unify.plan?.duration).map { max(2, $0.rounded()) } ?? 60 : nil }
        ))
            .disabled(styleTarget != nil)
            .help(styleTarget != nil ? "\(unify.options.style.title) always fits a target length." : "")
        if let target = recipe.targetSeconds {
            secondsSlider("Target length", value: target, range: 5...600, step: 1,
                          set: { unify.options.targetSeconds = $0 }, reset: unify.options.targetSeconds == nil
                            || unify.options.targetSeconds == styleTarget) {
                unify.options.targetSeconds = styleTarget
            }
        }
        LuttyPicker("Order", selection: $unify.options.order, choices: [
            .init(.given, "As selected"), .init(.date, "Capture date"), .init(.shuffle, "Shuffle"),
        ])
        if unify.options.order == .shuffle {
            LuttyIconButton(title: "Shuffle Again", systemImage: "shuffle", showsTitle: true) {
                unify.options.seed &+= 1
            }
        }
    }

    @ViewBuilder
    private var transitions: some View {
        LuttyPicker("Transition", selection: Binding(get: { recipe.transition }, set: { unify.options.transition = $0 }),
                    choices: UnifyTransition.allCases.map { .init($0, $0.title) })
        if recipe.transition != .cut {
            secondsSlider("Transition length", value: recipe.transitionSeconds, range: 0.05...3,
                          set: { unify.options.transitionSeconds = $0 },
                          reset: unify.options.transitionSeconds == nil) {
                unify.options.transitionSeconds = nil
            }
        }
        LuttyPicker("Photo motion", selection: Binding(get: { recipe.motion }, set: { unify.options.motion = $0 }),
                    choices: UnifyMotion.allCases.map { .init($0, $0.title) })
        if recipe.beforeAfter, recipe.motion != .none {
            note("Motion is off during Before / After wipes so both sides stay aligned.")
        }
    }

    @ViewBuilder
    private var look: some View {
        LuttyPicker("Styling", selection: $unify.options.styling, choices: [
            .init(.vibe, "Apply the style’s look"), .init(.keepEdits, "Keep each file’s edits"),
        ])
        if unify.options.styling == .vibe {
            LuttySlider(title: "Strength", value: $unify.options.vibeStrength, range: 0...1,
                        readout: unify.options.vibeStrength.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 1, accessibilityTitle: "Style Strength")
            note("Crops, timeline cuts and other saved edits are kept; the style’s look replaces each file’s look.")
        } else {
            note("Each file keeps its saved look and adjustments. The style only sets pacing, transitions and audio.")
        }
    }

    @ViewBuilder
    private var cards: some View {
        cardEditor("Title card", card: $unify.options.title, placeholder: "My Video")
        cardEditor("End card", card: $unify.options.endCard, placeholder: "The End")
        LuttyPicker("Captions", selection: $unify.options.captions, choices: [
            .init(.none, "None"), .init(.date, "Capture date"), .init(.name, "File name"),
        ])
    }

    @ViewBuilder
    private func cardEditor(_ title: String, card: Binding<UnifyCard?>, placeholder: String) -> some View {
        Toggle(title, isOn: Binding(get: { card.wrappedValue != nil },
                                    set: { card.wrappedValue = $0 ? UnifyCard(title: placeholder) : nil }))
        if let current = card.wrappedValue {
            VStack(alignment: .leading, spacing: 8) {
                UnifyCardTitleField(name: title, title: Binding(
                    get: { current.title },
                    set: { card.wrappedValue?.title = $0 }
                ))
                TextField("Subtitle (optional)", text: Binding(
                    get: { current.subtitle ?? "" },
                    // Spaces alone are no subtitle, so the card does not reserve an empty line for one.
                    set: { card.wrappedValue?.subtitle = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                ))
                .accessibilityLabel("\(title) subtitle")
                secondsSlider("\(title) duration", value: current.seconds, range: UnifyCard.secondsRange,
                              set: { card.wrappedValue?.seconds = $0 }, reset: current.seconds == 3) {
                    card.wrappedValue?.seconds = 3
                }
                LuttyPicker("Background", selection: Binding(get: { current.background },
                                                             set: { card.wrappedValue?.background = $0 }),
                            choices: [.init(.black, "Black"), .init(.picture, "Blurred picture")])
            }
            .padding(.leading, 12)
        }
    }

    @ViewBuilder
    private var audio: some View {
        LuttyPicker("Clip audio", selection: $unify.options.audio.clipAudio, choices: [
            .init(.style, "Style default (\(unify.options.style.recipe.keepsClipAudio ? "keep" : "mute"))"),
            .init(.keep, "Keep"), .init(.mute, "Mute"),
        ])
        Toggle("Even out loudness", isOn: $unify.options.audio.normalize)
        VStack(alignment: .leading, spacing: 2) {
            let reading = recipe.noiseReduction.formatted(.percent.precision(.fractionLength(0)))
            LuttySliderHeader(title: "Noise reduction", value: reading)
            Slider(value: Binding(get: { recipe.noiseReduction }, set: { unify.options.audio.noiseReduction = $0 }),
                   in: 0...1) {
                Text("Noise reduction")
            }
            .labelsHidden()
            .accessibilityValue(reading)
            .sliderReset("Noise Reduction", value: $unify.options.audio.noiseReduction, to: nil)
        }
        soundtrackRow(showsIssue: !recipe.beatSync)
        if unify.options.audio.soundtrack != nil {
            LuttySlider(title: "Music volume", value: $unify.options.audio.soundtrackVolume, range: 0...1,
                        readout: unify.options.audio.soundtrackVolume.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 0.8)
            Toggle("Lower music under clip sound", isOn: $unify.options.audio.duck)
            secondsSlider("Music fade-out", value: unify.options.audio.fadeOutSeconds, range: 0...10,
                          set: { unify.options.audio.fadeOutSeconds = $0 }, reset: unify.options.audio.fadeOutSeconds == 2) {
                unify.options.audio.fadeOutSeconds = 2
            }
        }
    }

    @ViewBuilder
    private var format: some View {
        LuttyPicker("Canvas", selection: $unify.options.canvas,
                    choices: UnifyOptions.Canvas.allCases.map { .init($0, $0.title) })
        LuttyPicker("Framing", selection: $unify.options.framing, choices: [
            .init(.blurFill, "Blurred backdrop"), .init(.fill, "Fill and crop"), .init(.fit, "Black bars"),
        ])
        LuttyPicker("Frame rate", selection: $unify.options.fps,
                    choices: UnifyOptions.frameRates.map { .init($0, "\($0) fps") })
        LuttyPicker("Codec", selection: $unify.options.codec, choices: [.init(.h264, "H.264"), .init(.hevc, "HEVC")])
        if recipe.letterbox { note("Cinematic adds 2.39:1 bars on landscape canvases.") }
    }

    // MARK: Helpers

    /// The soundtrack and its Choose and Remove buttons, with Retry when it could not be used.
    @ViewBuilder
    private func soundtrackRow(showsIssue: Bool) -> some View {
        let soundtrack = unify.options.audio.soundtrack
        LuttyFormRow("Soundtrack") {
            HStack(spacing: 6) {
                Text(soundtrack?.lastPathComponent ?? "None").lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(unify.soundtrackIssue == nil ? LuttyTheme.secondary : Color.yellow)
                    .help(soundtrack?.path ?? "No soundtrack")
                LuttyIconButton(title: soundtrack == nil ? "Choose Soundtrack" : "Change Soundtrack", systemImage: "music.note",
                                detail: "Choose an audio or movie file to play under the video.", action: chooseSoundtrack)
                if soundtrack != nil {
                    LuttyIconButton(title: "Remove Soundtrack", systemImage: "xmark") { unify.options.audio.soundtrack = nil }
                }
            }
        }
        if showsIssue, let issue = unify.soundtrackIssue {
            VStack(alignment: .leading, spacing: 6) {
                Label(issue, systemImage: "exclamationmark.triangle").font(LuttyTheme.secondaryFont).foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    LuttyIconButton(title: "Retry Soundtrack", systemImage: "arrow.clockwise",
                                    detail: "Check the soundtrack again, for example after replacing the file.",
                                    showsTitle: true, action: unify.retrySoundtrack)
                    LuttyIconButton(title: "Remove Soundtrack", systemImage: "xmark", showsTitle: true) {
                        unify.options.audio.soundtrack = nil
                    }
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func secondsSlider(_ title: String, value: Double, range: ClosedRange<Double>, step: Double = 0.1,
                               set: @escaping (Double) -> Void, reset isDefault: Bool,
                               onReset: @escaping () -> Void) -> some View {
        let bounded = min(max(value, range.lowerBound), range.upperBound)
        return VStack(alignment: .leading, spacing: 2) {
            let reading = step >= 1 ? UnifyFormat.duration(value) : UnifyFormat.seconds(value)
            LuttySliderHeader(title: title, value: reading)
            Slider(value: Binding(get: { bounded }, set: { set(($0 / step).rounded() * step) }), in: range) {
                Text(title)
            }
            .labelsHidden()
            .accessibilityValue(reading)
            .sliderReset(title, value: .constant(0), to: 0, isAtDefault: isDefault, onReset: onReset)
        }
    }

    private func chooseSoundtrack() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Soundtrack"
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Choosing the same file again reads it again, as after replacing it on disk.
        if unify.options.audio.soundtrack == url { unify.retrySoundtrack() } else { unify.options.audio.soundtrack = url }
    }
}

/// Card text edited locally: blank text is never handed to the options, so the storyboard and draft keep the
/// last valid text while the field explains what is needed. Text is handed over without surrounding spaces.
/// A change made elsewhere, such as Undo or turning the card off and on, replaces the field, even while it is blank.
private struct UnifyCardTitleField: View {
    let name: String
    @Binding var title: String
    @StateObject private var field: Field

    private final class Field: ObservableObject {
        @Published var text: String
        init(_ text: String) { self.text = text }
    }

    init(name: String, title: Binding<String>) {
        self.name = name
        _title = title
        _field = StateObject(wrappedValue: Field(title.wrappedValue))
    }

    private var text: String { field.text }
    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("\(name) text", text: $field.text)
                .accessibilityLabel("\(name) text")
                .overlay {
                    if isBlank {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(Color.yellow, lineWidth: 1).allowsHitTesting(false)
                    }
                }
                .onChange(of: text) { _, value in
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty, trimmed != title { title = trimmed }
                }
                .onChange(of: title) { _, value in
                    // Edits from this field arrive trimmed and leave it alone; anything else replaces it.
                    if value != text.trimmingCharacters(in: .whitespacesAndNewlines) { field.text = value }
                }
            if isBlank {
                Label("\(name) text cannot be empty. The video keeps “\(title)” until you type new text.",
                      systemImage: "exclamationmark.triangle")
                    .accessibilityLabel("\(name) text cannot be empty. The video keeps \(title) until you type new text.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
