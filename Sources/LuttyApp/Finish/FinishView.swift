import AppKit
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Every five-star photo as it will be sent, the few choices for them below, and one button.
struct FinishView: View {
    @ObservedObject var finish: FinishScreen
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            FinishTopBar(finish: finish, isSent: finish.isSending || finish.result != nil)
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
            DeskPanel(symbol: "star", title: "Reading your stars…", isWaiting: true, lines: ["Your five-star photos appear here."])
        } else {
            DeskPanel(symbol: "star", title: "No five-star photos yet",
                      lines: ["Press P on the photos you like in Cull, or give them five stars on the camera."] + videoNote,
                      actionTitle: "Open Cull", action: finish.goToPick, actionKey: ControlKey.finish(.main))
        }
    }

    private var videoNote: [String] {
        finish.videoCount > 0 ? ["Five-star videos are sent from the Export tab."] : []
    }

    private var hints: String {
        if let large = finish.large {
            return "← → move   ↩ \(large.photo == finish.shown.last ? "done" : "next")   E edit   X leave out   Space back to all"
        }
        // Return does nothing while photos are being exported, or when all are left out.
        let main = finish.solidButton == nil
            ? "" : "↩ \(finish.isDone ? "Show in Finder" : FinishWords.export(finish.sendable.count))   "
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
                    .optionTooltip("Pick", detail: "Go back and choose other photos. What you did here stays.")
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
            if finish.videoCount > 0, !finish.photos.isEmpty {
                Text(finish.videoCount == 1 ? "1 video is sent from Export" : "\(finish.videoCount) videos are sent from Export")
                    .font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.muted).lineLimit(1)
            }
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
            LuttyChip("Show All \(finish.photos.count)", icon: "square.grid.2x2", detail: "Back to every photo.", isSelected: true,
                      key: finish.backStep == .checking ? ControlKey.finish(.back) : nil, action: finish.toggleChecking)
                .fixedSize()
                .accessibilityIdentifier("lutty.finish.showAll")
        } else if count > 0 {
            LuttyChip("Check \(count)", icon: "exclamationmark.triangle",
                      detail: "Shows only the photos worth a second look: a cut face, lost highlights, a very dark photo or a missing file.",
                      action: finish.toggleChecking)
                .fixedSize()
                .accessibilityLabel(count == 1 ? "Check 1 photo" : "Check \(count) photos")
                .accessibilityIdentifier("lutty.finish.check")
        }
    }
}

// MARK: - The photos

private struct FinishPhotos: View {
    @ObservedObject var finish: FinishScreen

    var body: some View {
        GeometryReader { geometry in
            let count = FinishGrid.columns(width: geometry.size.width - 28)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FinishGrid.spacing), count: count),
                              spacing: FinishGrid.spacing) {
                        ForEach(finish.shown, id: \.self) { photo in
                            FinishTileView(photo: photo, isSelected: finish.selection.selected.contains(photo),
                                           tile: finish.tile(photo), finish: finish)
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
        .accessibilityLabel("Photos")
        .accessibilityIdentifier("lutty.finish.photos")
    }
}

