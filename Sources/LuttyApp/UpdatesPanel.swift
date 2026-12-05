import LuttyCore
import SwiftUI

/// Help › Updates inspector panel: shows each major release from `CHANGELOG.md` as a collapsible section with
/// concise, user-facing summary bullets underneath.
struct UpdatesPanel: View {
    @ObservedObject private var settings = LuttySettings.shared

    private static let changelog = ReleaseChangelog.loadDefault()
    private static let installedVersion = ReleaseChangelog.bundleShortVersion()

    var body: some View {
        let releases = Self.changelog.releases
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
