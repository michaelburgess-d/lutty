import AppKit
import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Lays the desk over the window, whatever is open underneath, and shows the arrival notice. The project keeps its
/// place and comes back exactly as it was.
struct CameraDeskHost: ViewModifier {
    @ObservedObject var desk: CameraDesk
    @ObservedObject var arrivalDrafts: ArrivalDraftController

    init(workspace: Workspace) {
        desk = workspace.cameraDesk
        arrivalDrafts = workspace.cameraDesk.arrivalDrafts
    }

    func body(content: Content) -> some View {
        content
            .opacity(desk.isOpen ? 0 : 1)
            .allowsHitTesting(!desk.isOpen)
            // Tab must not reach controls nobody sees.
            .disabled(desk.isOpen && NSApp.isFullKeyboardAccessEnabled)
            .accessibilityHidden(desk.isOpen)
            .overlay {
                if desk.isOpen { CameraDeskView(desk: desk).transition(.opacity) }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 6) {
                    if let notice = desk.notice, !desk.isOpen || notice.isShownInDesk {
                        // Below the desk's own bar, which holds the way out.
                        CameraDeskNotice(desk: desk, notice: notice).padding(.top, desk.isOpen ? 48 : 0)
                    }
                    if let draftNotice = arrivalDrafts.notice, !desk.isOpen {
                        ArrivalDraftNotice(controller: arrivalDrafts, notice: draftNotice)
                    }
                }
            }
            .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.16), value: desk.isOpen)
            .background(CameraDeskWindowWatcher(desk: desk))
            .task { desk.start() }
    }
}

private struct CameraDeskNotice: View {
    @ObservedObject var desk: CameraDesk
    let notice: CameraDesk.Notice

    var body: some View {
        Group {
            switch notice {
            case .arrived(let presence):
                LuttyBanner(severity: .info,
                            message: presence.notice(new: desk.noticeRoll?.newCount,
                                                     starred: presence.capabilities.hasCameraStars ? desk.noticeRoll?.newFiveStarCount : nil),
                            systemImage: "camera", actionTitle: "Open Camera", action: { desk.open(presence) },
                            dismissal: .dismiss(desk.dismissNotice))
                    .accessibilityIdentifier("lutty.camera.notice")
            case .notRestored(let settings):
                LuttyBanner(severity: .warning, title: "Not put back on the camera yet",
                            message: "\(settings.formatted(.list(type: .and))). Lutty puts it back when you next connect that camera in Remote "
                                + "Shoot, open Camera and leave. Or set it on the camera yourself.",
                            systemImage: "camera", dismissal: .dismiss(desk.dismissNotice))
                    .accessibilityIdentifier("lutty.camera.notRestored")
            }
        }
        .frame(maxWidth: 460)
        .background(LuttyTheme.popoverSurface, in: RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 4)
        .padding(12)
    }
}

private struct ArrivalDraftNotice: View {
    @ObservedObject var controller: ArrivalDraftController
    let notice: ArrivalDraftController.Notice

    var body: some View {
        Group {
            switch notice {
            case .ready(let count, let detail):
                LuttyBanner(
                    severity: .info,
                    title: count == 1 ? "A draft is ready" : "\(count) drafts are ready",
                    message: detail,
                    systemImage: "photo.stack",
                    actionTitle: "Show Drafts",
                    action: { controller.showDrafts() },
                    dismissal: .dismiss(controller.dismissNotice)
                )
                .accessibilityIdentifier("lutty.camera.arrivalDraftNotice")
            case .problem(let sourceTitle, let reason):
                LuttyBanner(
                    severity: .warning,
                    title: "Couldn’t prepare a draft from \(sourceTitle)",
                    message: reason,
                    systemImage: "exclamationmark.triangle",
                    actionTitle: "Camera Settings",
                    action: { controller.openCameraSettings() },
                    dismissal: .dismiss(controller.dismissNotice)
                )
                .accessibilityIdentifier("lutty.camera.arrivalDraftProblem")
            }
        }
        .frame(maxWidth: 460)
        .background(LuttyTheme.popoverSurface, in: RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 4)
        .padding(12)
    }
}

/// Closing the window leaves the desk, so the camera is never held by a window nobody sees.
private struct CameraDeskWindowWatcher: NSViewRepresentable {
    let desk: CameraDesk

    func makeNSView(context: Context) -> Watcher {
        let view = Watcher()
        view.desk = desk
        return view
    }

    func updateNSView(_ view: Watcher, context: Context) {}

    final class Watcher: NSView {
        weak var desk: CameraDesk?
        private var token: (any NSObjectProtocol)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            token.map(NotificationCenter.default.removeObserver)
            desk?.window = window
            token = window.map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.desk?.leave() }
                }
            }
        }
    }
}

/// The Camera icon in the rail, there only while a camera is connected.
struct CameraRailButton: View {
    @ObservedObject var desk: CameraDesk
    let tooltipPlacement: TooltipPlacement
    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        if !desk.presences.isEmpty {
            Button { desk.open() } label: {
                RailIcon(symbol: "camera", selected: false, hovered: hover.isHovered, edited: false,
                         tint: LuttyTheme.accent, label: "Camera")
            }
            .buttonStyle(.plain)
            .onHover { hover.isHovered = $0 }
            .optionTooltip("Camera", detail: "Open the connected camera.", placement: tooltipPlacement, action: .openCamera)
            .accessibilityLabel("Camera")
            .accessibilityIdentifier("lutty.rail.camera")
        }
    }
}
