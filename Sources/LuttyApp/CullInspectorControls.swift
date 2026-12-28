import LuttyCore
import SwiftUI

/// Cull mode's inspector section: the three piles, the way on to the finishing screen, and quieter help with bursts and
/// bad pictures. Marks are made on the picture (`CullOverlayView`) and with the keys.
struct CullInspectorControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var cull: CullController

    var body: some View {
        let _ = workspace.workflow.markRevision
        let summary = cull.summary
        piles(summary)
        progress(summary)
        styleButton(summary)
        if workspace.multiPreviewEffective { multiPreviewNotice }
        if workspace.cullingFullSize, workspace.batchSelection.count > 1 {
            LuttyRowNote("P, X and U mark the picture on screen, not the \(workspace.batchSelection.count) selected. "
                + "To mark those, use Five Stars or Reject in the Media Tray.")
        }
        suggestTen(summary)
        bestOfBursts
        CullRawProofControl(workspace: workspace)
        rejectBad
        LuttyDisclosure("Options", id: "media.cull.options", level: .group) { options }
        TutorialStartLink(guide: .dayOutToPost, workspace: workspace)
    }

    // MARK: Piles

    private func piles(_ summary: CullSummary) -> some View {
        HStack(alignment: .top, spacing: 6) {
            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                pile(.picks, count: summary.picks, detail: "The pictures with five stars.", action: .cullPicks)
                pile(.unreviewed, count: summary.review,
                     detail: "What still needs a decision. A burst counts once, and is done when one of its pictures has five stars.",
                     action: .cullReview)
                pile(.all, count: summary.total, detail: "Every picture, whatever you decided.", action: .cullAll)
                // One of the quiet lists is open, so it says so beside the piles.
                if cull.filter.pile == nil {
                    LuttyChip(cull.filter.title, detail: "Press to go back to To Review.", isSelected: true) { cull.filter = .unreviewed }
                }
            }
            Spacer(minLength: 0)
            quietMenu(summary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cull piles")
        .accessibilityValue(cull.filter == .picks ? "Five stars" : cull.filter.title)
    }

    private func pile(_ filter: CullFilter, count: Int, detail: String, action: ShortcutAction) -> some View {
        LuttyChip("\(filter.title)  \(count)", isSelected: cull.filter == filter) { cull.filter = filter }
            .accessibilityLabel(filter == .picks ? "Five stars" : filter.title)
            .accessibilityValue(count == 1 ? "1 picture" : "\(count) pictures")
            .optionTooltip(filter == .picks ? "Five Stars" : filter.title, detail: detail, action: action)
            .accessibilityIdentifier("lutty.cull.pile.\(filter.rawValue)")
    }

    private func quietMenu(_ summary: CullSummary) -> some View {
        let picks = summary.picks
        let marksLoaded = workspace.libraryMarksLoaded
        return LuttyIconMenu(title: "More", systemImage: "ellipsis.circle", detail: "Other lists, and other things to do with them.") {
            Section("Show") {
                list(.rejects, count: summary.rejects)
                list(.best, count: summary.bestCount)
                list(.issues, count: summary.issuesCount)
            }
            Section("Five Stars") {
                Button(picks == 0 ? "Select for Batch" : "Select \(picks) for Batch", action: workspace.selectPicksForBatch)
                Button(picks == 0 ? "Export…" : "Export \(picks)…", action: workspace.exportPicks)
            }
            .disabled(picks == 0)
            Section("Reject Pictures Without a Mark") {
                reject("Blurred", [.blurry], marksLoaded: marksLoaded)
                reject("Screenshots and Documents", [.utility], marksLoaded: marksLoaded)
                reject("Eyes Closed", [.eyesClosed], marksLoaded: marksLoaded)
                reject("Too Bright or Too Dark", [.overexposed, .underexposed], marksLoaded: marksLoaded)
            }
            Section {
                if cull.progress.running {
                    Button("Stop Checking") { cull.cancelAnalysis() }
                } else {
                    Button("Check Pictures Again") { cull.startAnalysis(retryFailed: true) }
                        .disabled(workspace.pictures.isEmpty)
                }
            }
        }
        .accessibilityIdentifier("lutty.cull.more")
    }

    private func list(_ filter: CullFilter, count: Int) -> some View {
        Toggle("\(filter.title) (\(count))", isOn: Binding(
            get: { cull.filter == filter },
            set: { cull.filter = $0 ? filter : .unreviewed }
        ))
        .disabled(count == 0 && cull.filter != filter)
    }

    private func reject(_ title: String, _ issues: Set<CullIssue>, marksLoaded: Bool) -> some View {
        let count = cull.rejectFlaggedCount(issues: issues)
        return Button("\(title) (\(count))") { workspace.cullRejectFlagged(issues, label: "Reject \(title)") }
            .disabled(!marksLoaded || count == 0)
    }

    // MARK: Progress

    @ViewBuilder private func progress(_ summary: CullSummary) -> some View {
        let failed = summary.failedURLs
        if let line = cull.statusLine {
            VStack(alignment: .leading, spacing: 4) {
                Text(line)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                ProgressView(value: Double(cull.progress.completed), total: Double(max(1, cull.progress.total)))
                    .controlSize(.small)
                    .accessibilityLabel("Checking pictures")
            }
            .optionTooltip("Checking Pictures",
                           detail: "Finds bursts, the best of each, and pictures that are blurred or badly exposed. You can sort pictures meanwhile.")
        } else if !workspace.libraryMarksLoaded {
            Text("Loading marks…").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
        } else if summary.review == 0, summary.total > 0 {
            Text("Nothing left to review.").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
        }
        if !failed.isEmpty, cull.statusLine == nil {
            Label("\(failed.count) \(failed.count == 1 ? "picture" : "pictures") couldn’t be checked", systemImage: "exclamationmark.triangle")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.warning)
                .optionTooltip("Couldn’t Check",
                               detail: failed.prefix(8).map(\.itemName).joined(separator: "\n") + (failed.count > 8 ? "\n…" : ""))
        }
    }

    // MARK: Style

    private func styleButton(_ summary: CullSummary) -> some View {
        let picks = summary.picks
        let noun = workspace.pickedMedia.allSatisfy(GradeEngine.isStill) ? "Photo" : "File"
        let title = picks == 0 ? "Style Photos" : "Style \(picks) \(noun)\(picks == 1 ? "" : "s")"
        return Button(title, action: workspace.styleCullPicks)
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .luttyDisabled(reason: picks == 0 ? "Give a photo five stars first." : nil)
            .optionTooltip(title, detail: "Gives your five-star pictures a look and a crop, and sends them.",
                           action: .styleAndSend)
            .accessibilityIdentifier("lutty.cull.style")
            .tutorialTarget(.cullSelectPicks)
    }

    // MARK: Bursts and bad pictures

    private func suggestTen(_ summary: CullSummary) -> some View {
        let reason: String? = if !workspace.libraryMarksLoaded {
            "Loading marks…"
        } else if cull.progress.running {
            "Still checking pictures."
        } else if summary.pickedPhotos >= CullActions.defaultSuggestCount {
            "You already have \(summary.pickedPhotos == CullActions.defaultSuggestCount ? "ten" : "\(summary.pickedPhotos)") five-star photos."
        } else if !summary.hasSuggestiblePhotos {
            summary.photoCount == 0
                ? "No photos to choose from."
                : (summary.pickedPhotos == 0 ? "No good photos to choose from." : "No other good photos to choose from.")
        } else {
            nil
        }
        return LuttyIconButton(
            title: "Suggest Ten Photos",
            systemImage: "sparkles",
            detail: reason ?? "Gives up to ten varied, sharp photos five stars, keeping any you already starred. ⌘Z undoes it.",
            showsTitle: true,
            action: workspace.cullSuggestPhotos
        )
        .luttyDisabled(reason: reason)
        .accessibilityIdentifier("lutty.cull.suggestTen")
    }

    private var bestOfBursts: some View {
        let count = cull.summary.bestToMark
        let reason: String? = if !workspace.libraryMarksLoaded {
            "Loading marks…"
        } else if count > 0 {
            nil
        } else if cull.progress.running {
            "Still checking pictures."
        } else {
            cull.groups.isEmpty ? "No bursts found." : "Every burst is settled already."
        }
        return LuttyIconButton(title: "Five Stars for the Best of Each Burst" + (count > 0 ? " (\(count))" : ""),
                               systemImage: "star",
                               detail: reason ?? "The other pictures of a burst are not asked about again, and not rejected. ⌘Z undoes it.",
                               showsTitle: true, action: workspace.cullAutoPick)
            .luttyDisabled(reason: reason)
            .accessibilityIdentifier("lutty.cull.bestOfBursts")
    }

    private var rejectBad: some View {
        let count = cull.summary.badToReject
        let reason: String? = if !workspace.libraryMarksLoaded {
            "Loading marks…"
        } else if count > 0 {
            nil
        } else if cull.progress.running {
            "Still checking pictures."
        } else {
            "No blurred pictures or screenshots without a mark."
        }
        return LuttyIconButton(title: "Reject Blurred and Screenshots" + (count > 0 ? " (\(count))" : ""), systemImage: "xmark",
                               detail: reason ?? "Pictures you already decided on keep their mark. ⌘Z undoes it.", showsTitle: true) {
            workspace.cullRejectFlagged(CullActions.defaultRejectIssues, label: "Reject Blurred and Screenshots")
        }
        .luttyDisabled(reason: reason)
        .accessibilityIdentifier("lutty.cull.rejectBad")
    }

    // MARK: Options

    @ViewBuilder private var options: some View {
        LuttyPicker("Burst Grouping", selection: $cull.sensitivity,
                    choices: CullSensitivity.allCases.map { .init($0, $0.rawValue.capitalized) })
            .optionTooltip("Burst Grouping", detail: "How alike pictures must be to count as one burst.")
        Toggle("Group Bursts", isOn: $cull.stacksEnabled)
            .accessibilityLabel("Group bursts")
            .optionTooltip("Group Bursts", detail: "In To Review, show a burst as its best picture until you open it.",
                           action: .toggleGroupStacks)
        Toggle("Move On After P and X", isOn: $cull.autoAdvance)
            .accessibilityLabel("Move on after marking")
            .optionTooltip("Move On After P and X", detail: "Show the next picture that needs a decision.")
        Toggle("Show Eye Loupe", isOn: $cull.showFaceLoupe)
            .accessibilityLabel("Face and eye loupe")
            .optionTooltip("Eye Loupe", detail: "Inspect faces at 100% to check eye focus and blinks. It also opens "
                           + "on its own when eyes look closed or a face looks soft.", action: .toggleFaceLoupe)
        Toggle("Show What Is Wrong", isOn: $cull.showOverlay)
            .accessibilityLabel("Show what is wrong with a picture")
            .optionTooltip("Show What Is Wrong", detail: "A small label on the picture when it is blurred, badly exposed or "
                           + "someone’s eyes are closed. It never changes what exports.", action: .toggleCullOverlay)
        if !CullScoring.isAestheticsAvailable {
            LuttyRowNote("macOS 15 or later finds more screenshots and judges looks as well as sharpness.")
        }
    }

    private var multiPreviewNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Text("Eye Loupe and Compare Best require Single preview.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LuttyIconButton(
                title: "Switch to Single",
                systemImage: "rectangle",
                detail: "Switch from Multi to Single preview so the Cull overlay, Eye Loupe, and Compare Best appear.",
                showsTitle: true
            ) {
                workspace.setPreviewArrangement(.single)
            }
            .accessibilityIdentifier("lutty.cull.switchToSingle")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.cull.multiPreviewNotice")
    }
}
