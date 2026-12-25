import AppKit
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// The colours that are changed by themselves: a swatch for each, and the controls of the selected one.
struct ColourChangeControls: View {
    @ObservedObject var workspace: Workspace
    /// The local mask they belong to. Nil is the whole picture.
    let layerID: UUID?
    @Binding var colours: [ColourChange]
    let onEditingChanged: (Bool) -> Void

    var body: some View {
        let isPicking = workspace.colourPickOverlayActive, index = selected
        let selectedID = index.map { colours[$0].id }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Array(colours.enumerated()), id: \.element.id) { place, change in
                    swatch(change, place: place + 1, isSelected: place == index)
                }
                Spacer(minLength: 0)
                LuttyChip(isPicking ? "Picking…" : "Pick Colour", icon: "eyedropper",
                          detail: "Click a colour in the picture, or drag across it, to change only that colour.", isSelected: isPicking) {
                    if isPicking { workspace.endPickingColour() } else { workspace.pickColour(for: layerID) }
                }
                .luttyDisabled(reason: colours.count >= ColourChange.maxCount && !isPicking
                    ? "\(ColourChange.maxCount) colours are the most. Remove one first." : nil, title: "Pick Colour")
                .fixedSize()
                .accessibilityIdentifier("lutty.styles.pickColour")
            }
            if let index { controls(index) }
        }
        .onChange(of: selectedID) { _, newID in
            workspace.heldColourArea = nil
            if let shown = workspace.colourArea, shown.asset == workspace.selection, shown.layerID == layerID {
                workspace.colourArea = newID.flatMap { id in
                    workspace.selection.map { ColourPick(asset: $0, layerID: layerID, changeID: id) }
                }
            }
        }
        .onDisappear {
            // What switches it off is gone.
            workspace.colourArea = nil
            workspace.heldColourArea = nil
        }
    }

    /// The one the controls are for: the first, until another is chosen.
    private var selected: Int? {
        colours.firstIndex { $0.id == workspace.selectedColour } ?? (colours.isEmpty ? nil : 0)
    }

    private func swatch(_ change: ColourChange, place: Int, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius), rgb = change.sample.displayRGB
        return Button { workspace.selectedColour = change.id } label: {
            shape.fill(Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue))
                .frame(width: 24, height: 24)
                .overlay { shape.strokeBorder(isSelected ? LuttyTheme.accent : LuttyTheme.muted, lineWidth: isSelected ? 2.5 : 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Pick Again") { workspace.pickColour(for: layerID, replacing: change.id) }
            Button("Remove") { remove(change) }
        }
        .optionTooltip(change.sample.colourName, detail: "The colour as it was picked. Click to change it.")
        .accessibilityLabel("Colour \(place), \(change.sample.colourName.lowercased())")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func remove(_ change: ColourChange) {
        if workspace.colourPick?.changeID == change.id { workspace.endPickingColour() }
        workspace.changeColours(in: layerID, "Remove Colour") { $0.removeAll { $0.id == change.id } }
    }

    private func controls(_ index: Int) -> some View {
        let change = colours[index], isShown = workspace.colourArea?.changeID == change.id
        return VStack(alignment: .leading, spacing: 8) {
            grid {
                slider("Hue", \.hue, of: change, detail: "Turns this colour into another.")
                slider("Saturation", \.saturation, of: change, detail: "Makes this colour stronger or greyer.")
                slider("Brightness", \.brightness, of: change, detail: "Makes this colour lighter or darker.")
            }
            LuttyDisclosure("More", id: "styles.controls.colour.more", level: .group, defaultExpanded: false) {
                grid {
                    slider("Range", \.range, of: change, scale: .init(range: ColourChange.rangeBounds, neutral: ColourChange.defaultRange, neutralSlope: 1),
                           showsArea: true, detail: "How far from the picked colour others change with it.")
                    slider("Feather", \.feather, of: change, scale: .init(range: ColourChange.featherBounds, neutral: ColourChange.defaultFeather, neutralSlope: 1),
                           showsArea: true, detail: "How softly the change ends.")
                }
            }
            HStack(spacing: 6) {
                LuttyChip("Show Area", icon: "eye", detail: "Marks what this colour changes, until you switch it off. Range and Feather show it while you drag.",
                          isSelected: isShown) { workspace.colourArea = isShown ? nil : area(of: change) }
                    .accessibilityValue(isShown ? "On" : "Off")
                LuttyChip("Pick Again", icon: "eyedropper", detail: "Picks another colour for these settings.") {
                    workspace.pickColour(for: layerID, replacing: change.id)
                }
                Spacer(minLength: 0)
                LuttyIconButton(title: "Remove Colour", systemImage: "trash", detail: "Removes the selected colour and its change.") { remove(change) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .id(change.id)
        .onDisappear {
            if workspace.heldColourArea?.changeID == change.id {
                workspace.heldColourArea = nil
            }
        }
    }

    private func grid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 120), spacing: 7, alignment: .top), count: 2), spacing: 7, content: content)
    }

    private func area(of change: ColourChange) -> ColourPick? {
        workspace.selection.map { ColourPick(asset: $0, layerID: layerID, changeID: change.id) }
    }

    private func slider(_ title: String, _ path: WritableKeyPath<ColourChange, Double>, of change: ColourChange,
                        scale: StyleControlScale = .bipolar, showsArea: Bool = false, detail: String) -> some View {
        // By its id, because the colours can change while a slider is held.
        let value = Binding(
            get: { colours.first { $0.id == change.id }?[keyPath: path] ?? scale.neutral },
            set: { new in if let index = colours.firstIndex(where: { $0.id == change.id }) { colours[index][keyPath: path] = new } })
        return LuttyScrubberPill(
            title: title, value: value, scale: scale, step: 0.01, keyStep: 0.01,
            displayValue: value.wrappedValue.formatted(.percent.precision(.fractionLength(0))),
            accent: LuttyTheme.railAccent(for: .looks), isBipolar: !showsArea,
            onEditingChanged: { isEditing in
                // Only for these two. Over Hue it would hide the colour that is being chosen.
                if showsArea { workspace.heldColourArea = isEditing ? area(of: change) : nil }
                onEditingChanged(isEditing)
            },
            onReset: { value.wrappedValue = scale.neutral })
            .optionTooltip(title, detail: detail + "\nDrag with ⌥ or ⇧ for fine movement, or double-click to reset.")
    }
}

