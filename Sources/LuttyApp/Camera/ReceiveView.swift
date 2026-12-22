import LuttyCamera
import LuttyDesignSystem
import SwiftUI

/// Setting up the camera to send its photos here, and turning that off.
struct ReceivePage: View {
    @ObservedObject var desk: CameraDesk
    @ObservedObject var receiver: DeskReceiver
    let page: DeskReceiver.Page

    var body: some View {
        switch page {
        case .overview:
            DeskPanel(symbol: "wifi", title: "Receiving over Wi-Fi is set up", lines: [
                "New photos come to this Mac while Lutty is receiving.",
                "Joined another network or hotspot? Set it up again there, because the camera remembers this Mac's address.",
                "Turn it off to read the camera's card over USB again.",
            ], actionTitle: "Start Receiving", action: desk.startReceiving, others: [
                .init("Set Up Again…") { receiver.show(.setUp) }, .init("Turn Off", receiver.turnOff), .init("Back", receiver.closePage),
            ])
        case .setUp where receiver.networks.isEmpty:
            DeskPanel(symbol: "wifi.slash", title: "This Mac is on no network", lines: [receiver.noNetworkText],
                      actionTitle: "Look Again", action: { receiver.show(.setUp) }, others: [.init("Back", receiver.closePage)])
        case .setUp:
            DeskPanel(symbol: "wifi", title: "Receive photos over Wi-Fi", lines: [
                "First join this Mac to the network or phone hotspot you will shoot on. The camera remembers the address this Mac has now.",
                "The camera will then send every new photo to this Mac on that network.",
                "Until you turn this off, its card can't be read over USB.",
            ], actionTitle: "Set Up Camera", action: receiver.setUp, others: [.init("Cancel", receiver.closePage)]) {
                if receiver.networks.count > 1 {
                    LuttyPicker("Network", selection: $receiver.networkID,
                                choices: receiver.networks.map { LuttyChoice(Optional($0.id), $0.name) })
                        .frame(maxWidth: 320)
                        .optionTooltip("Network", detail: "The one the camera will be on too.")
                        .accessibilityIdentifier("lutty.camera.receive.network")
                }
            }
        case .working(let text):
            DeskPanel(symbol: "wifi", title: text, isWaiting: true, lines: ["Leave the cable in. This takes a few seconds."])
        case .ready:
            DeskPanel(symbol: "checkmark.circle", title: "The camera will send its photos here", lines: [
                "You can unplug the cable now.",
                "Join the camera to the same network or hotspot as this Mac.",
                "Take a photo while Lutty is receiving, and it appears in Pick.",
            ], actionTitle: "Start Receiving", action: desk.startReceiving, others: [.init("Later", receiver.closePage)])
        case .failed(let reason):
            DeskPanel(symbol: "exclamationmark.triangle", title: "That did not work", lines: [reason],
                      actionTitle: "Back", action: { receiver.show(receiver.isSetUp ? .overview : .setUp) },
                      others: [.init("Close", receiver.closePage)])
        }
    }
}

/// In the top bar: that receiving is on, with its Stop, or the way to it.
struct ReceiveControl: View {
    @ObservedObject var desk: CameraDesk
    @ObservedObject var receiver: DeskReceiver

    var body: some View {
        if receiver.isOn {
            HStack(spacing: 8) {
                LuttyStatusPill(text, icon: "wifi", tint: tint)
                    .accessibilityIdentifier("lutty.camera.receive.state")
                Button("Stop", action: receiver.stop).buttonStyle(LuttyLinkButtonStyle())
                    .accessibilityLabel("Stop Receiving")
                    .accessibilityIdentifier("lutty.camera.receive.stop")
            }
            .fixedSize()
        } else if receiver.page == nil, desk.canSetUpReceiving || (desk.canReceiveWithoutCable && receiver.state == .off) {
            ViewThatFits(in: .horizontal) {
                button(showsTitle: true)
                button(showsTitle: false)
            }
        }
    }

    private func button(showsTitle: Bool) -> some View {
        let startsNow = !desk.canSetUpReceiving
        return LuttyIconButton(title: startsNow ? "Start Receiving" : "Receive over Wi-Fi…", systemImage: "wifi",
                               detail: "Photos come to this Mac over Wi-Fi or a phone's hotspot as you take them.", showsTitle: showsTitle) {
            if startsNow { desk.startReceiving() } else { receiver.show(receiver.isSetUp ? .overview : .setUp) }
        }
        .accessibilityIdentifier("lutty.camera.receive")
    }

    private var tint: Color {
        switch receiver.state {
        case .connected, .receiving: LuttyTheme.success
        case .blocked: LuttyTheme.warning
        default: LuttyTheme.accent
        }
    }

    private var text: String {
        switch receiver.state {
        case .connected: "Receiving · camera connected"
        case .receiving(let name): "Receiving \(name)"
        case .blocked: "Blocked by the firewall"
        default: "Receiving · waiting for the camera"
        }
    }
}
