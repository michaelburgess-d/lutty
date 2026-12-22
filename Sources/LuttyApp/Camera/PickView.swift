import AppKit
import LuttyAppServices
import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// One large picture that already looks right, the card under it, and one button.
struct PickView: View {
    @ObservedObject var desk: CameraDesk
    @ObservedObject var receiver: DeskReceiver

    var body: some View {
        if desk.roll.items.isEmpty {
            VStack(spacing: 0) { empty }
        } else {
            VStack(spacing: 0) {
                topNote
                stage.frame(maxWidth: .infinity, maxHeight: .infinity)
                DeskFilmstrip(desk: desk)
                DeskLookRow(desk: desk, photo: desk.lookPhoto).padding(.top, 8)
                DeskBar(desk: desk) {
                    if !desk.selection.picked.isEmpty {
                        LuttyChip("\(desk.selection.picked.count) picked", icon: "xmark.circle.fill",
                                  detail: "Unpick them all. Space picks the picture in view.", isSelected: true, action: desk.clearPicks)
                            .fixedSize()
                            .accessibilityLabel("Unpick \(desk.selection.picked.count) pictures")
                            .accessibilityIdentifier("lutty.camera.clearPicks")
                    }
                }
                DeskHints(text: "← → move   Space pick   ↑ ↓ look   A adjust   ↩ \(desk.destination.title(count: 1))   Esc leave")
            }
        }
    }

    // MARK: Nothing to show

    @ViewBuilder private var empty: some View {
        // The bar that usually says so comes with the first picture.
        if case .failed(let problem) = desk.work { note(problem, []) }
        emptyState.frame(maxHeight: .infinity)
    }

    @ViewBuilder private var emptyState: some View {
        switch receiver.state {
        case .off: emptyCard
        case .starting, .waiting:
            DeskPanel(symbol: "wifi", title: "Waiting for the camera", isWaiting: true, lines: [
                "Switch the camera on and join it to the same Wi-Fi or hotspot as this Mac.",
                "Take a photo, and it appears here.",
            ])
        case .blocked:
            DeskPanel(symbol: "exclamationmark.triangle", title: "Your Mac is keeping the camera out", lines: [
                "Open System Settings › Network › Firewall › Options and allow incoming connections for Lutty.",
                "Lutty carries on by itself once it is allowed.",
            ])
        case .connected:
            DeskPanel(symbol: "wifi", title: "The camera is connected", isWaiting: true, lines: ["Take a photo, and it appears here."])
        case .receiving(let name):
            DeskPanel(symbol: "wifi", title: "Receiving \(name)…", isWaiting: true, lines: ["The first photo is on its way."])
        case .stopped(let reason):
            DeskPanel(symbol: "exclamationmark.triangle", title: "Lutty is not receiving", lines: [reason],
                      actionTitle: "Try Again", action: desk.startReceiving)
        }
    }

    @ViewBuilder private var emptyCard: some View {
        switch desk.listing {
        case .reading:
            DeskPanel(symbol: "sdcard", title: "Reading the card…", isWaiting: true, lines: ["The newest pictures come first."])
        case .failed, .ready:
            if desk.shoot.status?.hasCard == false {
                DeskPanel(symbol: "sdcard", title: "No card in the camera", lines: ["Put a card in. Its pictures appear here."])
            } else if case .failed(let reason) = desk.listing, desk.offersReceiving {
                DeskPanel(symbol: "wifi", title: "The camera sends its photos instead", lines: [reason],
                          actionTitle: "Start Receiving", action: desk.startReceiving, others: [.init("Turn Off", receiver.turnOff)])
            } else if case .failed(let reason) = desk.listing {
                DeskPanel(symbol: "exclamationmark.triangle", title: "Lutty cannot read the card", lines: [reason],
                          actionTitle: "Try Again", action: desk.readAgain)
            } else if desk.isMounted {
                DeskPanel(symbol: "photo.on.rectangle.angled", title: "No pictures on this card",
                          lines: ["Take some photos, then connect the camera again."])
            } else {
                DeskPanel(symbol: "photo.on.rectangle.angled", title: "No pictures yet",
                          lines: ["Take a photo and it appears here."])
            }
        }
    }

    // MARK: The picture