private struct FinishTileView: View {
    let photo: URL
    let isSelected: Bool
    @ObservedObject var tile: FinishTile
    /// Not observed: a tile redraws for its own photo only.
    let finish: FinishScreen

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
        .overlay { if isSelected { shape.strokeBorder(LuttyTheme.accent, lineWidth: 2.5) } }
        .contentShape(Rectangle())
    }

    private var menu: NSMenu {
        let menu = LuttyNativeMenu.menu(title: photo.lastPathComponent)
        LuttyNativeMenu.addItem(to: menu, title: "Show Large", symbol: "arrow.up.left.and.arrow.down.right") { finish.toggleLarge(photo) }
        LuttyNativeMenu.addItem(to: menu, title: "Open in Editor", symbol: "slider.horizontal.3") { finish.openInEditor(photo) }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Leave Out", symbol: "star.slash", toolTip: "Clears the stars. The photo stays in the project.") {
            finish.remove(photo)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Show in Finder", symbol: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([photo])
        }
        return menu
    }

    private var spokenName: String {
        [photo.lastPathComponent, tile.problem?.title].compactMap { $0 }.joined(separator: ", ")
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
                LuttyIconButton(title: "Open in Editor", systemImage: "slider.horizontal.3", detail: "Every control for this photo.",
                                key: ControlKey.finish(.openInEditor), showsTitle: true) { finish.openInEditor() }
                    .accessibilityIdentifier("lutty.finish.edit")
                LuttyIconButton(title: "Leave Out", systemImage: "star.slash", detail: "Clears the stars.",
                                key: ControlKey.finish(.remove), showsTitle: true) { finish.remove() }
                    .accessibilityIdentifier("lutty.finish.remove")
                LuttyIconButton(title: "All Photos", systemImage: "square.grid.2x2", detail: "Back to the grid.",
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
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                choices
                Spacer(minLength: 16)
                sending
            }
            VStack(spacing: 4) {
                HStack(spacing: 14) {
                    choices
                    Spacer(minLength: 0)
                }
                HStack(spacing: 14) {
                    Spacer(minLength: 0)
                    sending
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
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
        .optionTooltip("Auto", detail: "Lutty measures each photo and corrects its light and colour.", key: ControlKey.finish(.auto))
        .accessibilityLabel("Auto")
        .accessibilityValue(finish.choices.auto.map { $0 ? "On" : "Off" } ?? "On for some")
        .accessibilityIdentifier("lutty.finish.auto")

        LuttySegments(title: "Crop", selection: Binding(get: { finish.choices.crop }, set: { if let crop = $0 { finish.choose(crop) } }),
                      choices: FinishCrop.allCases.map { LuttyChoice(Optional($0), $0.title) }, showsTitle: true, detail: { $0?.detail ?? "" })
            .frame(width: 208)
            .accessibilityIdentifier("lutty.finish.crop")
    }

    private var scope: String {
        FinishWords.scope(selected: finish.selection.selected.count, shown: finish.shown.count, isChecking: finish.checking != nil)
    }

    // MARK: Sending

    @ViewBuilder private var sending: some View {
        if finish.large != nil {
            words
            let isLast = finish.large?.photo == finish.shown.last
            solid(isLast ? "Done" : "Next", detail: isLast ? "Back to all photos." : "The next photo.", action: finish.mainAction)
                .accessibilityIdentifier("lutty.finish.next")
        } else if let running = finish.isSending ? workspace.exportRunning : nil {
            progress(running)
        } else {
            words
            button
        }
    }

    private func progress(_ running: PrimaryActionHeader.Running) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(running.title).font(LuttyTheme.secondaryFont.weight(.medium)).lineLimit(1)
                if let detail = running.detail {
                    Text(detail).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
                }
            }
            .monospacedDigit()
            ProgressView(value: running.clampedFraction).frame(width: 140).accessibilityLabel(running.title)
            if let cancel = running.cancel {
                Button("Stop", action: cancel).buttonStyle(LuttyButtonStyle())
                    .optionTooltip("Stop", detail: running.cancelDetail)
                    .accessibilityLabel(running.cancelTitle)
                    .accessibilityIdentifier("lutty.finish.stop")
            }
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
        } else if finish.large == nil, let result = finish.result {
            outcome(result)
        }
    }

    private func outcome(_ result: ExportRunResult) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ExportRunStyle.icon(result.report.outcome)).foregroundStyle(ExportRunStyle.tint(result.report.outcome))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.report.title).font(LuttyTheme.secondaryFont.weight(.medium)).lineLimit(1)
                if result.report.outcome != .done, !result.report.detail.isEmpty {
                    Text(result.report.detail).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).lineLimit(2)
                        .textSelection(.enabled).frame(width: 340, alignment: .leading)
                        .optionTooltip(result.report.title, detail: result.report.detail)
                }
            }
            if result.canRetry {
                Button("Retry") { workspace.retryExportRun(result) }.buttonStyle(LuttyButtonStyle())
                    .accessibilityIdentifier("lutty.finish.retry")
            }
            // The solid button shows them once everything is sent.
            if !result.outputs.isEmpty, !finish.isDone {
                LuttyIconButton(title: "Show in Finder", systemImage: "folder", detail: "Selects the exported photos.", showsTitle: true) {
                    finish.showInFinder()
                }
                .accessibilityIdentifier("lutty.finish.result.showInFinder")
            }
            if !result.outputs.isEmpty { ShareButton(urls: result.outputs) }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.finish.result")
    }

    private var button: some View {
        let count = finish.sendable.count
        return HStack(spacing: 10) {
            Menu { destinations } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(finish.destination.title).font(LuttyTheme.secondaryFont.weight(.medium))
                        Text("to \(folder.map { $0.pathComponents.suffix(2).joined(separator: "/") } ?? "Exports")").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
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
            .optionTooltip("Where to", detail: finish.destination.detail + (folder.map { " Saved in \($0.path)." } ?? ""))
            .accessibilityLabel("Where to")
            .accessibilityValue("\(finish.destination.title), \(folder?.lastPathComponent ?? "Exports")")
            .accessibilityIdentifier("lutty.finish.destination")

            if finish.isDone {
                solid("Show in Finder", detail: "Selects the exported photos.", action: finish.showInFinder)
                    .accessibilityIdentifier("lutty.finish.showInFinder")
            } else {
                solid(FinishWords.export(count), detail: finish.destination.detail + " Nothing is ever overwritten.") { finish.export() }
                    .luttyDisabled(reason: count == 0 ? "None of these files can be read." : nil, title: FinishWords.export(count))
                    .accessibilityIdentifier("lutty.finish.export")
            }
        }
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

    @ViewBuilder private var destinations: some View {
        ForEach(FinishDestination.allCases) { destination in
            Toggle(destination.title, isOn: Binding(get: { finish.destination == destination }, set: { _ in finish.choose(destination) }))
        }
        Divider()
        let selected = finish.selection.selected.count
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
