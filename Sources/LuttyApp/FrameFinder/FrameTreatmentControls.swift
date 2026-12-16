import AppKit
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI
import UniformTypeIdentifiers

/// Keep delivery settings separate from the timeline grade and candidate selection.
struct FrameStillTreatment: Equatable, Sendable {
    var colour: String?
    var film: FrameLook?
    var book: FrameLook?

    init(options: FrameOptions = FrameOptions()) {
        colour = options.stillColour
        film = options.filmLook
        book = options.bookLook
    }

    func apply(to options: inout FrameOptions) {
        options.stillColour = colour
        options.filmLook = film
        options.bookLook = book
    }

    var summary: String {
        let styles = [film, book].compactMap { $0 }.map { $0.lut == nil ? $0.style.capitalized : "LUT" }
        if !styles.isEmpty { return styles.joined(separator: " + ") }
        switch colour {
        case "auto": return "Auto"
        case "video": return "Video"
        default: return "sRGB"
        }
    }

    var description: String {
        func name(_ look: FrameLook) -> String {
            let title = look.lut?.lastPathComponent ?? look.style.capitalized
            return "\(title) \(String(format: "%.0f%%", look.strength * 100))"
        }
        var layers = [String]()
        if let film { layers.append("Film · " + name(film)) }
        if let book { layers.append("Book · " + name(book)) }
        return layers.isEmpty ? "Original · No looks" : layers.joined(separator: "  +  ")
    }

    /// Always show the untreated baseline and the chosen combination. Fill empty slots
    /// with distinct built-in alternatives when only one or neither layer is configured.
    var alternatives: [Self] {
        var variants = [Self]()
        func add(_ first: FrameLook?, _ second: FrameLook?) {
            var variant = self
            variant.film = first
            variant.book = second
            if !variants.contains(variant) { variants.append(variant) }
        }
        add(nil, nil)
        add(film, nil)
        add(nil, book)
        add(film, book)
        if film != nil, book == nil { add(film, FrameLook(style: "editorial", strength: 0.5)) }
        if film == nil, book != nil { add(FrameLook(style: "restored"), book) }
        for style in ["restored", "print", "rich"] where variants.count < 4 {
            add(FrameLook(style: style), nil)
        }
        return variants
    }
}

@MainActor
struct FrameTreatmentControls: View {
    @ObservedObject var controller: FrameFinderController
    @StateObject private var comparison = ValueBox<FrameTreatmentComparison?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyPicker(
                "Still colour",
                selection: Binding(
                    get: { controller.treatment.colour ?? "srgb" },
                    set: { controller.treatment.colour = $0 }
                ),
                choices: [
                    LuttyChoice("auto", "Auto"),
                    LuttyChoice("video", "Match SDR video"),
                    LuttyChoice("srgb", "sRGB (legacy)")
                ]
            )
            .accessibilityIdentifier("lutty.frameFinder.stillColour")
            .optionTooltip("Still Colour", detail: "Auto matches standard SDR source video and keeps the colour-managed conversion for edited or HDR frames. Choose sRGB to recreate older stills.")
            layer("Film", look: $controller.treatment.film)
            layer("Book", look: $controller.treatment.book)
            Text("The book look follows the film look. Credits and subtitles are added last. Video edits stay unchanged.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Compare Looks…") { comparison.value = controller.treatmentComparison() }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .disabled(controller.inspectedItem == nil || controller.planning)
                    .accessibilityIdentifier("lutty.frameFinder.compareLooks")
                    .optionTooltip("Compare Looks", detail: "Compare four treatments of the selected frame. Choosing one applies it to all stills in this plan.")
                Spacer(minLength: 4)
                Button("Reset") { controller.treatment = FrameStillTreatment() }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .disabled(controller.treatment == FrameStillTreatment())
                    .accessibilityLabel("Reset still colour and both looks")
            }
        }
        .sheet(item: $comparison.value) { request in
            FrameTreatmentSheet(request: request) { result in
                if controller.activeSourceURL == request.source,
                   controller.currentPlan?.identity == request.plan.identity {
                    controller.treatment = result
                }
            }
        }
    }

    @ViewBuilder
    private func layer(_ title: String, look: Binding<FrameLook?>) -> some View {
        let selection = Binding<String>(
            get: { look.wrappedValue?.style ?? "off" },
            set: { style in
                if style == "off" {
                    look.wrappedValue = nil
                } else if style == "lut" {
                    let panel = NSOpenPanel()
                    panel.message = "Choose a .cube LUT for the \(title.lowercased()) look."
                    panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    guard panel.runModal() == .OK, let file = panel.url else { return }
                    look.wrappedValue = FrameLook(style: style, strength: look.wrappedValue?.strength ?? 1, lut: file)
                } else {
                    look.wrappedValue = FrameLook(style: style, strength: look.wrappedValue?.strength ?? 1)
                }
            }
        )
        LuttyPicker(
            title + " look",
            selection: selection,
            choices: [
                LuttyChoice("off", title == "Film" ? "Original" : "Off"), LuttyChoice("restored", "Restored"),
                LuttyChoice("print", "Print"), LuttyChoice("rich", "Rich"),
                LuttyChoice("editorial", "Editorial"), LuttyChoice("lut", "Choose LUT…")
            ]
        )
        .accessibilityIdentifier("lutty.frameFinder.\(title.lowercased())Look")
        if let layer = look.wrappedValue {
            if let file = layer.lut {
                Text(file.lastPathComponent)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file.path)
            }
            LuttySlider(
                title: title + " strength",
                value: Binding(get: { look.wrappedValue?.strength ?? 1 }, set: { look.wrappedValue?.strength = $0 }),
                range: 0...1,
                step: 0.01,
                readout: String(format: "%.0f%%", layer.strength * 100),
                resetTo: 1
            )
        }
    }
}

