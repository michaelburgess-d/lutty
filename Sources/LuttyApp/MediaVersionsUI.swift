import LuttyCore
import SwiftUI

/// Compact relation pill drawn on expanded non-keeper version stack tiles (e.g. `Duplicate`, `Trim 0:08–0:45`).
struct MediaVersionMemberPill: View {
    let member: MediaVersions.Member

    private var pillText: String {
        switch member.relation {
        case .duplicate: "Duplicate"
        case .duplicateCandidate: "Duplicate?"
        case .trim, .trimCandidate: MediaVersions.memberBadgeText(member)
        }
    }

    var body: some View {
        let color: Color = member.isConfirmedDuplicate || member.relation == .duplicateCandidate
            ? LuttyTheme.warning
            : LuttyTheme.accent
        Text(pillText)
            .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(color.opacity(0.85), in: Capsule())
            .accessibilityLabel(accessibleDescription)
    }

    private var accessibleDescription: String {
        switch member.relation {
        case .duplicate: "Confirmed duplicate"
        case .duplicateCandidate: "Possible duplicate"
        case .trim:
            if let range = member.range, range.isValid {
                "Confirmed trim, \(MediaVersions.formatTimeRange(range))"
            } else {
                "Confirmed trim"
            }
        case .trimCandidate: "Possible trim"
        }
    }
}

/// Right-click context menu items for any tile belonging to a clip-version stack.
struct MediaVersionsMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var versions: MediaVersionsController
    let url: URL

    var body: some View {
        if let stack = versions.stack(for: url) {
            let member = versions.member(for: url)
            let isKeeper = versions.isKeeper(url)
            let hasDuplicates = stack.members.contains { MediaVersions.isFlaggedDuplicate($0, in: stack) }
            let confirmedTrims = versions.confirmedTrimMembers(in: stack)

            Divider()
            Button("Pick Keeper", systemImage: "film.stack") {
                workspace.pickVersionKeeper(for: url)
            }
            .disabled(!workspace.libraryMarksLoaded || workspace.workflow.mark(for: stack.keeperURL) == .pick)

            if hasDuplicates {
                Button("Reject Duplicates in Stack", systemImage: "xmark.circle") {
                    workspace.rejectVersionDuplicates(inStackOf: url)
                }
                .disabled(!workspace.libraryMarksLoaded)
            }

            Button("Reject Other Versions", systemImage: "minus.circle") {
                workspace.rejectOtherVersions(keeping: url)
            }
            .disabled(!workspace.libraryMarksLoaded)

            if let member, member.isConfirmedTrim, member.range?.isValid == true {
                Button("Add Trim Moment to Keeper", systemImage: "bookmark.fill") {
                    workspace.addTrimMoment(for: url)
                }
            } else if isKeeper, !confirmedTrims.isEmpty {
                Button(
                    confirmedTrims.count == 1 ? "Add Trim Moment to Keeper" : "Add \(confirmedTrims.count) Trim Moments to Keeper",
                    systemImage: "bookmark.fill"
                ) {
                    workspace.addConfirmedTrimMoments(inStackOf: url)
                }
            }
        }
    }
}

