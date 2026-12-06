import LuttyCore
import SwiftUI

/// Captures the pre-visit `lastSeenWhatsNewVersion` once so marking the current release seen on appear does not
/// collapse multi-release highlights mid-visit (`UX-130`). Zero `@State` (CLT-safe).
@MainActor
private final class UpdatesPanelSessionState: ObservableObject {
    var capturedLastSeenVersion: String?
    var didCapture = false
}

/// Help › Updates inspector panel (`UX-130`): two layers fed from the single `CHANGELOG.md` source:
/// 1. **What’s New** card (top) showing 3–5 benefit-led highlights since the last-seen version with working
///    **Try It** and **Tutorial** jumps; viewing it marks the current packaged version seen.
/// 2. **Release History** (below, collapsed) with **Current** pinned first and **Unreleased** omitted in
///    packaged release builds (kept visible in dev and capture builds).
struct UpdatesPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.luttyCaptureSession) private var captureSession
    @StateObject private var session = UpdatesPanelSessionState()

    private static let changelog = ReleaseChangelog.loadDefault()
    private static let installedVersion = ReleaseChangelog.bundleShortVersion()

    var body: some View {
        let appVersion = AppVersion.current
        let sinceVersion = session.didCapture ? session.capturedLastSeenVersion : settings.lastSeenWhatsNewVersion
        let whatsNewItems = Self.changelog.whatsNewItems(
            since: sinceVersion,
            installedVersion: Self.installedVersion,
            includeUnreleased: !appVersion.isPackagedRelease,
            limit: 5
        )
        let releases = Self.changelog.orderedForDisplay(
            installedVersion: Self.installedVersion,
            includeUnreleased: !appVersion.isPackagedRelease
        )

        LuttyDisclosure(
            "What’s New",
            id: "updates.whatsNew",
            systemImage: "sparkles",
            detail: whatsNewDetail(for: whatsNewItems, appVersion: appVersion)
        ) {
            whatsNewBody(items: whatsNewItems, appVersion: appVersion)
        }
        .onAppear {
            captureAndMarkSeenIfNeeded(appVersion: appVersion)
        }

        LuttyDisclosure(
            "Release History",
            id: "updates.history",
            systemImage: "clock.arrow.circlepath",
            detail: releases.isEmpty ? nil : "\(releases.count) \(releases.count == 1 ? "release" : "releases")"
        ) {
            if releases.isEmpty {
                LuttyDisclosure("Updates", id: "updates.release.empty") {
                    Text("No changelog entries found.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(releases) { release in
                    LuttyDisclosure(
                        release.version,
                        id: "updates.release.\(release.id)",
                        detail: detailText(for: release),
                        expanded: expandedBinding(for: release)
                    ) {
                        releaseBody(release)
                    }
                }
            }
        }
    }

    private func captureAndMarkSeenIfNeeded(appVersion: AppVersion) {
        if !session.didCapture {
            session.capturedLastSeenVersion = settings.lastSeenWhatsNewVersion
            session.didCapture = true
        }
        guard appVersion.isPackagedRelease, !captureSession else { return }
        settings.markWhatsNewSeen(appVersion.rawVersion)
        settings.dismissTip(TimelyTipEngine.postUpdateDismissID(for: appVersion.rawVersion))
    }

    private func whatsNewDetail(for items: [WhatsNewItem], appVersion: AppVersion) -> String? {
        if appVersion.isPackagedRelease {
            return "v\(appVersion.rawVersion)"
        }
        if items.isEmpty {
            return appVersion.displayLabel
        }
        return "\(items.count) \(items.count == 1 ? "highlight" : "highlights")"
    }

    @ViewBuilder
    private func whatsNewBody(items: [WhatsNewItem], appVersion: AppVersion) -> some View {
        if items.isEmpty {
            Text("You’re up to date with Lutty \(appVersion.displayLabel).")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("lutty.updates.whatsNew.empty")
        } else {
            let distinctVersions = Set(items.map(\.version))
            let showVersionTag = distinctVersions.count > 1
            VStack(alignment: .leading, spacing: 10) {
                ForEach(items) { item in
                    whatsNewRow(item, showVersionTag: showVersionTag)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.updates.whatsNew.list")
        }
    }

    private func whatsNewRow(_ item: WhatsNewItem, showVersionTag: Bool) -> some View {
        let change = item.change
        let tryItTarget = change.tryItDestination.flatMap(resolveTryItTarget)
        let tutorialGuide = change.tutorialID.flatMap(TutorialGuide.init(rawValue:))

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•")
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    changeText(change)
                        .font(LuttyTheme.bodyFont)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if showVersionTag || tryItTarget != nil || tutorialGuide != nil {
                        HStack(spacing: 10) {
                            if showVersionTag {
                                Text(item.version)
                                    .font(LuttyTheme.captionFont.monospacedDigit())
                                    .foregroundStyle(LuttyTheme.secondary)
                            }
                            if let tryItTarget {
                                let itemTitle = change.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                                let tryItLabel = (itemTitle?.isEmpty == false) ? "Try It: \(itemTitle!)" : "Try It"
                                Button {
                                    OptionTooltips.dismissAll()
                                    performTryIt(tryItTarget)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.up.right.square")
                                            .font(LuttyTheme.captionFont.weight(.semibold))
                                            .accessibilityHidden(true)
                                        Text("Try It")
                                            .font(LuttyTheme.secondaryFont.weight(.medium))
                                    }
                                    .foregroundStyle(LuttyTheme.accent)
                                    .frame(minHeight: 22)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .optionTooltip(tryItLabel, detail: tryItTarget.tooltip)
                                .accessibilityLabel(tryItLabel)
                                .accessibilityIdentifier("lutty.updates.whatsNew.tryIt.\(item.id)")
                            }
                            if let tutorialGuide {
                                let tutorialLabel = "Start tutorial: \(tutorialGuide.title)"
                                Button {
                                    OptionTooltips.dismissAll()
                                    workspace.beginTutorial(tutorialGuide)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "play.circle")
                                            .font(LuttyTheme.captionFont.weight(.semibold))
                                            .accessibilityHidden(true)
                                        Text("Tutorial")
                                            .font(LuttyTheme.secondaryFont.weight(.medium))
                                    }
                                    .foregroundStyle(LuttyTheme.accent)
                                    .frame(minHeight: 22)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .optionTooltip(
                                    "Tutorial: \(tutorialGuide.title)",
                                    detail: "Start the interactive \(tutorialGuide.title) walkthrough."
                                )
                                .accessibilityLabel(tutorialLabel)
                                .accessibilityIdentifier("lutty.updates.whatsNew.tutorial.\(tutorialGuide.rawValue)")
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }

    private enum TryItTarget {
        case control(PaletteDestination)
        case section(String)
        case setting(String)
        case page(Page)
        case composite
        case commandPalette

        var tooltip: String {
            switch self {
            case .control(let dest): "Jump to \(dest.title)."
            case .section(let id):
                id == "timeline" ? "Open the Timeline lanes." : "Open this feature’s inspector section."
            case .setting(let key):
                SettingsRegistry.descriptor(for: key).map { "Open setting: \($0.title)." } ?? "Open this setting."
            case .page(let page): "Open the \(page.rawValue) tab."
            case .composite: "Open Compose › Composite."
            case .commandPalette: "Open the Command Palette (⌘K)."
            }
        }
    }

    private func resolveTryItTarget(_ raw: String) -> TryItTarget? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let colonIndex = trimmed.firstIndex(of: ":") {
            let prefix = trimmed[..<colonIndex].lowercased()
            let payload = String(trimmed[trimmed.index(after: colonIndex)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !payload.isEmpty else { return nil }
            switch prefix {
            case "page":
                if payload.caseInsensitiveCompare("composite") == .orderedSame {
                    return .composite
                }
                if let page = matchPage(payload) {
                    return .page(page)
                }
                return nil
            case "control":
                if payload == "commandPalette" || payload == "palette" {
                    return .commandPalette
                }
                if payload == "composite" {
                    return .composite
                }
                if payload == "timeline" || payload == "export.deliver" {
                    return .section(payload)
                }
                if let destination = PaletteDestination(rawValue: payload) {
                    return .control(destination)
                }
                if LuttySectionRegistry.entry(payload) != nil {
                    return .section(payload)
                }
                return nil
            case "section":
                if payload == "timeline" || payload == "export.deliver" || LuttySectionRegistry.entry(payload) != nil {
                    return .section(payload)
                }
                return nil
            case "setting":
                if SettingsRegistry.descriptor(for: payload) != nil {
                    return .setting(payload)
                }
                return nil
            default:
                break
            }
        }

        // Unprefixed fallback.
        if trimmed == "commandPalette" || trimmed == "palette" {
            return .commandPalette
        }
        if trimmed == "composite" {
            return .composite
        }
        if let destination = PaletteDestination(rawValue: trimmed) {
            return .control(destination)
        }
        if LuttySectionRegistry.entry(trimmed) != nil || trimmed == "timeline" || trimmed == "export.deliver" {
            return .section(trimmed)
        }
        if SettingsRegistry.descriptor(for: trimmed) != nil {
            return .setting(trimmed)
        }
        if let page = matchPage(trimmed) {
            return .page(page)
        }
        return nil
    }

    private func matchPage(_ raw: String) -> Page? {
        if raw.caseInsensitiveCompare("compose") == .orderedSame {
            return .unify
        }
        return Page.allCases.first(where: {
            $0.automationName.caseInsensitiveCompare(raw) == .orderedSame
                || $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame
        })
    }

    private func performTryIt(_ target: TryItTarget) {
        switch target {
        case .control(let destination):
            if let page = destination.page {
                workspace.beginPaletteJump(destination, page: page)
            }
        case .section(let sectionID):
            workspace.openInspectorSection(sectionID)
        case .setting(let key):
            workspace.beginSettingJump(key)
        case .page(let page):
            if workspace.previewFullscreen { workspace.leavePreviewFullscreen() }
            if page == .unify {
                workspace.openUnifyTab()
            } else {
                workspace.page = page
            }
            workspace.showLayoutRegion(.inspector)
        case .composite:
            if workspace.previewFullscreen { workspace.leavePreviewFullscreen() }
            workspace.openCompositeTab()
            workspace.showLayoutRegion(.inspector)
        case .commandPalette:
            workspace.openCommandPalette()
        }
    }

    private func expandedBinding(for release: ReleaseEntry) -> Binding<Bool> {
        let id = "updates.release.\(release.id)"
        return Binding(
            get: { settings.isSectionExpanded(id, default: LuttySectionRegistry.defaultExpanded) },
            set: { settings.setSections([id], expanded: $0) }
        )
    }

    private func detailText(for release: ReleaseEntry) -> String? {
        if release.matchesAppVersion(Self.installedVersion) {
            if let date = release.displayDate { return "Current · \(date)" }
            return "Current"
        }
        if release.isUnreleased {
            return release.displayDate.map { "Next · \($0)" } ?? "Next"
        }
        return release.displayDate
    }

    @ViewBuilder
    private func releaseBody(_ release: ReleaseEntry) -> some View {
        if let subtitle = release.subtitle, !subtitle.isEmpty {
            Text(subtitle)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        VStack(alignment: .leading, spacing: 7) {
            ForEach(release.changes) { change in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("•")
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)
                    changeText(change)
                        .font(LuttyTheme.bodyFont)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func changeText(_ change: ReleaseChange) -> Text {
        if let title = change.title, !title.isEmpty {
            return Text("\(Text(title).fontWeight(.semibold)) — \(change.summary)")
        }
        return Text(change.summary)
    }
}