    private var stage: some View {
        ZStack {
            if let image = desk.shown.image {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                    .accessibilityElement()
                    .accessibilityLabel(spokenPicture)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("lutty.camera.picture")
                    // Over the cable a clip only comes as 160 by 120 pixels, which would be a blur at full size.
                    .frame(maxWidth: isSmallClip ? 400 : .infinity, maxHeight: isSmallClip ? 300 : .infinity)
            } else if desk.items.isEmpty {
                VStack(spacing: 12) {
                    Text(desk.filter == .new ? "Nothing new" : "No five-star pictures").font(LuttyTheme.emptyStateHeadingFont)
                    Button("Show All") { desk.choose(.all) }.buttonStyle(LuttyButtonStyle())
                        .accessibilityIdentifier("lutty.camera.showAll")
                }
            } else {
                Image(systemName: desk.current?.kind == .clip ? "video" : "photo")
                    .font(LuttyTheme.emptyStateGlyphFont).foregroundStyle(LuttyTheme.muted).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) { facts }
        .overlay(alignment: .bottomTrailing) { stageNote }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var isSmallClip: Bool {
        desk.current?.kind == .clip && desk.shown.stage != .full && (desk.shown.image?.width ?? 0) < 400
    }

    @ViewBuilder private var facts: some View {
        if let item = desk.current {
            HStack(spacing: 8) {
                Text(item.name).fontWeight(.semibold)
                if item.rating > 0 { Text(String(repeating: "★", count: min(5, item.rating))) }
                if item.hasRAW { Text(item.hasJPEG ? "RAW + JPEG" : "RAW") }
                if item.kind == .clip {
                    Text(desk.shown.seconds.map { "Clip \(DeskReadout.recordingTime(Int($0.rounded())))" } ?? "Clip")
                }
                if item.isSLog3 { Text("S-Log3") }
                if desk.roll.done.contains(item.id) { Text("Done").foregroundStyle(LuttyTheme.success) }
            }
            .modifier(DeskOverPicture())
        }
    }

    /// Why nothing newer comes, above the picture. The pictures that are here stay.
    @ViewBuilder private var topNote: some View {
        if case .stopped(let reason) = receiver.state {
            note(reason, [.init("Start Again", desk.startReceiving)])
        } else if receiver.state == .blocked {
            note("The macOS firewall is keeping the camera out. Allow Lutty in System Settings › Network › Firewall › Options.", [])
        } else if case .failed(let reason) = desk.listing, !receiver.isOn {
            if desk.offersReceiving {
                note(reason, [.init("Start Receiving", desk.startReceiving), .init("Turn Off", receiver.turnOff)])
            } else {
                note(reason, [.init("Try Again", desk.readAgain)])
            }
        }
    }

    private func note(_ reason: String, _ choices: [DeskChoice]) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(LuttyTheme.warning).accessibilityHidden(true)
            Text(reason).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            ForEach(choices) { Button($0.title, action: $0.action).buttonStyle(LuttyLinkButtonStyle()).fixedSize() }
        }
        .font(LuttyTheme.secondaryFont)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.camera.cardNote")
    }

    @ViewBuilder private var stageNote: some View {
        switch desk.shown.stage {
        case .slow:
            note("Still getting this picture from the camera…", isWaiting: true)
        case .quick where desk.current?.kind == .photo && desk.current?.hasJPEG == false:
            note("Developing the RAW…", isWaiting: true)
        case .quick where desk.current?.kind == .clip:
            note("The camera only shows clips this small. Import brings the full clip.")
        case .failed(let reason):
            note(desk.shown.image == nil ? reason : "Small preview only. \(reason)", symbol: "exclamationmark.triangle")
        case .waiting, .quick, .full: EmptyView()
        }
    }

    private func note(_ text: String, symbol: String? = nil, isWaiting: Bool = false) -> some View {
        HStack(spacing: 6) {
            if isWaiting { ProgressView().controlSize(.mini) }
            if let symbol { Image(systemName: symbol).foregroundStyle(LuttyTheme.warning) }
            Text(text).lineLimit(2)
        }
        .modifier(DeskOverPicture())
        .accessibilityIdentifier("lutty.camera.pictureNote")
    }