/// Compact inline controls for clip-version stacking and Reject Flagged inside existing Media and Batch sections.
struct MediaVersionsBar: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var versions: MediaVersionsController
    @ObservedObject private var cull: CullController
    /// When true, omits the Stacks toggle (e.g. in Cull mode where burst stacks take precedence).
    var hideStacksToggle = false

    init(workspace: Workspace, versions: MediaVersionsController, hideStacksToggle: Bool = false) {
        self.workspace = workspace
        self.versions = versions
        _cull = ObservedObject(wrappedValue: workspace.cull)
        self.hideStacksToggle = hideStacksToggle
    }

    var body: some View {
        let dupCount = versions.unmarkedFlaggedCount(.duplicates)
        let shortCount = versions.unmarkedFlaggedCount(.tooShort)
        let accidentalCount = versions.unmarkedFlaggedCount(.accidental)
        let allCount = versions.unmarkedFlaggedCount(.all)
        let hasStacks = !versions.stacks.isEmpty
        // Reference observed Cull & Workflow properties so counts refresh live as analyses or marks change.
        let _ = (cull.analyses.count, workspace.workflow.markRevision)

        if hasStacks || allCount > 0 || versions.confirming {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if hasStacks && !hideStacksToggle {
                        LuttyChip(
                            "Stacks",
                            icon: "film.stack",
                            detail: "Stack duplicates and trimmed copies of the same recording under their keeper.",
                            isSelected: versions.stacksEnabled
                        ) {
                            versions.stacksEnabled.toggle()
                        }
                        .accessibilityLabel("Version stacks")
                        .accessibilityValue(versions.stacksEnabled ? "On" : "Off")
                    }

                    LuttyTitleMenu(
                        allCount > 0 ? "Reject Flagged (\(allCount))" : "Reject Flagged",
                        systemImage: "xmark.circle",
                        detail: "Marks unmarked duplicates, sub-second clips, or accidental shots as Reject in one undoable step.",
                        accessibilityLabel: "Reject flagged media"
                    ) {
                        Button("Duplicates (\(dupCount))") {
                            workspace.rejectVersionFlagged(.duplicates)
                        }
                        .disabled(dupCount == 0 || !workspace.libraryMarksLoaded)

                        Button("Too Short (\(shortCount))") {
                            workspace.rejectVersionFlagged(.tooShort)
                        }
                        .disabled(shortCount == 0 || !workspace.libraryMarksLoaded)

                        Button("Accidental (\(accidentalCount))") {
                            workspace.rejectVersionFlagged(.accidental)
                        }
                        .disabled(accidentalCount == 0 || !workspace.libraryMarksLoaded)

                        Divider()

                        Button("All Flagged (\(allCount))") {
                            workspace.rejectVersionFlagged(.all)
                        }
                        .disabled(allCount == 0 || !workspace.libraryMarksLoaded)
                    }
                    .fixedSize()
                    .disabled(allCount == 0 || !workspace.libraryMarksLoaded)

                    Spacer(minLength: 0)
                }

                if versions.confirming {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Confirming versions… \(versions.confirmedCount) of \(versions.totalToConfirm)")
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .font(LuttyTheme.secondaryFont)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Compact disclosure-header accessory for clip-version stacking and Reject Flagged inside the Media Folder section.
struct MediaVersionsAccessory: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var versions: MediaVersionsController
    @ObservedObject private var cull: CullController
    var hideStacksToggle = false

    init(workspace: Workspace, versions: MediaVersionsController, hideStacksToggle: Bool = false) {
        self.workspace = workspace
        self.versions = versions
        _cull = ObservedObject(wrappedValue: workspace.cull)
        self.hideStacksToggle = hideStacksToggle
    }

    var body: some View {
        let dupCount = versions.unmarkedFlaggedCount(.duplicates)
        let shortCount = versions.unmarkedFlaggedCount(.tooShort)
        let accidentalCount = versions.unmarkedFlaggedCount(.accidental)
        let allCount = versions.unmarkedFlaggedCount(.all)
        let hasStacks = !versions.stacks.isEmpty
        let _ = (cull.analyses.count, workspace.workflow.markRevision)

        if (hasStacks && !hideStacksToggle) || allCount > 0 {
            HStack(spacing: 4) {
                if hasStacks && !hideStacksToggle {
                    Button {
                        versions.stacksEnabled.toggle()
                    } label: {
                        Image(systemName: "film.stack")
                            .font(LuttyTheme.captionFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: versions.stacksEnabled, compact: true))
                    .accessibilityLabel("Version stacks")
                    .accessibilityValue(versions.stacksEnabled ? "On" : "Off")
                    .optionTooltip(
                        "Version Stacks",
                        detail: "Stack duplicates and trimmed copies of the same recording under their keeper.",
                        action: .toggleGroupStacks
                    )
                }

                if allCount > 0 {
                    Menu {
                        Button("Duplicates (\(dupCount))") {
                            workspace.rejectVersionFlagged(.duplicates)
                        }
                        .disabled(dupCount == 0 || !workspace.libraryMarksLoaded)

                        Button("Too Short (\(shortCount))") {
                            workspace.rejectVersionFlagged(.tooShort)
                        }
                        .disabled(shortCount == 0 || !workspace.libraryMarksLoaded)

                        Button("Accidental (\(accidentalCount))") {
                            workspace.rejectVersionFlagged(.accidental)
                        }
                        .disabled(accidentalCount == 0 || !workspace.libraryMarksLoaded)

                        Divider()

                        Button("All Flagged (\(allCount))") {
                            workspace.rejectVersionFlagged(.all)
                        }
                        .disabled(allCount == 0 || !workspace.libraryMarksLoaded)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "xmark.circle")
                                .font(LuttyTheme.captionFont.weight(.medium))
                            Text("\(allCount)")
                                .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                        }
                        .foregroundStyle(LuttyTheme.primary)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 24)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                        .contentShape(Rectangle())
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .fixedSize()
                    .disabled(!workspace.libraryMarksLoaded)
                    .accessibilityLabel("Reject flagged media (\(allCount))")
                    .optionTooltip(
                        "Reject Flagged (\(allCount))",
                        detail: "Marks unmarked duplicates, sub-second clips, or accidental shots as Reject in one undoable step."
                    )
                }
            }
        }
    }
}

/// Formatting helper for the `Versions` row inside `MediaInfoSection`.
enum MediaVersionsInfoFormatting {
    static func summary(for url: URL, in stack: MediaVersions.Stack) -> String {
        let keeperPath = MediaVersions.stackKey(stack)
        let urlPath = MediaVersions.normalizedPath(url)
        let keeperName = URL(fileURLWithPath: stack.keeper).lastPathComponent

        if urlPath == keeperPath {
            var parts: [String] = []
            let duplicates = stack.members.filter { MediaVersions.isFlaggedDuplicate($0, in: stack) }.count
            if duplicates > 0 {
                parts.append(duplicates == 1 ? "1 duplicate" : "\(duplicates) duplicates")
            }
            let trims = stack.members.filter(\.isTrimLike)
            if !trims.isEmpty {
                if trims.count == 1, let range = trims[0].range, range.isValid {
                    parts.append("1 trim (\(MediaVersions.formatTimeRange(range)))")
                } else {
                    parts.append(trims.count == 1 ? "1 trim" : "\(trims.count) trims")
                }
            }
            return parts.isEmpty ? "Keeper" : "Keeper · \(parts.joined(separator: ", "))"
        }

        if let member = stack.members.first(where: { MediaVersions.normalizedPath($0.url) == urlPath }) {
            switch member.relation {
            case .duplicate:
                return "Duplicate of \(keeperName)"
            case .duplicateCandidate:
                return "Possible duplicate of \(keeperName)"
            case .trim:
                if let range = member.range, range.isValid {
                    return "Confirmed trim of \(keeperName) · \(MediaVersions.formatTimeRange(range))"
                }
                return "Confirmed trim of \(keeperName)"
            case .trimCandidate:
                return "Possible trim of \(keeperName)"
            }
        }
        return "Version of \(keeperName)"
    }
}
