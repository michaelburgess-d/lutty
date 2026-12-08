import SwiftUI

/// True in an automation capture session. `WorkspaceView` sets it, so views can leave out anything that must never
/// appear in a capture, such as developer labels.
private struct CaptureSessionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    package var luttyCaptureSession: Bool {
        get { self[CaptureSessionKey.self] }
        set { self[CaptureSessionKey.self] = newValue }
    }
}

/// Where a developer label sits relative to its component's top-trailing corner.
package enum DeveloperLabelPlacement {
    /// Just inside the corner.
    case inside
    /// Just above the component's top edge, in the padding over it, such as an inspector panel under the masthead.
    case above
}

/// Developer mode (Settings › UI › Developer): a faint label with the Swift type name that draws a component. The
/// text is the exact type name, set in small caps, so a search for it finds the type. It is an overlay only, so it
/// never changes layout. It ignores clicks, is hidden from VoiceOver and is never drawn in a capture session.
private struct DeveloperLabel: ViewModifier {
    let name: String
    let placement: DeveloperLabelPlacement
    let row: Int
    @ObservedObject private var prefs = LuttyDesignPreferences.shared
    @Environment(\.luttyCaptureSession) private var captureSession

    init(name: String, placement: DeveloperLabelPlacement, row: Int) {
        self.name = name
        self.placement = placement
        self.row = row
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if prefs.developerMode && !captureSession {
                switch placement {
                case .inside:
                    label
                        .padding(.top, 3 + CGFloat(max(0, row)) * 15)
                        .padding(.trailing, 3)
                case .above:
                    label
                        .alignmentGuide(.top) { $0[.bottom] + 3 + CGFloat(max(0, row)) * 15 }
                }
            }
        }
    }

    private var label: some View {
        Text(name)
            .font(LuttyTheme.microFont.weight(.medium).smallCaps())
            .foregroundStyle(LuttyTheme.primary.opacity(0.45))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Labels this component with its Swift type name while developer mode is on. See `DeveloperLabel`. `row`
    /// steps the label away from the corner when another component's label already sits there.
    package func devLabel(_ name: String, _ placement: DeveloperLabelPlacement = .inside, row: Int = 0) -> some View {
        modifier(DeveloperLabel(name: name, placement: placement, row: row))
    }
}
