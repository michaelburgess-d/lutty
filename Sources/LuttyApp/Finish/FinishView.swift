import AppKit
import LuttyCore
import LuttyDesignSystem
import LuttyUnify
import SwiftUI

/// Every five-star photo and video as it will be sent, the few choices for them below, and one button.
struct FinishView: View {
    @ObservedObject var finish: FinishScreen
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            FinishTopBar(finish: finish, isSent: finish.isSending || finish.outcome != nil)
            if finish.photos.isEmpty {
                empty.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Group {
                    if let large = finish.large { FinishLarge(finish: finish, large: large) } else { FinishPhotos(finish: finish) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                FinishLookRow(finish: finish)
                FinishBar(finish: finish, workspace: workspace)
                DeskHints(text: hints)
            }
        }
        .background(LuttyTheme.canvas.ignoresSafeArea())
        .foregroundStyle(LuttyTheme.primary)
        .overlay(alignment: .topTrailing) {
            // Below the bar, which holds the way out.
            ShortcutGuideFloat(model: workspace.shortcutGuide, place: .finish).padding(.top, 48)
                .environmentObject(workspace)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.finish")
    }

    @ViewBuilder private var empty: some View {
        if finish.isReading {
            DeskPanel(symbol: "star", title: "Reading your stars…", isWaiting: true, lines: ["Your five-star photos and videos appear here."])
        } else {
            DeskPanel(symbol: "star", title: "No five-star photos or videos yet",
                      lines: ["Press P on the ones you like in Cull, or give them five stars on the camera."],
                      actionTitle: "Open Cull", action: finish.goToPick, actionKey: ControlKey.finish(.main))
        }
    }

    private var hints: String {
        if let large = finish.large {
            return "← → move   ↩ \(large.photo == finish.shown.last ? "done" : "next")   E edit   X leave out   Space back to all"
        }
        // Return does nothing while photos are being exported, or when all are left out.
        let main = finish.solidButton == nil
            ? "" : "↩ \(finish.isDone ? "Show in Finder" : finish.exportTitle)   "
        return "Click or arrows select   ⌘A all   Space large   E edit   X leave out   A Auto   \(main)Esc back"
    }
}

// MARK: - Top bar

/// Pick › Look › Send, the photos worth a second look, and the way out.
private struct FinishTopBar: View {
    @ObservedObject var finish: FinishScreen
    let isSent: Bool

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Button("Pick", action: finish.goToPick)
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip("Pick", detail: "Go back and choose others. What you did here stays.")
                    .accessibilityIdentifier("lutty.finish.pick")
                separator
                step("Look", isNow: !isSent)
                separator
                step("Send", isNow: isSent)
            }
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Steps")
            Spacer(minLength: 8)
            check
            LuttyCloseButton(label: "Leave Style & Send", detail: "Go to the editor. Everything you chose is in the project.",
                             accessibilityIdentifier: "lutty.finish.leave", key: ControlKey.finish(.leave), action: finish.leave)
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(LuttyTheme.chrome)
    }

    private var separator: some View {
        Image(systemName: "chevron.right").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.muted).accessibilityHidden(true)
    }

    private func step(_ title: String, isNow: Bool) -> some View {
        Text(title)
            .font(isNow ? LuttyTheme.sectionFont : LuttyTheme.secondaryFont)
            .foregroundStyle(isNow ? LuttyTheme.primary : LuttyTheme.muted)
            .accessibilityAddTraits(isNow ? .isSelected : [])
    }

    @ViewBuilder private var check: some View {
        let count = finish.problems.count
        if finish.checking != nil {
            LuttyChip("Show All \(finish.photos.count)", icon: "square.grid.2x2", detail: "Back to all of them.", isSelected: true,
                      key: finish.backStep == .checking ? ControlKey.finish(.back) : nil, action: finish.toggleChecking)
                .fixedSize()
                .accessibilityIdentifier("lutty.finish.showAll")
        } else if count > 0 {
            LuttyChip("Check \(count)", icon: "exclamationmark.triangle",
                      detail: "Shows only the ones worth a second look: a cut face, lost highlights, a very dark picture or a missing file.",
                      action: finish.toggleChecking)
                .fixedSize()
                .accessibilityLabel("Check \(finish.noun.counted(count))")
                .accessibilityIdentifier("lutty.finish.check")
        }
    }
}

