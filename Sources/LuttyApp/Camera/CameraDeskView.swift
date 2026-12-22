import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// The whole desk: a slim bar at the top, then Pick, Shoot or a panel that says what to do.
struct CameraDeskView: View {
    @ObservedObject var desk: CameraDesk

    var body: some View {
        VStack(spacing: 0) {
            DeskTopBar(desk: desk, shoot: desk.shoot)
            DeskContent(desk: desk, receiver: desk.receiver).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LuttyTheme.canvas.ignoresSafeArea())
        .foregroundStyle(LuttyTheme.primary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.camera.desk")
    }
}

private struct DeskContent: View {
    @ObservedObject var desk: CameraDesk
    @ObservedObject var receiver: DeskReceiver

    var body: some View {
        if let page = receiver.page {
            ReceivePage(desk: desk, receiver: receiver, page: page)
        } else {
            screen
        }
    }

    @ViewBuilder private var screen: some View {
        switch desk.screen {
        case .pick, .shoot:
            switch desk.connection {
            case .connecting where desk.roll.items.isEmpty:
                DeskPanel(symbol: "camera", title: "Connecting to the camera…", isWaiting: true,
                          lines: ["This takes a few seconds."])
            case .failed(let reason):
                DeskPanel(symbol: "exclamationmark.triangle", title: "The camera is connected but not answering",
                          lines: [reason, "Close other apps that use the camera, such as Imaging Edge or Photos. Then try again."],
                          actionTitle: "Try Again", action: desk.tryAgain)
            case .released:
                DeskPanel(symbol: "moon", title: "Lutty let go of the camera", lines: ["It does this when the Mac sleeps or Lutty was about to quit."],
                          actionTitle: "Connect Again", action: desk.tryAgain)
            default:
                if desk.screen == .shoot {
                    ShootView(desk: desk, shoot: desk.shoot, live: desk.shoot.live)
                } else {
                    PickView(desk: desk, receiver: receiver)
                }
            }
        case .connect: ConnectPanel(desk: desk, isSetUpToReceive: receiver.isSetUp)
        case .needsRemote:
            DeskPanel(symbol: "camera.aperture", title: "Shooting needs Remote Shoot",
                      lines: ["The camera is sharing its card right now."] + DeskSteps.usbMode("Remote Shoot"),
                      actionTitle: "Back to Pick", action: { desk.show(shooting: false) })
        case .transferOnly:
            DeskPanel(symbol: "camera.badge.ellipsis", title: "Choose another USB mode",
                      lines: ["The camera is in MTP mode, which Lutty cannot use."] + DeskSteps.usbMode("Remote Shoot"),
                      footnote: "This screen changes by itself once the camera is ready.")
        case .webcam(let deviceID):
            DeskPanel(symbol: "web.camera", title: "Your camera is a webcam now",
                      lines: ["It sends clean video to any app. For photos, choose Remote Shoot on the camera instead."],
                      actionTitle: "Open Record", action: { desk.openRecord(deviceID) })
        }
    }
}

/// What to do while no camera is there, or while macOS keeps one back.
private struct ConnectPanel: View {
    @ObservedObject var desk: CameraDesk
    let isSetUpToReceive: Bool

    var body: some View { panel.task { await desk.watchForBlockedCamera() } }

    @ViewBuilder private var panel: some View {
        if let blocked = desk.blockedCamera {
            DeskPanel(symbol: "lock", title: "macOS is keeping the camera back", isWaiting: true, lines: [
                "\(blocked) is plugged in, but Lutty cannot use it yet.",
                "If macOS asks whether Lutty may use files on a removable volume, choose Allow.",
                "If you refused before, turn on Removable Volumes for Lutty under Files & Folders, then open Lutty again.",
                "If it is already on, unplug the camera and plug it in again.",
            ], footnote: "Lutty is looking. This screen changes by itself.", actionTitle: "Open Privacy Settings", action: desk.openPrivacySettings)
        } else if isSetUpToReceive {
            DeskPanel(symbol: "wifi", title: "Receive photos over Wi-Fi", lines: [
                "Put the camera and this Mac on the same Wi-Fi or hotspot, then start.",
                "Each photo you take appears here by itself.",
                "Or connect the camera with a USB cable.",
            ], actionTitle: "Start Receiving", action: desk.startReceiving)
        } else {
            DeskPanel(symbol: "cable.connector", title: "Connect your camera", isWaiting: true, lines: [
                "Switch the camera on and plug it in with a USB cable that carries data.",
                "On the camera, choose Remote Shoot to shoot and pick, or Mass Storage to pick only.",
                "You can also put its card in a reader.",
                "To get photos over Wi-Fi without a cable, connect once in Remote Shoot and choose Receive over Wi-Fi.",
            ], footnote: "Lutty is looking. This screen changes by itself.")
        }
    }
}

// MARK: - Top bar

private struct DeskTopBar: View {
    @ObservedObject var desk: CameraDesk
    @ObservedObject var shoot: DeskShoot