/// How bright each tone comes out: dark to light from left to right, darker to lighter from bottom to top.
struct BrightnessCurveEditor: View {
    @Binding var curve: BrightnessCurve?
    let onEditingChanged: (Bool) -> Void

    @MainActor private final class Drag: ObservableObject {
        /// The points while one is dragged. A curve that passes through straight must not lose the point under the pointer.
        @Published var points: [BrightnessCurve.Point]?
        var index: Int?
        var origin: BrightnessCurve.Point?
        var isEditing = false
        var expectedFocusCount: Int?
    }

    @StateObject private var drag = Drag()
    @GestureState private var pressing = false
    @FocusState private var focused: Int?

    private var points: [BrightnessCurve.Point] { drag.points ?? curve?.points ?? BrightnessCurve.identity.points }

    var body: some View {
        let points = points
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Brightness Curve").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                Spacer()
                if curve?.normalized() != nil {
                    LuttyResetButton(title: "Reset Brightness Curve", target: "a straight line", undoable: true) { commit(nil) }
                }
            }
            GeometryReader { proxy in
                let size = proxy.size
                ZStack {
                    Canvas { canvas, size in draw(points, in: &canvas, size) }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .updating($pressing) { _, pressing, _ in pressing = true }
                            .onChanged { move(to: $0, size) }
                            .onEnded { _ in end() })
                        .onChange(of: pressing) { _, isPressing in
                            if !isPressing { end() }
                        }
                        .accessibilityHidden(true)
                    ForEach(points.indices, id: \.self) { index in
                        handle(index, points)
                            .position(x: points[index].x * size.width, y: (1 - points[index].y) * size.height)
                    }
                }
            }
            .frame(height: 160)
        }
        .onChange(of: points.count) { _, newCount in
            if drag.expectedFocusCount == newCount {
                drag.expectedFocusCount = nil
            } else if drag.index == nil {
                focused = nil
            }
        }
        .onDisappear { end() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Brightness curve")
        .accessibilityActions {
            if widestGapMidpoint(in: points) != nil {
                Button("Add Point") { addPoint() }
            }
        }
        .accessibilityIdentifier("lutty.styles.brightnessCurve")
        .optionTooltip("Brightness Curve", detail: "Click the line to add a point, and drag it up for lighter or down for darker. Delete or a double-click removes it.")
    }

    private func draw(_ points: [BrightnessCurve.Point], in canvas: inout GraphicsContext, _ size: CGSize) {
        let frame = CGRect(origin: .zero, size: size)
        canvas.fill(Path(roundedRect: frame, cornerRadius: LuttyTheme.microCornerRadius), with: .color(LuttyTheme.canvas))
        var grid = Path()
        for part in [0.25, 0.5, 0.75] {
            grid.move(to: CGPoint(x: part * size.width, y: 0))
            grid.addLine(to: CGPoint(x: part * size.width, y: size.height))
            grid.move(to: CGPoint(x: 0, y: part * size.height))
            grid.addLine(to: CGPoint(x: size.width, y: part * size.height))
        }
        grid.move(to: CGPoint(x: 0, y: size.height))
        grid.addLine(to: CGPoint(x: size.width, y: 0))
        canvas.stroke(grid, with: .color(LuttyTheme.muted.opacity(0.4)), lineWidth: 0.5)
        let curve = BrightnessCurve(points: points)
        var line = Path()
        for step in 0...64 {
            let x = Double(step) / 64, point = CGPoint(x: x * size.width, y: (1 - curve.evaluate(x)) * size.height)
            if step == 0 { line.move(to: point) } else { line.addLine(to: point) }
        }
        canvas.stroke(line, with: .color(LuttyTheme.accent), lineWidth: 2)
    }

    /// Drawn over the canvas, which takes the clicks. This is for the keyboard and VoiceOver.
    private func handle(_ index: Int, _ points: [BrightnessCurve.Point]) -> some View {
        let point = points[index]
        let canRemove = index > 0 && index < points.count - 1
        func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
        return Circle().fill(LuttyTheme.primary)
            .overlay { Circle().strokeBorder(LuttyTheme.accent, lineWidth: 2) }
            .frame(width: 11, height: 11)
            .frame(width: 24, height: 24)
            .luttyDragHandle(name: "Point \(index + 1) of \(points.count)", value: "\(percent(point.x)) becomes \(percent(point.y))",
                             focusRadius: 12,
                             directions: canRemove ? LuttyDragDirection.allCases : [.up, .down],
                             onEditingChanged: onEditingChanged,
                             onAdjust: { nudge(index, 0, Double($0) * 0.01) },
                             onMove: { nudge(index, Double($0) * 0.01, Double(-$1) * 0.01) })
            .focused($focused, equals: index)
            .luttyOwnsKeys(canRemove ? [.arrows, .delete] : .arrows, focused: focused == index)
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                guard canRemove else { return .ignored }
                remove(index)
                return .handled
            }
            .accessibilityActions {
                if canRemove {
                    Button("Remove Point") { remove(index) }
                }
                if widestGapMidpoint(in: points) != nil {
                    Button("Add Point") { addPoint() }
                }
            }
            .allowsHitTesting(false)
    }

    // MARK: Changing it

    private func widestGapMidpoint(in points: [BrightnessCurve.Point]) -> (index: Int, point: BrightnessCurve.Point)? {
        guard points.count < BrightnessCurve.maxPoints, points.count >= 2 else { return nil }
        var bestIndex: Int?
        var bestGap = 0.0
        for i in 0..<(points.count - 1) {
            let gap = points[i + 1].x - points[i].x
            if gap >= BrightnessCurve.minimumSpacing * 2, gap > bestGap {
                bestGap = gap
                bestIndex = i
            }
        }
        guard let i = bestIndex else { return nil }
        let x = (points[i].x + points[i + 1].x) * 0.5
        let y = min(1, max(0, BrightnessCurve(points: points).evaluate(x)))
        return (i + 1, BrightnessCurve.Point(x: x, y: y))
    }

    private func addPoint() {
        var next = points
        guard let insertion = widestGapMidpoint(in: next) else { return }
        next.insert(insertion.point, at: insertion.index)
        drag.expectedFocusCount = next.count
        commit(next)
        focused = insertion.index
    }

    private func commit(_ points: [BrightnessCurve.Point]?) {
        if points == nil { focused = nil }
        onEditingChanged(true)
        curve = points.flatMap { BrightnessCurve(points: $0).normalized() }
        onEditingChanged(false)
    }

    /// The ends stay at black and white, and a point stays between its neighbours.
    private func moved(_ index: Int, to x: Double, _ y: Double, in points: [BrightnessCurve.Point]) -> [BrightnessCurve.Point] {
        BrightnessCurve(points: points).movingPoint(at: index, toX: x, y: y).points
    }

    private func nudge(_ index: Int, _ x: Double, _ y: Double) {
        let points = points
        guard points.indices.contains(index) else { return }
        curve = BrightnessCurve(points: moved(index, to: points[index].x + x, points[index].y + y, in: points)).normalized()
    }

    private func remove(_ index: Int) {
        var points = points
        guard index > 0, index < points.count - 1 else { return }
        points.remove(at: index)
        focused = nil
        commit(points)
    }

    private func move(to value: DragGesture.Value, _ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let dx = value.translation.width / size.width
        let dy = -value.translation.height / size.height
        let hasMoved = value.translation != .zero
        if drag.points == nil {
            var points = points
            let near = points.indices.map { index in
                (index, hypot(points[index].x * size.width - value.startLocation.x, (1 - points[index].y) * size.height - value.startLocation.y))
            }.min { $0.1 < $1.1 }
            if let near, near.1 <= 14 {
                if NSApp.currentEvent?.clickCount == 2 {
                    drag.index = nil
                    drag.origin = nil
                    drag.points = points
                    return remove(near.0)
                }
                drag.index = near.0
                drag.origin = points[near.0]
                drag.points = points
                focused = near.0
                if !hasMoved { return }
            } else {
                let startX = value.startLocation.x / size.width
                let startY = min(1, max(0, 1 - value.startLocation.y / size.height))
                if points.count < BrightnessCurve.maxPoints,
                   let next = points.firstIndex(where: { $0.x > startX }), next > 0,
                   startX - points[next - 1].x >= BrightnessCurve.minimumSpacing,
                   points[next].x - startX >= BrightnessCurve.minimumSpacing {
                    let inserted = BrightnessCurve.Point(x: startX, y: startY)
                    points.insert(inserted, at: next)
                    drag.index = next
                    drag.origin = inserted
                    drag.points = points
                    drag.isEditing = true
                    focused = next
                    onEditingChanged(true)
                    let initial = hasMoved ? moved(next, to: inserted.x + dx, inserted.y + dy, in: points) : points
                    drag.points = initial
                    curve = BrightnessCurve(points: initial).normalized()
                    return
                }
                drag.points = points
                drag.index = nil
                drag.origin = nil
                return
            }
        }
        guard let index = drag.index, let origin = drag.origin, let points = drag.points else { return }
        guard hasMoved || drag.isEditing else { return }
        if !drag.isEditing {
            drag.isEditing = true
            onEditingChanged(true)
        }
        let new = moved(index, to: origin.x + dx, origin.y + dy, in: points)
        drag.points = new
        curve = BrightnessCurve(points: new).normalized()
    }

    private func end() {
        if drag.isEditing { onEditingChanged(false) }
        drag.isEditing = false
        drag.points = nil
        drag.index = nil
        drag.origin = nil
    }
}