// MARK: - The photos

private struct FinishPhotos: View {
    @ObservedObject var finish: FinishScreen

    var body: some View {
        GeometryReader { geometry in
            let count = FinishGrid.columns(width: geometry.size.width - 28), places = finish.places
            let slides = finish.made.contains(.carousel) ? CarouselBatchPlan.maximumSlideCount : 0, hasReel = finish.made.contains(.reel)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FinishGrid.spacing), count: count),
                              spacing: FinishGrid.spacing) {
                        ForEach(finish.shown, id: \.self) { photo in
                            FinishTileView(photo: photo, isSelected: finish.selection.selected.contains(photo),
                                           tile: finish.tile(photo), place: places[photo].map { place in
                                               .init(number: place, isCover: place == 1 && slides > 0, isLeftOut: place > slides && !hasReel)
                                           }, finish: finish)
                                .id(photo)
                        }
                    }
                    .padding(14)
                    .background {
                        // A click between the photos applies choices to all of them again.
                        Color.clear.contentShape(Rectangle()).onTapGesture(perform: finish.clearSelection)
                    }
                }
                .onAppear {
                    finish.columns = count
                    if let current = finish.selection.current { scroll.scrollTo(current) }
                }
                .onChange(of: count) { finish.columns = count }
                .onChange(of: finish.selection.current) { _, photo in
                    if let photo { scroll.scrollTo(photo) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photos and videos")
        .accessibilityIdentifier("lutty.finish.photos")
    }
}

private struct FinishTileView: View {
    let photo: URL
    let isSelected: Bool
    @ObservedObject var tile: FinishTile
    let place: Place?
    /// Not observed: a tile redraws for its own photo only.
    let finish: FinishScreen

    /// Where it comes in the carousel and the Reel.
    struct Place {
        var number: Int
        var isCover: Bool
        /// After the last slide a carousel can have.
        var isLeftOut: Bool