    private var spokenPicture: String {
        guard let item = desk.current else { return "Picture" }
        return "\(item.name), \(desk.look.title), Auto \(desk.isAuto ? "on" : "off")"
    }
}

/// Small words over a picture, readable on any of them.
struct DeskOverPicture: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(LuttyTheme.captionFont.monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .padding(8)
    }
}

// MARK: - Filmstrip

private struct DeskFilmstrip: View {
    @ObservedObject var desk: CameraDesk

    var body: some View {
        let items = desk.items
        let titles = titles(items)
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .bottom, spacing: 6) {
                    ForEach(items) { item in
                        let title = titles[item.id]
                        VStack(alignment: .leading, spacing: 4) {
                            Color.clear.frame(width: DeskFilmTile.size.width, height: 13)
                                .overlay(alignment: .leading) {
                                    if let title {
                                        Text(title).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).fixedSize()
                                    }
                                }
                            DeskFilmTile(item: item, isCurrent: item.id == desk.selection.current,
                                         isPicked: desk.selection.picked.contains(item.id), isDone: desk.roll.done.contains(item.id),
                                         store: desk.tiles, tile: desk.tiles.tile(item.id)) { desk.click(item, modifiers: $0) }
                                .luttyContextMenu { menu(item) }
                        }
                        // A session is always wide enough for its own title.
                        .padding(.leading, title != nil && item.id != items.first?.id ? 14 : 0)
                        .id(item.id)
                    }
                    if desk.listing == .reading {
                        ProgressView().controlSize(.small).frame(width: 40, height: DeskFilmTile.size.height)
                            .accessibilityLabel("Reading older pictures")
                    }
                }
                .padding(.horizontal, 14)
            }
            .scrollIndicators(.never)
            .frame(height: DeskFilmTile.size.height + 18)
            .onChange(of: desk.selection.current) { _, id in
                guard let id else { return }
                luttyWithAnimation(.easeOut(duration: 0.15)) {
                    scroll.scrollTo(id)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pictures")
        .accessibilityIdentifier("lutty.camera.filmstrip")
    }

    /// A title over the first picture of each session. One that would run into the next is left out.
    private func titles(_ items: [RollItem]) -> [RollItem.ID: String] {
        let now = CameraClock(milliseconds: UInt64(max(0, Date.now.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) * 1000))
        var titles: [RollItem.ID: String] = [:]
        for session in DeskRoll.sessions(items) {
            guard let first = session.items.first else { continue }
            titles[first.id] = session.items.count > 1 ? DeskRoll.title(session.began, now: now)
                : String(DeskRoll.title(session.began, now: now).split(separator: " ").dropLast().joined(separator: " "))
        }
        return titles
    }

    private func menu(_ item: RollItem) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: item.name)
        let isPicked = desk.selection.picked.contains(item.id)
        LuttyNativeMenu.addItem(to: menu, title: isPicked ? "Unpick" : "Pick", symbol: "checkmark.circle") { desk.togglePick(item) }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Mark as Seen", symbol: "eye",
                                toolTip: "Take it out of New. Nothing changes on the card.") { desk.markSeen(item) }
        return menu
    }
}

// MARK: - Looks

/// The looks as tiles of the picture in view. Shared by Pick and Shoot.
struct DeskLookRow: View {
    @ObservedObject var desk: CameraDesk
    let photo: StyleThumbnailRenderer.Photo?

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(desk.looks) { look in
                        DeskLookTile(look: look, isLast: look.id == desk.lastLookID,
                                     isSelected: look.id == desk.lookID, photo: photo, renderer: desk.lookTiles) {
                            desk.chooseLook(look.id)
                        }
                        .id(look.id)
                    }
                }
                .padding(.horizontal, 14)
            }
            .scrollIndicators(.never)
            .frame(height: DeskLookTile.size.height + 20)
            .onChange(of: desk.lookID) { _, id in
                luttyWithAnimation(.easeOut(duration: 0.15)) {
                    scroll.scrollTo(id)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Looks")
        .accessibilityIdentifier("lutty.camera.looks")
    }
}

// MARK: - The bar with the one button

