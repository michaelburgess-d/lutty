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
                if let item = desk.current, item.hasMotion || isInBurst {
                    Button(item.hasMotion ? "Play Live Photo…" : "Play Burst…") { desk.motionReview = item }
                }
                stage.frame(maxWidth: .infinity, maxHeight: .infinity)
                DeskFilmstrip(desk: desk)
                    .sheet(item: $desk.motionReview) { item in MotionReview(desk: desk, item: item) }
                DeskLookRow(desk: desk, photo: desk.lookPhoto).padding(.top, 8)
                DeskBar(desk: desk, handover: desk.handover) {
                    let count = desk.selection.range.count
                    if count > 0 {
                        LuttyChip("\(count) selected", icon: "xmark.circle.fill",
                                  detail: "P, X and U mark them all. Click to select only the picture in view.", isSelected: true,
                                  action: desk.clearRange)
                            .fixedSize()
                            .accessibilityLabel("Clear the selection of \(count) pictures")
                            .accessibilityIdentifier("lutty.camera.clearSelection")
                    }
                }
                DeskHints(text: "P five stars   X reject   ← → move\(isInBurst ? "   ⌥← ⌥→ burst" : "")   hold Z look closely   Esc leave")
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
        switch desk.source {
        case .camera: emptyCamera
        case .photos, .iPhone: emptyLibrary
        }
    }

    @ViewBuilder private var emptyLibrary: some View {
        let name = desk.capabilities.subject
        switch desk.listing {
        case .reading:
            DeskPanel(symbol: "photo.on.rectangle.angled", title: "Reading \(name)…", isWaiting: true, lines: ["The newest pictures come first."])
        case .failed(let reason):
            DeskPanel(symbol: "exclamationmark.triangle", title: "Lutty cannot read \(name)", lines: [reason],
                      actionTitle: "Try Again", action: desk.readAgain)
        case .ready:
            if desk.source == .photos, desk.isLimitedPhotos {
                DeskPanel(symbol: "lock", title: "Lutty can only see selected photos", lines: [
                    "Photos access is set to Selected Photos, so new pictures do not appear here.",
                    "Allow Full Access for Lutty in System Settings, under Privacy & Security › Photos, then try again.",
                ], actionTitle: "Open Privacy Settings", action: desk.openPhotosSettings, others: [.init("Try Again", desk.tryAgain)])
            } else {
                DeskPanel(symbol: "photo.on.rectangle.angled", title: "No pictures \(desk.capabilities.place)", lines: [
                    desk.source == .photos ? "Screenshots and screen recordings are left out."
                        : "Photos that are only in iCloud are not on the iPhone. Choose Photos for those.",
                ])
            }
        }
    }

    @ViewBuilder private var emptyCamera: some View {
        let target = desk.capabilities.hasConnectionHelp ? "the card" : desk.capabilities.subject
        switch desk.listing {
        case .reading:
            DeskPanel(symbol: "sdcard", title: "Reading \(target)…", isWaiting: true,
                      lines: [desk.capabilities.hasConnectionHelp ? "The newest pictures come first." : "The newest clips come first."])
        case .failed, .ready:
            if desk.shoot.status?.hasCard == false {
                DeskPanel(symbol: "sdcard", title: "No card in the camera", lines: ["Put a card in. Its pictures appear here."])
            } else if case .failed(let reason) = desk.listing, desk.offersReceiving {
                DeskPanel(symbol: "wifi", title: "The camera sends its photos instead", lines: [reason],
                          actionTitle: "Start Receiving", action: desk.startReceiving, others: [.init("Turn Off", receiver.turnOff)])
            } else if case .failed(let reason) = desk.listing {
                DeskPanel(symbol: "exclamationmark.triangle", title: "Lutty cannot read \(target)", lines: [reason],
                          actionTitle: "Try Again", action: desk.readAgain)
            } else if desk.isMounted {
                if desk.capabilities.hasConnectionHelp {
                    DeskPanel(symbol: "photo.on.rectangle.angled", title: "No pictures on this card",
                              lines: ["Take some photos, then connect the camera again."])
                } else {
                    DeskPanel(symbol: "video", title: "No clips \(desk.capabilities.place)",
                              lines: ["Record a flight, then connect \(desk.capabilities.subject) again."])
                }
            } else {
                DeskPanel(symbol: "photo.on.rectangle.angled", title: "No pictures yet",
                          lines: ["Take a photo and it appears here."])
            }
        }
    }

    // MARK: The picture

    private var stage: some View {
        ZStack {
            if let image = desk.closeLook?.image ?? desk.shown.image {
                ZStack {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                        // The one before stays underneath until this one has faded in.
                        .id(ObjectIdentifier(image))
                        .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.linear(duration: 0.01).delay(0.2))))
                }
                // One element for every picture, so VoiceOver stays on it from step to step.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenPicture)
                .accessibilityAddTraits(.isImage)
                .accessibilityAction(named: desk.closeLook == nil ? "Look Closely" : "Show the Whole Picture", desk.toggleCloseLook)
                .accessibilityIdentifier("lutty.camera.picture")
                // Over the cable a clip only comes as 160 by 120 pixels, which would be a blur at full size.
                .frame(maxWidth: isSmallClip ? 400 : .infinity, maxHeight: isSmallClip ? 300 : .infinity)
            } else if desk.rows.pictures.isEmpty {
                VStack(spacing: 12) {
                    Text(desk.pile == .review ? "Nothing left to review" : "No five-star pictures").font(LuttyTheme.emptyStateHeadingFont)
                    if desk.pile == .picks {
                        Text("Press P on a picture to give it five stars.").font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
                    }
                    HStack(spacing: 10) {
                        if desk.pile == .picks, desk.counts[.review] ?? 0 > 0 {
                            Button("Review") { desk.choose(.review) }.buttonStyle(LuttyButtonStyle())
                                .optionTooltip("Review", detail: "Pictures that aren't decided yet.", key: ControlKey.camera(.pile(.review)))
                                .accessibilityIdentifier("lutty.camera.showReview")
                        }
                        Button("Show All") { desk.choose(.all) }.buttonStyle(LuttyButtonStyle())
                            .optionTooltip("Show All", detail: "Everything \(desk.capabilities.place).", key: ControlKey.camera(.pile(.all)))
                            .accessibilityIdentifier("lutty.camera.showAll")
                    }
                }
            } else {
                Image(systemName: desk.current?.kind == .clip ? "video" : "photo")
                    .font(LuttyTheme.emptyStateGlyphFont).foregroundStyle(LuttyTheme.muted).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if let ready = desk.readyText {
                Text(ready).modifier(DeskOverPicture()).accessibilityIdentifier("lutty.camera.ready")
            }
        }
        .overlay(alignment: .bottomLeading) { facts }
        .overlay(alignment: .bottomTrailing) { stageNote }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var burst: (place: Int, count: Int)? {
        guard let id = desk.selection.current, desk.roll.bursts[id] != nil else { return nil }
        let burst = desk.burst(of: id)
        guard burst.count > 1, let place = burst.firstIndex(of: id) else { return nil }
        return (place + 1, burst.count)
    }

    private var isInBurst: Bool { burst != nil }

    private var isSmallClip: Bool {
        desk.current?.kind == .clip && desk.shown.stage != .full && (desk.shown.image?.width ?? 0) < 400
    }

    @ViewBuilder private var facts: some View {
        if let item = desk.current {
            HStack(spacing: 8) {
                Text(item.name).fontWeight(.semibold)
                switch desk.roll.mark(item) {
                case .pick: Text("★★★★★").foregroundStyle(LuttyTheme.accent).accessibilityLabel("Five stars")
                case .reject: Text("Rejected").foregroundStyle(LuttyTheme.warning)
                case .unmarked:
                    if desk.capabilities.hasCameraStars, (1...4).contains(item.rating) {
                        Text(String(repeating: "★", count: item.rating)).accessibilityLabel("\(item.rating) stars from the camera")
                    }
                }
                if let burst { Text("\(burst.place) of \(burst.count) in a burst") }
                if let problem = desk.roll.scores[item.id]?.problem { Text(problem).foregroundStyle(LuttyTheme.warning) }
                if item.hasRAW { Text(item.hasJPEG ? "RAW + JPEG" : "RAW") }
                if item.kind == .clip {
                    let duration = (desk.shown.seconds ?? item.durationSeconds).flatMap { seconds -> String? in
                        guard seconds.isFinite, seconds >= 0, seconds <= 365 * 86_400 else { return nil }
                        return "Clip \(DeskReadout.recordingTime(Int(seconds.rounded())))"
                    }
                    Text(duration ?? "Clip")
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
        } else if desk.source == .photos, desk.isLimitedPhotos {
            note("Photos access is limited to selected photos. New photos will not appear until you allow Full Access.",
                 [.init("Open Privacy Settings", desk.openPhotosSettings)])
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
            note(desk.capabilities.hasConnectionHelp ? "Still getting this picture from the camera…" : "Still getting this picture…", isWaiting: true)
        case .quick where desk.shown.isInCloud:
            note("Small preview only. The full \(desk.current?.kind == .clip ? "clip" : "photo") is in iCloud, and is downloaded when you use it.")
        case .quick where desk.current?.kind == .photo && desk.current?.hasJPEG == false && desk.current?.canOpen == true:
            note("Developing the RAW…", isWaiting: true)
        case .quick where desk.current?.kind == .photo && desk.current?.canOpen == false:
            note("Preview only. Import copies the RAW file.")
        case .quick where desk.current?.kind == .clip && desk.source == .iPhone:
            note("A small preview. Import brings the full clip.")
        case .quick where desk.current?.kind == .clip && desk.capabilities.canShoot && !desk.isMounted:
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

/// When the picture in view last changed. Nothing is drawn from it.
private final class LastMove: ObservableObject {
    var time = ContinuousClock.now
}

private struct DeskFilmstrip: View {
    @ObservedObject var desk: CameraDesk
    @StateObject private var moved = LastMove()

    var body: some View {
        let pictures = desk.rows.pictures, first = pictures.first?.id
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .bottom, spacing: 6) {
                    ForEach(pictures) { picture in
                        let title = desk.titles[picture.id]
                        VStack(alignment: .leading, spacing: 4) {
                            Color.clear.frame(width: DeskFilmTile.size.width, height: 13)
                                .overlay(alignment: .leading) {
                                    if let title {
                                        Text(title).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).fixedSize()
                                    }
                                }
                            if let item = desk.roll[picture.id] { tile(item, count: picture.count) }
                        }
                        // A session is always wide enough for its own title.
                        .padding(.leading, title != nil && picture.id != first ? 14 : 0)
                        .id(picture.id)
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
                // While an arrow key is held, each step would restart the animation and never get anywhere.
                let isFast = moved.time.duration(to: .now) < .milliseconds(200)
                moved.time = .now
                luttyWithAnimation(isFast ? nil : .easeOut(duration: 0.15)) { scroll.scrollTo(id) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pictures")
        .accessibilityIdentifier("lutty.camera.filmstrip")
    }

    private func tile(_ item: RollItem, count: Int) -> some View {
        let id = item.id
        return DeskFilmTile(item: item, mark: desk.roll.mark(item), showsCameraStars: desk.capabilities.hasCameraStars,
                            count: count, isCurrent: id == desk.selection.current,
                            isSelected: desk.selection.range.contains(id), isDone: desk.roll.done.contains(id),
                            store: desk.tiles, tile: desk.tiles.tile(id), click: { desk.click(id, modifiers: $0) },
                            openBurst: { desk.openBurst(id) })
            .luttyContextMenu { menu(item, count: count) }
    }

    private func menu(_ item: RollItem, count: Int) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: item.name)
        let mark = desk.roll.mark(item)
        if mark != .pick {
            LuttyNativeMenu.addItem(to: menu, title: "Five Stars", symbol: "star") { desk.mark(.pick, only: item.id) }
        }
        if mark != .reject {
            LuttyNativeMenu.addItem(to: menu, title: "Reject", symbol: "xmark") { desk.mark(.reject, only: item.id) }
        }
        if mark != .unmarked {
            LuttyNativeMenu.addItem(to: menu, title: mark == .pick ? "Clear Stars" : "Take Back Reject", symbol: "arrow.uturn.backward") {
                desk.mark(.unmarked, only: item.id)
            }
        }
        LuttyNativeMenu.addSeparator(to: menu)
        if count > 1 {
            LuttyNativeMenu.addItem(to: menu, title: "Show All \(count) of This Burst", symbol: "square.stack") { desk.openBurst(item.id) }
        }
        LuttyNativeMenu.addItem(to: menu, title: "Mark as Seen", symbol: "eye",
                                toolTip: "Take it out of To Review. Nothing changes \(desk.capabilities.place).") { desk.markSeen(item.id) }
        return menu
    }
}

// MARK: - Looks

/// The looks as tiles of the picture in view. Shared by Pick and Shoot.
struct DeskLookRow: View {
    @ObservedObject var desk: CameraDesk
    let photo: StyleThumbnailRenderer.Photo?

    var body: some View {
        let now = desk.looks.firstIndex { $0.id == desk.lookID } ?? 0
        let before = now > 0 ? desk.looks[now - 1].id : nil
        let after = now + 1 < desk.looks.count ? desk.looks[now + 1].id : nil
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(desk.looks) { look in
                        DeskLookTile(look: look, isLast: look.id == desk.lastLookID,
                                     isSelected: look.id == desk.lookID, photo: photo, renderer: desk.lookTiles,
                                     key: look.id == before ? ControlKey.camera(.look(-1)) : look.id == after ? ControlKey.camera(.look(1)) : nil) {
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
    @ObservedObject var handover: DeskHandover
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
            .optionTooltip("Auto Adjust", detail: "Lutty measures each photo and corrects its light and colour. On for RAW and S-Log3, off for camera JPEGs.",
                           key: ControlKey.camera(.auto))
            .accessibilityLabel("Auto Adjust")
            .accessibilityIdentifier("lutty.camera.auto")

            LuttySegments(title: "Crop", selection: Binding(get: { desk.crop }, set: { desk.chooseCrop($0) }),
                          choices: [LuttyChoice(.none, "Full"), LuttyChoice(.portrait, "4:5"), LuttyChoice(.story, "9:16")],
                          showsTitle: true, detail: cropDetail)
                .frame(width: 168)
                .accessibilityIdentifier("lutty.camera.crop")

            extra()
            Spacer(minLength: 4)
            if let progress = handover.progress, progress.isWaiting {
                Text("\(progress.capabilities.sentenceSubject) is disconnected. The rest follows when it is back.")
                    .font(LuttyTheme.secondaryFont).lineLimit(2).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("lutty.camera.waiting")
            }
            DeskWorkText(desk: desk)
            if hasTarget { quickButton }
            if desk.screen == .pick, handover.progress != nil || desk.isStyling { styleButton }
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

    /// Quiet once pictures have five stars, and then for the picture in view.
    private var quickButton: some View {
        let active = desk.primaryDestination
        let isMain = desk.screen == .shoot || (handover.progress == nil && !desk.isStyling)
        return LuttySplitButton(title: active.title(count: desk.targetCount), systemImage: active.symbol,
                                prominent: isMain,
                                detail: active.detail + (isMain ? "" : " This is for the picture in view, or the selected ones."),
                                menuTitle: "Other Destinations", menuDetail: "The one you use last becomes this button.",
                                actionIdentifier: "lutty.camera.deliver", menuIdentifier: "lutty.camera.destinations",
                                key: ControlKey.camera(isMain ? .main : .deliver(active)),
                                action: { desk.deliver(active) }) {
            ForEach(DeskDestination.allCases) { destination in
                if destination == .share || destination == .importFiles { Divider() }
                Button { desk.deliver(destination) } label: {
                    Label(menuTitle(destination), systemImage: destination.symbol)
                }
            }
        }
        .fixedSize()
        .luttyDisabled(reason: undeliverable, title: active.title(count: max(1, desk.targetCount)))
        .background(DeskShareAnchor(desk: desk))
    }

    /// Copies the five-star pictures and goes on with all of them.
    @ViewBuilder private var styleButton: some View {
        if let progress = handover.progress {
            Button("Stop", action: handover.stop).buttonStyle(LuttyLinkButtonStyle())
                .accessibilityLabel("Stop Copying")
                .accessibilityIdentifier("lutty.camera.style.stop")
            let canOpen = progress.isWaiting && progress.done > 0
            solidButton(progress.title + (canOpen ? "  ↩" : ""), action: handover.openNow)
                .disabled(!canOpen)
                .optionTooltip(progress.title, detail: canOpen ? "Opens the pictures that are here already, without the rest."
                    : "The pictures open once all of them are here.", drawnKey: canOpen ? ControlKey.camera(.main) : nil)
        } else {
            solidButton(desk.styleTitle + "  ↩", action: desk.style)
                .optionTooltip(desk.styleTitle, detail: "Copies the pictures with five stars to this Mac, checks them, and opens them "
                    + "together with this look and crop.", drawnKey: ControlKey.camera(.main))
        }
    }

    private func solidButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(LuttyTheme.secondaryFont.weight(.semibold)).monospacedDigit().lineLimit(1).padding(.horizontal, 4)
        }
        .buttonStyle(LuttyButtonStyle(prominent: true))
        .fixedSize()
        .accessibilityLabel(title.replacingOccurrences(of: "  ↩", with: ""))
        .accessibilityIdentifier("lutty.camera.style")
    }

    private var undeliverable: String? {
        if desk.work.isRunning { return "Wait until this is done, or press Stop." }
        guard desk.targetCount == 0 else { return nil }
        return desk.screen == .shoot ? "Take a photo first." : "Choose a picture first."
    }

    private func menuTitle(_ destination: DeskDestination) -> String {
        let title = destination.title(count: desk.targetCount)
        if let key = destination.key { return "\(title)   \(key)" }
        return switch destination {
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