/// A snapshot keeps every comparison on the very same frame, including manual replacements.
struct FrameTreatmentComparison: Identifiable {
    let id = UUID()
    let source: URL
    let plan: FramePlan
    let pick: FramePick
    let grade: Grade?
}

@MainActor
private struct FrameTreatmentSheet: View {
    let request: FrameTreatmentComparison
    let choose: (FrameStillTreatment) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var previews = ValueBox<[Int: NSImage]>([:])
    @StateObject private var errors = ValueBox<[Int: String]>([:])

    private var current: FrameStillTreatment { FrameStillTreatment(options: request.plan.options) }

    var body: some View {
        let variants = current.alternatives
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            HStack(spacing: 12) {
                Text("Compare Looks")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                Text(FrameSearch.timecode(request.pick.time))
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            }
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<2, id: \.self) { column in
                            let index = 2 * row + column
                            tile(variants[index], index: index)
                        }
                    }
                }
            }
            Text("Choose a treatment for all stills in this plan. Your selected frames and pins stay in place.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
        .padding(LuttyTheme.paneInset)
        .background(LuttyTheme.panel)
        .task {
            for (index, treatment) in variants.enumerated() {
                guard !Task.isCancelled else { return }
                var plan = request.plan
                treatment.apply(to: &plan.options)
                do {
                    let image = try await FrameFinder.preview(source: request.source, grade: request.grade,
                                                              plan: plan, pick: request.pick, longEdge: 960)
                    guard !Task.isCancelled else { return }
                    previews.value[index] = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                } catch {
                    guard !Task.isCancelled else { return }
                    errors.value[index] = error.localizedDescription
                }
            }
        }
    }

    private func tile(_ treatment: FrameStillTreatment, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                LuttyTheme.canvas
                if let image = previews.value[index] {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .accessibilityLabel(treatment.description)
                } else if let message = errors.value[index] {
                    Text(message)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .padding(12)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: 220)
            HStack(spacing: 8) {
                Text(treatment.description)
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(treatment.description)
                Spacer(minLength: 4)
                if treatment == current {
                    Label("Current", systemImage: "checkmark")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                } else {
                    Button("Use") {
                        choose(treatment)
                        dismiss()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .accessibilityLabel("Use \(treatment.description) for all stills")
                    .disabled(previews.value[index] == nil)
                }
            }
            .frame(height: 26)
        }
        .frame(width: 400)
    }
}