struct DeskBar<Extra: View>: View {
    @ObservedObject var desk: CameraDesk
    /// False in Shoot until there is a photo to send, when the shutter is the solid button.
    var hasTarget = true
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        HStack(spacing: 12) {
            Toggle(isOn: Binding(get: { desk.isAuto }, set: { _ in desk.toggleAuto() })) {
                Text("Auto Adjust").font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .toggleStyle(LuttyToggleStyle())
            .fixedSize()
            .optionTooltip("Auto Adjust", detail: "Lutty measures each photo and corrects its light and colour. On for RAW and S-Log3, off for camera JPEGs. Press A.")
            .accessibilityLabel("Auto Adjust")
            .accessibilityIdentifier("lutty.camera.auto")

            LuttySegments(title: "Crop", selection: Binding(get: { desk.crop }, set: { desk.chooseCrop($0) }),
                          choices: [LuttyChoice(.none, "Full"), LuttyChoice(.portrait, "4:5"), LuttyChoice(.story, "9:16")],
                          showsTitle: true, detail: cropDetail)
                .frame(width: 168)
                .accessibilityIdentifier("lutty.camera.crop")

            extra()
            Spacer(minLength: 4)
            DeskWorkText(desk: desk)
            if hasTarget { mainButton }
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
    }

    private func cropDetail(_ crop: DeskCrop) -> String {
        switch crop {
        case .none: "The whole picture."
        case .portrait: "An Instagram post."
        case .story: "An Instagram story, or a phone wallpaper."
        }
    }

    private var mainButton: some View {
        LuttySplitButton(title: desk.destination.title(count: desk.targetCount) + "  ↩", systemImage: desk.destination.symbol,
                         prominent: true, detail: desk.destination.detail + " Press Return.", menuTitle: "Other Destinations",
                         menuDetail: "The one you use last becomes this button.", actionIdentifier: "lutty.camera.deliver",
                         menuIdentifier: "lutty.camera.destinations", action: { desk.deliver(desk.destination) }) {
            ForEach(DeskDestination.allCases) { destination in
                if destination == .share || destination == .importFiles { Divider() }
                Button { desk.deliver(destination) } label: {
                    Label(menuTitle(destination), systemImage: destination.symbol)
                }
            }
        }
        .fixedSize()
        .luttyDisabled(reason: undeliverable, title: desk.destination.title(count: max(1, desk.targetCount)))
        .background(DeskShareAnchor(desk: desk))
    }

    private var undeliverable: String? {
        if desk.work.isRunning { return "Wait until this is done, or press Stop." }
        guard desk.targetCount == 0 else { return nil }
        return desk.screen == .shoot ? "Take a photo first." : "Choose a picture first."
    }

    private func menuTitle(_ destination: DeskDestination) -> String {
        let title = destination.title(count: desk.targetCount)
        return switch destination {
        case .whatsApp: title + "   ⌘C"
        case .importFiles: title + "   ⌘S"
        case .openInLutty: title + "   ⌘O"
        case .instagramPost: title + " (4:5)"
        case .instagramStory: title + " (9:16)"
        default: title
        }
    }
}

/// What the last press did, beside the button that did it.
private struct DeskWorkText: View {
    @ObservedObject var desk: CameraDesk

    var body: some View {
        HStack(spacing: 8) {
            switch desk.work {
            case .idle: EmptyView()
            case .running(let text, let fraction):
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(fraction.map { "\(text) · \(Int($0 * 100))%" } ?? text).foregroundStyle(LuttyTheme.secondary).monospacedDigit()
                Button("Stop", action: desk.stopWork).buttonStyle(LuttyLinkButtonStyle())
                    .accessibilityIdentifier("lutty.camera.stop")
            case .done(let text, let folder):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(LuttyTheme.success).accessibilityHidden(true)
                Text(text)
                if let folder {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }.buttonStyle(LuttyLinkButtonStyle())
                }
            case .failed(let text):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LuttyTheme.warning).accessibilityHidden(true)
                Text(text)
            }
        }
        .font(LuttyTheme.secondaryFont)
        .lineLimit(2)
        .multilineTextAlignment(.trailing)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.camera.work")
    }
}

/// The share menu opens from the main button, however it was started.
private struct DeskShareAnchor: NSViewRepresentable {
    let desk: CameraDesk
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        desk.shareAnchor = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct DeskHints: View {
    let text: String
    var body: some View {
        Text(text)
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.muted)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 8)
            .accessibilityHidden(true)
    }
}