    var body: some View {
        HStack(spacing: 12) {
            if desk.canSwitchScreen {
                LuttySegments(title: "Camera", selection: Binding(get: { desk.screen != .pick }, set: { desk.show(shooting: $0) }),
                              choices: [LuttyChoice(false, "Pick"), LuttyChoice(true, "Shoot")], showsTitle: true,
                              detail: { ($0 ? "Live view and the shutter." : "Choose pictures from the card.")
                                  + (CameraDesk.tabSwitchesScreen ? " Tab switches." : "") })
                    .frame(width: 150)
                    .accessibilityIdentifier("lutty.camera.screens")
            } else {
                Text("Camera").font(LuttyTheme.sectionFont)
            }
            status
            Spacer(minLength: 8)
            ReceiveControl(desk: desk, receiver: desk.receiver)
            if desk.screen == .pick, !desk.roll.items.isEmpty { filters }
            LuttyCloseButton(label: "Leave Camera",
                             detail: "Go back to Lutty. The camera's settings go back too. Escape and ⌘W do the same.",
                             accessibilityIdentifier: "lutty.camera.leave", action: desk.leave)
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(LuttyTheme.chrome)
    }

    private var status: some View {
        HStack(spacing: 10) {
            if let name = desk.presence?.name {
                // A cut-off name says less than none.
                ViewThatFits(in: .horizontal) {
                    Text(name).font(LuttyTheme.secondaryFont.weight(.medium)).lineLimit(1).fixedSize()
                        .foregroundStyle(LuttyTheme.secondary)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            if desk.connection == .reconnecting {
                LuttyStatusPill("Reconnecting…", icon: "cable.connector", tint: LuttyTheme.warning)
            } else if desk.isCardGone {
                LuttyStatusPill("Disconnected", icon: "cable.connector", tint: LuttyTheme.warning)
            }
            if let status = shoot.status, desk.connection == .ready || desk.connection == .reconnecting {
                if let battery = status.batteryPercent {
                    let isLow = battery <= 15
                    fact("\(battery)%", symbol: batterySymbol(battery), tint: isLow ? LuttyTheme.warning : nil,
                         spoken: isLow ? "Battery low, \(battery) percent" : "Battery \(battery) percent")
                }
                if !status.hasCard {
                    fact("No card", symbol: "sdcard", tint: LuttyTheme.warning, spoken: "No card in the camera")
                } else if shoot.isVideo, let seconds = status.movieSecondsRemaining {
                    fact(DeskReadout.movieSpace(seconds), symbol: "sdcard", tint: seconds < 300 ? LuttyTheme.warning : nil,
                         spoken: "Room for \(DeskReadout.movieSpace(seconds)) of video")
                } else if let shots = status.shotsRemaining {
                    fact("\(shots)", symbol: "sdcard", tint: shots < 20 ? LuttyTheme.warning : nil, spoken: "Room for \(shots) photos")
                }
                if status.heat != .normal {
                    fact(status.heat == .hot ? "Too hot" : "Warm", symbol: "thermometer.high",
                         tint: status.heat == .hot ? LuttyTheme.error : LuttyTheme.warning, spoken: "The camera is \(status.heat == .hot ? "too hot" : "warm")")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.camera.status")
    }

    private func fact(_ text: String, symbol: String, tint: Color?, spoken: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(LuttyTheme.captionFont)
            Text(text).font(LuttyTheme.secondaryFont.monospacedDigit())
        }
        .foregroundStyle(tint ?? LuttyTheme.secondary)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private func batterySymbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }

    private var filters: some View {
        HStack(spacing: 6) {
            ForEach(RollFilter.allCases) { filter in
                let count = desk.roll[filter].count
                LuttyChip(title(filter, count), detail: tooltip(filter), isSelected: desk.filter == filter) { desk.choose(filter) }
                    .accessibilityLabel("\(spoken(filter)), \(count)")
                    .accessibilityIdentifier("lutty.camera.filter.\(filter)")
            }
        }
        .monospacedDigit()
        .fixedSize()
    }

    private func title(_ filter: RollFilter, _ count: Int) -> String {
        switch filter {
        case .new: "New · \(count)"
        case .starred: "★5 · \(count)"
        case .all: "All · \(count)"
        }
    }

    private func spoken(_ filter: RollFilter) -> String {
        switch filter {
        case .new: "New"
        case .starred: "Five stars"
        case .all: "All"
        }
    }

    private func tooltip(_ filter: RollFilter) -> String {
        switch filter {
        case .new: "Not copied, imported or marked as seen yet. Press 1."
        case .starred: "Pictures you gave five stars on the camera. New ones come first. Press 2."
        case .all: "Everything on the card. Press 3."
        }
    }
}

// MARK: - Panels

enum DeskSteps {
    /// Where the A7C II keeps its USB mode.
    static func usbMode(_ mode: String) -> [String] {
        ["On the camera, press MENU, then Setup › USB › USB Connection Mode › \(mode).",
         "If the camera asks when you plug it in, choose \(mode) there."]
    }
}

/// A quieter button beside a panel's solid one.
struct DeskChoice: Identifiable {
    let title: String
    let action: () -> Void
    var id: String { title }

    init(_ title: String, _ action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
}

/// One thing to say, and at most one thing to do.
struct DeskPanel<Extra: View>: View {
    let symbol: String
    let title: String
    var isWaiting = false
    let lines: [String]
    var footnote: String?
    var actionTitle: String?
    var action: () -> Void = {}
    var others: [DeskChoice] = []
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: symbol)
                .font(LuttyTheme.emptyStateGlyphFont)
                .foregroundStyle(LuttyTheme.accent)
                .accessibilityHidden(true)
            Text(title).font(LuttyTheme.titleFont).multilineTextAlignment(.center)
            VStack(alignment: lines.count > 1 ? .leading : .center, spacing: 10) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if lines.count > 1 {
                            Circle().fill(LuttyTheme.muted).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                                .accessibilityHidden(true)
                        }
                        Text(line).font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
                            .multilineTextAlignment(lines.count > 1 ? .leading : .center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: 460)
            extra()
            HStack(spacing: 10) {
                ForEach(others) { other in
                    Button(other.title, action: other.action).buttonStyle(LuttyButtonStyle())
                        .accessibilityIdentifier("lutty.camera.panel.\(other.title)")
                }
                if let actionTitle {
                    Button(action: action) {
                        HStack(spacing: 8) {
                            Text(actionTitle).font(LuttyTheme.bodyFont.weight(.semibold))
                            Text("↩").font(LuttyTheme.secondaryFont).opacity(0.7).accessibilityHidden(true)
                        }
                        .padding(.horizontal, 8)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: true))
                    .accessibilityLabel(actionTitle)
                    .accessibilityIdentifier("lutty.camera.panel.action")
                }
            }
            if footnote != nil || isWaiting {
                HStack(spacing: 8) {
                    if isWaiting { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    if let footnote { Text(footnote).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.muted) }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.camera.panel")
    }
}

extension DeskPanel where Extra == EmptyView {
    init(symbol: String, title: String, isWaiting: Bool = false, lines: [String], footnote: String? = nil, actionTitle: String? = nil,
         action: @escaping () -> Void = {}, others: [DeskChoice] = []) {
        self.init(symbol: symbol, title: title, isWaiting: isWaiting, lines: lines, footnote: footnote, actionTitle: actionTitle,
                  action: action, others: others) { EmptyView() }
    }
}
