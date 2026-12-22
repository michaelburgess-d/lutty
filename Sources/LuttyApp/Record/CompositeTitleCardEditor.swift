import LuttyComposite
import SwiftUI

/// Every setting of a title card. Adding a card and changing one use the same controls, so nothing can be chosen
/// only once.
struct CompositeTitleCardEditor: View {
    @Binding var card: CompositeTitleCard
    @Binding var seconds: Double
    /// Videos and photos that can be blurred behind the card.
    let sources: [CompositeSource]

    private enum BackgroundKind: String, CaseIterable, Hashable {
        case solid = "One colour"
        case gradient = "Two colours"
        case image = "Picture"
        case blurredSource = "Blurred source"
    }

    private var kind: BackgroundKind {
        switch card.background {
        case .solid: .solid
        case .gradient: .gradient
        case .image: .image
        case .blurredSource: .blurredSource
        }
    }

    private var kinds: [BackgroundKind] {
        sources.isEmpty && kind != .blurredSource ? [.solid, .gradient, .image] : BackgroundKind.allCases
    }

    var body: some View {
        LuttyFormRow("Title", field: true) {
            TextField("Title", text: $card.title)
        }
        LuttyFormRow("Subtitle", field: true) {
            TextField("Optional", text: optional(\.subtitle))
                .accessibilityLabel("Subtitle")
        }
        LuttyFormRow("Speaker", field: true) {
            TextField("Optional", text: optional(\.speaker))
                .accessibilityLabel("Speaker")
        }
        LuttyFormRow("Date", field: true) {
            HStack(spacing: 4) {
                TextField("Optional", text: optional(\.date))
                    .accessibilityLabel("Date")
                LuttyIconButton(
                    title: "Insert Date",
                    systemImage: "calendar",
                    detail: "Fills in the day you export."
                ) {
                    card.date = "{date}"
                }
                .accessibilityIdentifier("lutty.composite.titleCard.insertDate")
            }
        }

        LuttyPicker("Background", selection: Binding(get: { kind }, set: setKind),
                    choices: kinds.map { LuttyChoice($0, $0.rawValue) })
            .accessibilityIdentifier("lutty.composite.titleCard.background")
            .optionTooltip("Background", detail: "What shows behind the words: a colour, a blend of two, a picture, or one of your recordings blurred.")

        switch card.background {
        case let .solid(hex):
            CompositeColorField(title: "Colour", hex: hex) { card.background = .solid(hex: $0) }
        case let .gradient(top, bottom):
            CompositeColorField(title: "Top colour", hex: top) {
                card.background = .gradient(topHex: $0, bottomHex: bottom)
            }
            CompositeColorField(title: "Bottom colour", hex: bottom) {
                card.background = .gradient(topHex: top, bottomHex: $0)
            }
        case let .image(path):
            LuttyFormRow("Picture", field: true) {
                Button(path.isEmpty ? "Choose…" : URL(fileURLWithPath: path).lastPathComponent, action: choosePicture)
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .optionTooltip("Choose Picture", detail: "Fills the card with a photo or drawing.")
            }
        case let .blurredSource(sourceID):
            LuttyPicker("Source", selection: Binding(
                get: { sourceID },
                set: { card.background = .blurredSource(sourceID: $0) }
            ), choices: sources.map { LuttyChoice($0.id, CompositeWorkspace.displayLabel(for: $0)) })
            .optionTooltip("Source", detail: "The recording to blur behind the words.")
        }

        LuttySlider(
            title: "Length",
            value: $seconds,
            range: CompositeProject.titleCardSeconds,
            step: 0.5,
            readout: String(format: "%.1f s", seconds),
            resetTo: 3.0
        )
    }

    private func optional(_ field: WritableKeyPath<CompositeTitleCard, String?>) -> Binding<String> {
        Binding(
            get: { card[keyPath: field] ?? "" },
            set: { card[keyPath: field] = $0.isEmpty ? nil : $0 }
        )
    }

    private func setKind(_ next: BackgroundKind) {
        guard next != kind else { return }
        // Keep the colour when going between one and two.
        let main: String = switch card.background {
        case let .solid(hex): hex
        case let .gradient(top, _): top
        case .image, .blurredSource: CompositeTitleCardBackground.standardHex
        }
        switch next {
        case .solid: card.background = .solid(hex: main)
        case .gradient: card.background = .gradient(topHex: main, bottomHex: CompositeTitleCardBackground.standardBottomHex)
        case .image: choosePicture()
        case .blurredSource:
            if let first = sources.first { card.background = .blurredSource(sourceID: first.id) }
        }
    }

    /// The background changes only once a picture is chosen, so cancelling leaves the card as it was.
    private func choosePicture() {
        guard let url = FileDialogService.chooseFile(
            allowedContentTypes: [.image],
            message: "Choose a picture for the title card."
        ) else { return }
        card.background = .image(path: url.path)
    }
}

/// A colour as a well, ready-made swatches and a code to type, in that order.
private struct CompositeColorField: View {
    let title: String
    let hex: String
    let onChange: (String) -> Void

    /// What is being typed, until it is a whole colour.
    @StateObject private var typed = ValueBox<String?>(nil)
    @FocusState private var typing: Bool
    @Environment(\.self) private var environment

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LuttyFormRow(title, field: true) {
                HStack(spacing: 6) {
                    ColorPicker(title, selection: Binding(
                        get: { LuttyColorSwatchRow.color(fromHex: hex, fallback: .black) },
                        set: { onChange(hex(from: $0)) }
                    ), supportsOpacity: false)
                    .labelsHidden()
                    .optionTooltip(title, detail: "Opens the Mac’s colour picker.")
                    TextField(CompositeTitleCardBackground.standardHex, text: Binding(
                        get: { typed.value ?? hex },
                        set: { next in
                            typed.value = next
                            if let whole = Self.whole(next), whole != hex { onChange(whole) }
                        }
                    ))
                    .font(LuttyTheme.captionFont.monospaced())
                    .focused($typing)
                    .onSubmit { typed.value = nil }
                    .accessibilityLabel("\(title) code")
                }
            }
            LuttyColorSwatchRow(presets: CompositeTitleCardBackground.suggestedHexes, selectedHex: hex) { chosen in
                typed.value = nil
                onChange(chosen)
            }
        }
        .onChange(of: typing) { _, isTyping in
            if !isTyping { typed.value = nil }
        }
    }

    /// `#RRGGBB` once all six digits are there.
    private static func whole(_ raw: String) -> String? {
        let digits = raw.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "#" }
        guard digits.count == 6, UInt32(digits, radix: 16) != nil else { return nil }
        return "#" + digits.uppercased()
    }

    private func hex(from color: Color) -> String {
        let shown = color.resolve(in: environment)
        let parts = [shown.red, shown.green, shown.blue].map {
            String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded()))
        }
        return "#" + parts.joined()
    }
}
