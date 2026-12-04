import LuttyCore
import SwiftUI

struct TimelineEditor: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let segments = workspace.timelineSegments
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                SplitAtPlayhead(workspace: workspace)
                LuttyIconButton(title: "Delete Section", systemImage: "trash",
                                detail: "Select a section, then click here or press Delete.",
                                shortcut: .deleteSection, action: workspace.deleteTimelineSegment)
                    .disabled(!workspace.canDeleteTimelineSegment)
            }
            .frame(width: TimelineLaneLayout.leading, alignment: .leading)
            GeometryReader { proxy in
                let scale = proxy.size.width / max(0.001, workspace.duration)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.22))
                    ForEach(segments) { segment in
                        let selected = workspace.selectedTimelineSegment == segment.id
                        let start = scale * segment.start
                        let width = max(1, scale * (segment.end - segment.start))
                        Button {
                            workspace.selectTimelineSegment(segment)
                        } label: {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(segment.isGap ? Color.secondary.opacity(0.20) : Color.accentColor.opacity(selected ? 0.85 : 0.36))
                                .overlay {
                                    if selected { RoundedRectangle(cornerRadius: 3).strokeBorder(.white, lineWidth: 1.5) }
                                }
                                .padding(.trailing, width > 3 ? 1 : 0)
                        }
                        .buttonStyle(.plain)
                        .frame(width: width, height: proxy.size.height)
                        .offset(x: start)
                        .accessibilityLabel(sectionLabel(segment))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(sectionLabel(segment))
                    }
                    if workspace.duration > 0 {
                        TimelineMarker(workspace: workspace, width: proxy.size.width, scale: scale)
                    }
                }
                .overlay {
                    if workspace.duration > 0 {
                        EditorClicks(
                            single: { click in
                                if let segment = TimelineSegment.containing(time(at: click.point.x, width: proxy.size.width), in: segments) {
                                    workspace.selectTimelineSegment(segment)
                                }
                            },
                            double: { click in
                                if let segment = TimelineSegment.containing(time(at: click.point.x, width: proxy.size.width), in: segments) {
                                    workspace.deleteTimelineSegment(segment.id)
                                }
                            },
                            secondary: { click in
                                workspace.splitTimeline(at: time(at: click.point.x, width: proxy.size.width))
                            }
                        )
                        .accessibilityHidden(true)
                    }
                }
                .help("Click to select, right-click to cut here, or double-click to delete a section.")
            }
            .frame(height: 29)
            HStack(spacing: 6) {
                Toggle("Ripple", isOn: Binding(get: { workspace.rippleDelete }, set: { workspace.rippleDelete = $0 }))
                    .optionTooltip("Ripple Delete", detail: "Close the gap after deleting a section. Turn off to keep its original timing.")
                LuttyIconMenu(title: "Timeline Sections", systemImage: "ellipsis.circle") {
                    ForEach(segments) { segment in
                        Button(sectionLabel(segment)) {
                            workspace.selectTimelineSegment(segment)
                        }
                    }
                    Divider()
                    Button("Add Moment at Playhead") { workspace.addMoment(at: workspace.playhead) }
                        .disabled(!workspace.canAddMoment)
                    Button("Reset All Cuts", action: workspace.resetTimeline)
                        .disabled(!workspace.grade.timeline.hasEdits)
                }
            }
            .frame(width: TimelineLaneLayout.trailing, alignment: .trailing)
        }
        .font(LuttyTheme.secondaryFont)
        .controlSize(.small)
        .padding(.horizontal, TimelineLaneLayout.inset)
        .frame(height: PreviewLayout.videoLaneHeight)
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return min(width, max(0, x)) / width * workspace.duration
    }

    private func sectionLabel(_ segment: TimelineSegment) -> String {
        let start = segment.start.formatted(.number.precision(.fractionLength(2)))
        let end = segment.end.formatted(.number.precision(.fractionLength(2)))
        return "\(segment.isGap ? "Gap" : "Section") \(start)–\(end) s"
    }
}

private struct SplitAtPlayhead: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        LuttyIconButton(title: "Split at Playhead", systemImage: "scissors",
                        detail: "Add a cut at the current time.", shortcut: .split, action: workspace.splitTimeline)
            .disabled(workspace.playhead <= 0 || workspace.playhead >= workspace.duration)
            .tutorialTarget(.split)
    }
}

enum TimelineLaneLayout {
    static let leading: CGFloat = 70
    static let trailing: CGFloat = 108
    static let inset: CGFloat = 10
}

struct TimelineMarker: View {
    let workspace: Workspace
    let width: CGFloat
    let scale: CGFloat

    var body: some View {
        Rectangle().fill(.white.opacity(0.85))
            .frame(width: 1)
            .offset(x: min(width - 1, scale * workspace.playhead))
            .allowsHitTesting(false)
    }
}
