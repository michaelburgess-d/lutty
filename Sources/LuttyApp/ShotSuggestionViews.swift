import LuttyCore
import SwiftUI

/// Amber ticks for suggested cuts on the timeline strip. The strip's click surface does the hit testing
/// (`hit(_:in:scale:)`), so these only draw; the buttons serve VoiceOver.
struct ShotSuggestionTicks: View {
    @ObservedObject var workspace: Workspace
    let suggestions: [VisibleShotSuggestion]
    let scale: CGFloat
    let height: CGFloat
    @FocusState private var focusedSuggestion: ShotSuggestions.CutID?

    static let hitRadius: CGFloat = 4

    static func hit(_ x: CGFloat, in suggestions: [VisibleShotSuggestion], scale: CGFloat) -> VisibleShotSuggestion? {
        guard !suggestions.isEmpty, scale.isFinite, scale > 0 else { return nil }
        let nearest = suggestions.min { abs(scale * $0.editedTime - x) < abs(scale * $1.editedTime - x) }
        guard let nearest, abs(scale * nearest.editedTime - x) <= hitRadius else { return nil }
        return nearest
    }

    var body: some View {
        let selected = workspace.shots.selected
        ForEach(suggestions) { suggestion in
            let isSelected = suggestion.id == selected
            Button {
                workspace.selectShotSuggestion(suggestion)
            } label: {
                ShotSuggestionTick(selected: isSelected)
                    .frame(width: Self.hitRadius * 2, height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable()
            .focused($focusedSuggestion, equals: suggestion.id)
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard press.modifiers.isEmpty, workspace.shots.phase == .idle else { return .ignored }
                switch press.key {
                case .return:
                    if press.phase == .down { workspace.acceptShotSuggestion(suggestion) }
                case .delete, .deleteForward:
                    if press.phase == .down { workspace.dismissShotSuggestion(suggestion.id) }
                default: return .ignored
                }
                return .handled
            }
            .offset(x: scale * suggestion.editedTime - Self.hitRadius)
            .accessibilityLabel(Self.label(suggestion))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .optionTooltip(Self.label(suggestion), detail: "Click to review it. Return accepts the cut and Delete dismisses it.")
        }
        .luttyOwnsKeys([.returnKey, .delete], focused: focusedSuggestion != nil)
    }

    static func label(_ suggestion: VisibleShotSuggestion) -> String {
        let time = suggestion.editedTime.formatted(.number.precision(.fractionLength(2)))
        let strength = min(1, max(0, suggestion.cut.score)).formatted(.percent.precision(.fractionLength(0)))
        return "Suggested Cut at \(time) s, strength \(strength)"
    }
}

private struct ShotSuggestionTick: View {
    let selected: Bool

    var body: some View {
        Canvas { context, size in
            var line = Path()
            line.move(to: CGPoint(x: size.width / 2, y: 0))
            line.addLine(to: CGPoint(x: size.width / 2, y: size.height))
            let amber = LuttyTheme.warning.opacity(selected ? 1 : 0.85)
            context.stroke(line, with: .color(amber),
                           style: StrokeStyle(lineWidth: selected ? 2 : 1.25, dash: selected ? [] : [3, 2]))
            if selected {
                var cap = Path()
                cap.move(to: CGPoint(x: size.width / 2 - 3, y: 0))
                cap.addLine(to: CGPoint(x: size.width / 2 + 3, y: 0))
                cap.addLine(to: CGPoint(x: size.width / 2, y: 4))
                cap.closeSubpath()
                context.fill(cap, with: .color(amber))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Detect, review, accept and dismiss items for the Timeline Sections menu.
struct ShotSuggestionMenuItems: View {
    @ObservedObject var workspace: Workspace
    let suggestions: [VisibleShotSuggestion]

    var body: some View {
        let phase = workspace.shots.phase
        let reason = workspace.shotDetectionUnavailableReason
        let key = LuttySettings.shared.shortcuts.bindings(for: .detectShots).first.map { " (\($0.display))" } ?? ""
        if phase == .detecting {
            Button("Cancel Shot Detection", action: workspace.cancelShotDetection)
        } else {
            Button(workspace.shots.suggestions == nil ? "Detect Shots" : "Detect Shots Again", action: workspace.detectShots)
                .disabled(!workspace.canDetectShots)
                .help(reason ?? "Find shot changes in this video and suggest cuts\(key). Nothing changes until you accept.")
        }
        if !suggestions.isEmpty {
            let selected = workspace.shots.selected
            let hasSelection = suggestions.contains { $0.id == selected }
            let idle = phase == .idle
            Menu("Suggested Cuts (\(suggestions.count))") {
                ForEach(suggestions) { suggestion in
                    Button {
                        workspace.selectShotSuggestion(suggestion)
                    } label: {
                        if suggestion.id == selected {
                            Label(ShotSuggestionTicks.label(suggestion), systemImage: "checkmark")
                        } else {
                            Text(ShotSuggestionTicks.label(suggestion))
                        }
                    }
                }
            }
            Button("Accept Selected Cut", action: workspace.acceptSelectedShotSuggestion)
                .disabled(!idle || !hasSelection)
            Button("Accept All \(Workspace.cutCount(suggestions.count).capitalized)",
                   action: workspace.acceptAllShotSuggestions)
                .disabled(!idle)
            Button("Dismiss Selected Cut", action: workspace.dismissSelectedShotSuggestion)
                .disabled(!idle || !hasSelection)
            Button("Dismiss All Suggested Cuts", action: workspace.dismissShotSuggestions)
                .disabled(!idle)
        } else if workspace.shots.suggestions != nil, phase == .idle {
            Button("Clear Shot Suggestions", action: workspace.dismissShotSuggestions)
        }
    }
}
