import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

struct UnifyPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace

    private var recipe: UnifyRecipe { unify.options.recipe }

    var body: some View {
        actions
        styleGrid
        comparisonAndBeats
        section("Pacing") { pacing }
        section("Transitions and Motion") { transitions }
        section("Look") { look }
        section("Titles and Captions") { cards }
        section("Audio") { audio }
        section("Format") { format }
        if !unify.usesStyleDefaults {
            LuttyIconButton(title: "Use \(unify.options.style.title) Defaults", systemImage: "arrow.counterclockwise",
                            showsTitle: true) { unify.choose(unify.options.style) }
        }
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        Text(statusText).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            switch unify.draft {
            case let .rendering(fraction):
                ProgressView(value: fraction).frame(maxWidth: 120).accessibilityLabel("Draft progress")
                LuttyIconButton(title: "Cancel Draft", systemImage: "xmark", action: unify.cancelDraft)
            default:
                LuttyIconButton(title: unify.draftIsCurrent ? "Play Draft" : "Render and Play Draft", systemImage: "play.fill",
                                detail: "Render a half-size preview of the storyboard and play it here.",
                                showsTitle: true, action: unify.playDraft)
                    .disabled(unify.plan == nil)
            }
            LuttyIconButton(title: "Export Video…", systemImage: "square.and.arrow.up",
                            detail: "Render the full-size MP4 in the background.", prominent: true, showsTitle: true) {
                unify.chooseExportDestination(defaultFolder: workspace.currentFolder)
            }
                .disabled(unify.plan == nil)
        }
        if case let .failed(message) = unify.draft {
            Label(message, systemImage: "exclamationmark.triangle").font(LuttyTheme.secondaryFont).foregroundStyle(.yellow)
        }
        ForEach(unify.exports) { export in exportRow(export) }
    }

    private var statusText: String {
        switch unify.status {
        case .empty: "Select photos, videos or both in the browser, in the order they should play."
        case let .analyzing(done, total): "Analyzing \(min(done + 1, total)) of \(total)…"
        case .planning: "Planning the storyboard…"
        case let .failed(message): message
        case .ready:
            unify.plan.map { "\($0.segments.count) segments · \(UnifyFormat.duration($0.duration)) · \($0.width)×\($0.height)" } ?? ""
        }
    }

    private func exportRow(_ export: UnifyWorkspace.Export) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: exportSymbol(export.state)).foregroundStyle(exportColor(export.state)).accessibilityHidden(true)
                Text(export.destination.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .help(export.destination.path)
                Spacer(minLength: 0)
                if export.state.isActive {
                    LuttyIconButton(title: "Cancel Export", systemImage: "xmark", detail: export.destination.lastPathComponent) {
                        unify.cancelExport(export.id)
                    }
                } else {
                    if export.state == .completed {
                        LuttyIconButton(title: "Reveal in Finder", systemImage: "magnifyingglass") {
                            NSWorkspace.shared.activateFileViewerSelecting([export.destination])
                        }
                    }
                    LuttyIconButton(title: "Dismiss", systemImage: "minus.circle") { unify.dismissExport(export.id) }
                }
            }
            switch export.state {
            case .preparing: ProgressView().controlSize(.small).accessibilityLabel("Preparing")
            case .rendering: ProgressView(value: export.fraction).accessibilityLabel("Export progress")
            case .completed: Text(export.summary ?? "Finished").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            case .cancelled: Text("Cancelled. Nothing was written.").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            case let .failed(message):
                Text(message).font(LuttyTheme.secondaryFont).foregroundStyle(.yellow).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 7))
    }

    private func exportSymbol(_ state: UnifyWorkspace.Export.State) -> String {
        switch state {
        case .preparing, .rendering: "film.stack"
        case .completed: "checkmark.circle.fill"
        case .cancelled: "xmark.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private func exportColor(_ state: UnifyWorkspace.Export.State) -> Color {
        switch state {
        case .completed: .green
        case .failed: .yellow
        default: LuttyTheme.secondary
        }
    }

    // MARK: Styles

    private var styleGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Style").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                ForEach(UnifyStyle.allCases) { style in
                    let selected = unify.options.style == style
                    Button { unify.choose(style) } label: {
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
                }
            }
            Text(unify.options.style.detail).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var comparisonAndBeats: some View {
        Toggle("Before / After wipe", isOn: Binding(get: { recipe.beforeAfter }, set: { unify.options.beforeAfter = $0 }))
            .help("Show each shot as the original, then wipe to the finished grade. Works with any style.")
        if recipe.beforeAfter {
            note(unify.options.styling == .vibe
                 ? "Files without edits show an automatic enhancement as their After."
                 : "Files without edits show no change, because Keep Each File’s Edits is on.")
        }
        Toggle("Beat Sync", isOn: Binding(get: { recipe.beatSync }, set: { unify.options.beatSync = $0 }))
            .help("Land every cut on a beat of the soundtrack. Works with any style.")
        if recipe.beatSync {
            if unify.options.audio.soundtrack == nil {
                note("Beat Sync needs a soundtrack. Choose one under Audio; until then cuts use regular pacing.")
            } else if let plan = unify.plan {
                note(plan.beatSynced
                     ? "Cuts land on beats at \(plan.tempo.map { String(format: "%.0f BPM", $0) } ?? "the detected tempo")."
                     : "No steady beat was found in the soundtrack, so cuts use regular pacing.")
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
            Slider(value: $unify.options.vibeStrength, in: 0...1) { Text("Strength") }
                .sliderReset("Style Strength", value: $unify.options.vibeStrength, to: 1)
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
                    set: { card.wrappedValue?.subtitle = $0.isEmpty ? nil : $0 }
                ))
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
        Slider(value: Binding(get: { recipe.noiseReduction }, set: { unify.options.audio.noiseReduction = $0 }), in: 0...1) {
            Text("Noise reduction")
        }
        .sliderReset("Noise Reduction", value: $unify.options.audio.noiseReduction, to: nil)
        LabeledContent("Soundtrack") {
            HStack(spacing: 6) {
                Text(unify.options.audio.soundtrack?.lastPathComponent ?? "None").lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(LuttyTheme.secondary)
                    .help(unify.options.audio.soundtrack?.path ?? "")
                LuttyIconButton(title: "Choose Soundtrack", systemImage: "music.note", action: chooseSoundtrack)
                if unify.options.audio.soundtrack != nil {
                    LuttyIconButton(title: "Remove Soundtrack", systemImage: "xmark") { unify.options.audio.soundtrack = nil }
                }
            }
        }
        if unify.options.audio.soundtrack != nil {
            Slider(value: $unify.options.audio.soundtrackVolume, in: 0...1) { Text("Music volume") }
                .sliderReset("Music Volume", value: $unify.options.audio.soundtrackVolume, to: 0.8)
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

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.top, 4)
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
            HStack {
                Text(title)
                Spacer()
                Text(step >= 1 ? UnifyFormat.duration(value) : UnifyFormat.seconds(value))
                    .monospacedDigit().foregroundStyle(LuttyTheme.secondary)
            }
            Slider(value: Binding(get: { bounded }, set: { set(($0 / step).rounded() * step) }), in: range) {
                Text(title)
            }
            .labelsHidden()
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
        unify.options.audio.soundtrack = url
    }
}

/// Card text edited locally: blank text is never handed to the options, so the storyboard and draft keep the
/// last valid text while the field explains what is needed.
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
                .overlay {
                    if isBlank {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(Color.yellow, lineWidth: 1).allowsHitTesting(false)
                    }
                }
                .onChange(of: text) { _, value in
                    if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value != title { title = value }
                }
                .onChange(of: title) { _, value in
                    if value != text, !isBlank { field.text = value }
                }
            if isBlank {
                Label("\(name) text cannot be empty. The video keeps “\(title)” until you type new text.",
                      systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