        var title: String { isCover ? "\(number) · Cover" : "\(number)" }
        var spoken: String { isCover ? "first, the cover" : isLeftOut ? "number \(number), not in the carousel" : "number \(number)" }
    }

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: press) { picture }
            .buttonStyle(.plain)
            .luttyPressFocus(cornerRadius: LuttyTheme.cardCornerRadius)
            .onHover { hover.isHovered = $0 }
            .onAppear { finish.appeared(photo) }
            .onDisappear { finish.disappeared(photo) }
            .luttyContextMenu { menu }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenName)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { finish.click(photo) }
            .accessibilityAction(named: "Show Large") { finish.toggleLarge(photo) }
            .accessibilityAction(named: "Leave Out") { finish.remove(photo) }
            .accessibilityIdentifier("lutty.finish.photo.\(photo.lastPathComponent)")
    }

    private func press() {
        let event = NSApp.currentEvent
        if event?.type == .leftMouseUp || event?.type == .leftMouseDown, event?.clickCount == 2 {
            finish.toggleLarge(photo)
        } else {
            finish.click(photo, modifiers: event?.modifierFlags ?? [])
        }
    }

    private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
        return ZStack {
            shape.fill(isSelected ? LuttyTheme.elevated : hover.isHovered ? LuttyTheme.surface : LuttyTheme.panel)
            if let image = tile.image {
                Image(decorative: image, scale: 2).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                    .padding(8)
            } else {
                Image(systemName: tile.problem == nil ? "photo" : "questionmark.square.dashed")
                    .font(LuttyTheme.emptyStateGlyphFont).foregroundStyle(LuttyTheme.muted)
            }
        }
        .aspectRatio(4 / 3, contentMode: .fit)
        .overlay(alignment: .bottomLeading) {
            if let problem = tile.problem {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LuttyTheme.warning)
                    Text(problem.title).lineLimit(1)
                }
                .modifier(DeskOverPicture())
            }
        }
        .overlay(alignment: .topLeading) {
            if let place { Text(place.title).opacity(place.isLeftOut ? 0.5 : 1).modifier(DeskOverPicture()) }
        }
        .overlay(alignment: .bottomTrailing) {
            if let duration = tile.duration {
                HStack(spacing: 5) {
                    Image(systemName: "video.fill")
                    Text(Self.length(duration))
                }
                .modifier(DeskOverPicture())
            }
        }
        .overlay { if isSelected { shape.strokeBorder(LuttyTheme.accent, lineWidth: 2.5) } }
        .contentShape(Rectangle())
    }

    private var menu: NSMenu {
        let menu = LuttyNativeMenu.menu(title: photo.lastPathComponent)
        LuttyNativeMenu.addItem(to: menu, title: "Show Large", symbol: "arrow.up.left.and.arrow.down.right") { finish.toggleLarge(photo) }
        LuttyNativeMenu.addItem(to: menu, title: "Open in Editor", symbol: "slider.horizontal.3") { finish.openInEditor(photo) }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Leave Out", symbol: "star.slash", toolTip: "Clears the stars. The file stays in the project.") {
            finish.remove(photo)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Show in Finder", symbol: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([photo])
        }
        return menu
    }

    private var spokenName: String {
        [photo.lastPathComponent, tile.duration.map { "video, \(Self.length($0))" }, place?.spoken, tile.problem?.title]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private static func length(_ seconds: Double) -> String {
        let whole = max(1, seconds.rounded())
        return Duration.seconds(whole).formatted(.time(pattern: whole >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// One photo as it will be sent.
private struct FinishLarge: View {
    @ObservedObject var finish: FinishScreen
    let large: FinishScreen.Large

    var body: some View {
        ZStack {
            if let image = large.image {
                Image(decorative: image, scale: 2).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                    .accessibilityElement()
                    .accessibilityLabel(spoken)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("lutty.finish.large")
            } else {
                Image(systemName: "photo").font(LuttyTheme.emptyStateGlyphFont).foregroundStyle(LuttyTheme.muted).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { finish.toggleLarge() }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 8) {
                Text(large.photo.lastPathComponent).fontWeight(.semibold)
                if let place { Text(place).monospacedDigit() }
                if let problem { Label(problem.title, systemImage: "exclamationmark.triangle.fill") }
            }
            .modifier(DeskOverPicture())
            .accessibilityHidden(true)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 8) {
                LuttyIconButton(title: "Open in Editor", systemImage: "slider.horizontal.3", detail: "Every control for it.",
                                key: ControlKey.finish(.openInEditor), showsTitle: true) { finish.openInEditor() }
                    .accessibilityIdentifier("lutty.finish.edit")
                LuttyIconButton(title: "Leave Out", systemImage: "star.slash", detail: "Clears the stars.",
                                key: ControlKey.finish(.remove), showsTitle: true) { finish.remove() }
                    .accessibilityIdentifier("lutty.finish.remove")
                LuttyIconButton(title: "Show All", systemImage: "square.grid.2x2", detail: "Back to the grid.",
                                key: ControlKey.finish(.large), showsTitle: true) {
                    finish.toggleLarge()
                }
                .accessibilityIdentifier("lutty.finish.grid")
            }
            .padding(8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var problem: FinishProblem? { finish.problems[large.photo] }

    private var place: String? {
        let list = finish.shown
        return list.firstIndex(of: large.photo).map { "\($0 + 1) of \(list.count)" }
    }

    private var spoken: String {
        [large.photo.lastPathComponent, place, problem?.title].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - The choices

private struct FinishLookRow: View {
    @ObservedObject var finish: FinishScreen

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(finish.looks.all) { look in
                        DeskLookTile(look: look, isLast: look.id == finish.looks.lastID, isSelected: isSelected(look),
                                     photo: finish.lookPhoto, renderer: finish.lookTiles) { finish.choose(look) }
                            .id(look.id)
                    }
                }
                .padding(.horizontal, 14)
            }
            .scrollIndicators(.never)
            .frame(height: DeskLookTile.size.height + 20)
            .onChange(of: finish.choices.look) { _, look in
                if case .one(let id) = look { luttyWithAnimation(.easeOut(duration: 0.15)) { scroll.scrollTo(id) } }
            }
        }
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Looks")
        .accessibilityIdentifier("lutty.finish.looks")
    }

    private func isSelected(_ look: DeskLook) -> Bool {
        switch finish.choices.look {
        case .some(.none): look.cube == nil
        case .one(let id): look.id == id
        case .own, nil: false
        }
    }
}

/// What the choices apply to, Auto, the crop, and then where the photos go.
private struct FinishBar: View {
    @ObservedObject var finish: FinishScreen
    @ObservedObject var workspace: Workspace

    var body: some View {
        Group {
            // More than files needs its own row. It is always there then, so nothing moves with the width.
            if finish.isOrdered { rows } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        choices
                        Spacer(minLength: 16)
                        sending
                    }
                    rows
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
    }

    private var rows: some View {
        VStack(spacing: 6) {
            HStack(spacing: 14) {
                choices
                Spacer(minLength: 0)
            }
            HStack(spacing: 14) {
                Spacer(minLength: 0)
                sending
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var choices: some View {
        let selected = finish.selection.selected.count
        Group {
            if selected > 0 {
                LuttyChip(scope, icon: "xmark.circle.fill", detail: "Choices change only these. Click to change all of them again.",
                          isSelected: true, key: finish.backStep == .selection ? ControlKey.finish(.back) : nil,
                          action: finish.clearSelection)
                    .accessibilityLabel("\(scope). Select none")
            } else {
                Text(scope).font(LuttyTheme.secondaryFont.weight(.semibold)).foregroundStyle(LuttyTheme.secondary)
                    .optionTooltip(scope, detail: "A look, Auto or a crop changes all of them. Select some to change only those.")
            }
        }
        .monospacedDigit()
        .fixedSize()
        .accessibilityIdentifier("lutty.finish.scope")

        Toggle(isOn: Binding(get: { finish.choices.auto == true }, set: { _ in finish.toggleAuto() })) {
            Text(finish.choices.auto == nil ? "Auto on some" : "Auto").font(LuttyTheme.secondaryFont.weight(.medium))
        }
        .toggleStyle(LuttyToggleStyle())
        .fixedSize()
        .optionTooltip("Auto", detail: "Lutty measures each one and corrects its light and colour.", key: ControlKey.finish(.auto))
        .accessibilityLabel("Auto")
        .accessibilityValue(finish.choices.auto.map { $0 ? "On" : "Off" } ?? "On for some")
        .accessibilityIdentifier("lutty.finish.auto")

        LuttySegments(title: "Crop", selection: Binding(get: { finish.choices.crop }, set: { if let crop = $0 { finish.choose(crop) } }),
                      choices: FinishCrop.allCases.map { LuttyChoice(Optional($0), $0.title) }, showsTitle: true, detail: { $0?.detail ?? "" })
            .frame(width: 208)
            .accessibilityIdentifier("lutty.finish.crop")
    }

    private var scope: String {
        FinishWords.scope(selected: finish.selection.selected.count, shown: finish.shown.count, isChecking: finish.checking != nil,
                          noun: finish.noun)
    }

    // MARK: Sending

    @ViewBuilder private var sending: some View {
        if finish.large != nil {
            words
            let isLast = finish.large?.photo == finish.shown.last
            solid(isLast ? "Done" : "Next", detail: isLast ? "Back to all of them." : "The next one.", action: finish.mainAction)
                .accessibilityIdentifier("lutty.finish.next")
        } else if finish.isSending {
            progress
        } else {
            words
            button
        }
    }

    private var progress: some View {
        // Files alone say what every other export says. Several things say how far each of them is.
        let running = workspace.exportRunning
        let own = finish.sent?.makes == [.files] ? nil : finish.progress
        let title = own?.title ?? running?.title ?? "Exporting"
        return HStack(spacing: 10) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(title).font(LuttyTheme.secondaryFont.weight(.medium)).lineLimit(1)
                if own == nil, let detail = running?.detail {
                    Text(detail).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
                }
            }
            .monospacedDigit()
            ProgressView(value: min(1, max(0, own?.fraction ?? running?.clampedFraction ?? 0))).frame(width: 140).accessibilityLabel(title)
            Button("Stop", action: finish.stopSending).buttonStyle(LuttyButtonStyle())
                .optionTooltip("Stop", detail: "Stops what isn’t finished yet. Finished files stay.")
                .accessibilityLabel("Stop exporting")
                .accessibilityIdentifier("lutty.finish.stop")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.finish.progress")
    }

    /// What the last press did, or what is going on.
    @ViewBuilder private var words: some View {
        if finish.placing > 0 {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(finish.isExportWaiting ? "Exports once the crops are placed…" : "Placing the crops…")
            }
            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
        } else if let note = finish.note {
            Text(note).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary).lineLimit(2).frame(maxWidth: 380, alignment: .trailing)
        } else if finish.large == nil, let result = finish.outcome {
            outcome(result)
        }
    }

    private func outcome(_ result: FinishScreen.SentOutcome) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ExportRunStyle.icon(result.kind)).foregroundStyle(ExportRunStyle.tint(result.kind))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.title).font(LuttyTheme.secondaryFont.weight(.medium)).lineLimit(1)
                if result.kind != .done, !result.detail.isEmpty {
                    Text(result.detail).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).lineLimit(2)
                        .textSelection(.enabled).frame(width: 340, alignment: .leading)
                        .optionTooltip(result.title, detail: result.detail)
                }
            }
            if result.canRetry {
                Button("Retry", action: finish.retry).buttonStyle(LuttyButtonStyle())
                    .accessibilityIdentifier("lutty.finish.retry")
            }
            // The solid button shows them once everything is sent.
            if !result.shown.isEmpty, !finish.isDone {
                LuttyIconButton(title: "Show in Finder", systemImage: "folder", detail: "Selects what was exported.", showsTitle: true) {
                    finish.showInFinder()
                }
                .accessibilityIdentifier("lutty.finish.result.showInFinder")
            }
            share(result)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.finish.result")
    }

    /// A carousel, a Reel and the files go to different places, so each is shared by itself.
    @ViewBuilder private func share(_ result: FinishScreen.SentOutcome) -> some View {
        let parts = [("Files", result.files), ("Carousel", result.slides), ("Reel", result.reel.map { [$0] } ?? [])].filter { !$0.1.isEmpty }
        if parts.count > 1 {
            Menu("Share") {
                ForEach(parts, id: \.0) { part in Button("\(part.0)…") { ShareButton.present(urls: part.1) } }
            }
            .menuStyle(.button)
            .buttonStyle(LuttyButtonStyle())
            .fixedSize()
            .optionTooltip("Share", detail: "Send the files, the carousel or the Reel with AirDrop, Messages, Mail or another service.")
            .accessibilityIdentifier("lutty.finish.share")
        } else if let part = parts.first {
            ShareButton(urls: part.1)
        }
    }

    // MARK: What to make

    private var button: some View {
        let count = finish.sendable.count, title = finish.exportTitle, made = finish.made
        return HStack(spacing: 10) {
            if finish.showsMakes {
                HStack(spacing: 6) { ForEach(FinishMake.allCases) { toggle($0, isOn: made.contains($0), count: count) } }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("What to make")
            }
            if made.contains(.files) {
                options(finish.destination.title, "to \(folder.map { $0.pathComponents.suffix(2).joined(separator: "/") } ?? "Exports")",
                        name: "Where to", detail: finish.destination.detail + (folder.map { " Saved in \($0.path)." } ?? ""),
                        id: "lutty.finish.destination") {
                    ForEach(FinishDestination.allCases) { destination in
                        choice(destination.title, finish.destination == destination) { finish.choose(destination) }
                    }
                }
            }
            if made.contains(.carousel) {
                let limit = CarouselBatchPlan.maximumSlideCount
                options("Carousel \(finish.slideFrame.rawValue)", count > limit ? "First \(limit) of \(count)" : "\(count) slides",
                        name: "Carousel options", detail: "The shape of every slide. Your own crops stay as they are.",
                        id: "lutty.finish.carousel.options") {
                    ForEach(FinishScreen.slideFrames) { frame in choice(frame.rawValue, finish.slideFrame == frame) { finish.choose(frame) } }
                }
            }
            if made.contains(.reel) {
                options("\(finish.reelStyle.title) \(finish.reelShape.ratioTitle)",
                        finish.reelSeconds.map { "about \(Int($0.rounded())) s" }
                            ?? (finish.isReelUnreadable ? "Shots can’t be read" : "Measuring the shots…"),
                        name: "Reel options", detail: "How the Reel moves, and its shape.", id: "lutty.finish.reel.options") {
                    ForEach(UnifyStyle.starterTemplates) { reelStyle($0) }
                    Menu("More Styles") {
                        ForEach(UnifyStyle.gridTemplates.filter { !UnifyStyle.starterTemplates.contains($0) }) { reelStyle($0) }
                    }
                    Divider()
                    ForEach(FinishScreen.reelShapes) { shape in choice(shape.ratioTitle, finish.reelShape == shape) { finish.choose(shape) } }
                    Divider()
                    Button("Open Reel in Compose", action: finish.openReelInCompose)
                }
            }

            if finish.isDone {
                if made.contains(.reel) {
                    LuttyIconButton(title: "Open Reel in Compose", systemImage: "film.stack", detail: "Change its shots, titles and sound.",
                                    key: ControlKey.finish(.openReel), showsTitle: true, action: finish.openReelInCompose)
                        .accessibilityIdentifier("lutty.finish.openReel")
                }
                solid("Show in Finder", detail: "Selects what was exported.", action: finish.showInFinder)
                    .accessibilityIdentifier("lutty.finish.showInFinder")
            } else {
                solid(title, detail: (made == [.files] ? finish.destination.detail + " " : "") + "Nothing is ever overwritten.") { finish.export() }
                    .luttyDisabled(reason: count == 0 ? "None of these files can be read." : nil, title: title)
                    .accessibilityLabel("Export \(FinishWords.things(made, count: count, noun: FinishScreen.noun(of: finish.sendable)))")
                    .accessibilityIdentifier("lutty.finish.export")
            }
        }
    }

    private func toggle(_ make: FinishMake, isOn: Bool, count: Int) -> some View {
        let spoken = switch make {
        case .files: "Make files"
        case .carousel: "Make a carousel"
        case .reel: "Make a Reel"
        }
        return LuttyChip(make.title, icon: isOn ? "checkmark.circle.fill" : "circle", detail: make.detail, isSelected: isOn,
                         key: ControlKey.finish(.make(make))) { finish.toggle(make) }
            .luttyDisabled(reason: count < make.minimum ? finish.needs(make) : nil, title: make.title)
            .fixedSize()
            .accessibilityLabel(spoken)
            .accessibilityValue(isOn ? "On" : "Off")
            .accessibilityIdentifier("lutty.finish.make.\(make.rawValue)")
    }

    private func choice(_ title: String, _ isOn: Bool, choose: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { _ in choose() }))
    }

    private func reelStyle(_ style: UnifyStyle) -> some View {
        choice(style.title, finish.reelStyle == style) { finish.choose(style) }
    }

    /// The settings of one thing that is made: what is chosen, and what that comes to.
    private func options(_ title: String, _ detail: String, name: String, detail help: String, id: String,
                         @ViewBuilder items: () -> some View) -> some View {
        Menu {
            items()
            common
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(title).font(LuttyTheme.secondaryFont.weight(.medium))
                    Text(detail).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).monospacedDigit()
                }
                Image(systemName: "chevron.down").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
            }
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .optionTooltip(name, detail: help)
        .accessibilityLabel(name)
        .accessibilityValue("\(title), \(detail)")
        .accessibilityIdentifier(id)
    }

    /// The one solid button, which Return presses.
    private func solid(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title + "  ↩").font(LuttyTheme.secondaryFont.weight(.semibold)).monospacedDigit().fixedSize()
        }
        .buttonStyle(LuttyButtonStyle(prominent: true))
        .optionTooltip(title, detail: detail, drawnKey: ControlKey.finish(.main))
        .accessibilityLabel(title)
    }

    private var folder: URL? { finish.photos.first.map(workspace.finishFolder) }

    @ViewBuilder private var common: some View {
        Divider()
        let selected = finish.sendableSelection.count
        if finish.isDone { Button("Export All Again") { finish.export() } }
        if selected > 0 {
            Button("Export Only the \(selected) Selected") { finish.export(selectedOnly: true) }
        }
        Button("More in Export…", action: finish.goToExport)
        Divider()
        Button("Choose Folder…", action: workspace.chooseExportFolder)
        if workspace.exportDirectory != nil {
            Button("Use the Project’s Exports Folder") { workspace.setProjectExportDestination(.projectExportsFolder) }
        }
    }
}

private extension UnifyCanvas {
    var ratioTitle: String {
        switch self {
        case .portrait1080: "9:16"
        case .portrait4x5: "4:5"
        case .square1080: "1:1"
        case .landscape1080, .landscape4K: "16:9"
        }
    }
}
