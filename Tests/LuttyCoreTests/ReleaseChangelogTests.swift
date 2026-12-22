import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ReleaseChangelogTests {
    @Test func parsesHeadingsDatesSubtitlesAndMixedBullets() throws {
        let markdown = """
        # Lutty Changelog

        <!-- Internal comment ignored
        ## v9.9.9 — 2099-01-01
        - **Hidden** — Should not appear.
        -->

        ## Unreleased

        ## v0.9.0 — 2026-12-05\r
        - **Custom Brushes** — Paint local edits\r
          with soft masks.\r
        * **Tonal RGB:** Balance shadows and highlights.\r
        * **Zoom**: Inspect detail cleanly.\r
        - Standalone plain bullet summary.

        ## v0.8.0 (2026-12-01) — Matching Release

        - **Shot Match** - Align color across clips.

        ## v0.7.0 — Theme Only
        - **Sections** — Collapsible panels.

        ## v0.1.0
        """

        let parsed = ReleaseChangelog.parse(markdown)
        // Empty `Unreleased` and empty `v0.1.0` sections are omitted.
        #expect(parsed.releases.map(\.version) == ["v0.9.0", "v0.8.0", "v0.7.0"])

        let v09 = try #require(parsed.releases.first)
        #expect(v09.id == "v0.9.0")
        #expect(v09.date == "2026-12-05")
        #expect(v09.displayDate == "5 Dec 2026")
        #expect(v09.subtitle == nil)
        #expect(!v09.isUnreleased)
        #expect(v09.changes == [
            ReleaseChange(id: "v0.9.0#0", title: "Custom Brushes", summary: "Paint local edits with soft masks."),
            ReleaseChange(id: "v0.9.0#1", title: "Tonal RGB", summary: "Balance shadows and highlights."),
            ReleaseChange(id: "v0.9.0#2", title: "Zoom", summary: "Inspect detail cleanly."),
            ReleaseChange(id: "v0.9.0#3", title: nil, summary: "Standalone plain bullet summary."),
        ])

        let v08 = parsed.releases[1]
        #expect(v08.date == "2026-12-01")
        #expect(v08.displayDate == "1 Dec 2026")
        #expect(v08.subtitle == "Matching Release")
        #expect(v08.changes == [
            ReleaseChange(id: "v0.8.0#0", title: "Shot Match", summary: "Align color across clips."),
        ])

        let v07 = parsed.releases[2]
        #expect(v07.date == nil)
        #expect(v07.displayDate == nil)
        #expect(v07.subtitle == "Theme Only")
        #expect(v07.changes.count == 1)
    }

    @Test func matchesVersionsAndQueriesLatest() {
        let changelog = ReleaseChangelog.parse("""
        ## Unreleased
        - **Composite** — Multi-source composition.

        ## v0.9.0 — 2026-12-05
        - **Brushes** — Custom brushes.

        ## v0.8.0 — 2026-12-04
        - **Shot Match** — Color matching.
        """)

        let unreleased = changelog.releases[0]
        let v09 = changelog.releases[1]
        #expect(unreleased.isUnreleased)
        #expect(unreleased.normalizedVersion == "unreleased")
        #expect(!unreleased.matchesAppVersion("unreleased"))
        #expect(!unreleased.matchesAppVersion("0.9.0"))

        #expect(v09.normalizedVersion == "0.9.0")
        #expect(v09.matchesAppVersion("0.9.0"))
        #expect(v09.matchesAppVersion("v0.9.0"))
        #expect(!v09.matchesAppVersion("0.8.0"))
        #expect(!v09.matchesAppVersion(nil))
        #expect(!v09.matchesAppVersion("   "))

        #expect(changelog.release(matching: "latest")?.version == "v0.9.0")
        #expect(changelog.release(matching: "0.9.0")?.version == "v0.9.0")
        #expect(changelog.release(matching: "V0.8.0")?.version == "v0.8.0")
        #expect(changelog.release(matching: "unreleased")?.version == "Unreleased")
        #expect(changelog.release(matching: "0.99.0") == nil)
        #expect(changelog.release(matching: "  ") == nil)

        let rawDate = ReleaseEntry(version: "v0.1.0", date: "Dec 2026", changes: [
            ReleaseChange(id: "v0.1.0#0", title: nil, summary: "Initial."),
        ])
        #expect(rawDate.displayDate == "Dec 2026")
    }

    @Test func loadsRepositoryChangelogCleanly() throws {
        let url = try #require(ReleaseChangelog.defaultURL())
        #expect(url.lastPathComponent == "CHANGELOG.md")
        let loaded = ReleaseChangelog.loadDefault()
        #expect(!loaded.releases.isEmpty)

        let expectedVersions = [
            "v2.1.0", "v2.0.0", "v2.0.0-rc3", "v2.0.0-rc2", "v2.0.0-rc1", "v1.3.0", "v1.2.1", "v1.2.0", "v1.1.4", "v1.1.3", "v1.1.2", "v1.1.1", "v1.1.0", "v1.0.0-rc3", "v1.0.0-rc2", "v1.0.0-rc1", "v0.10.0", "v0.9.0", "v0.8.0", "v0.7.0", "v0.6.0", "v0.5.0", "v0.3.1", "v0.3.0", "v0.2.0", "v0.1.0",
        ]
        for version in expectedVersions {
            let match = loaded.release(matching: version)
            #expect(match != nil, "Missing expected release \(version)")
        }
        #expect(loaded.release(matching: "latest")?.version == "v2.1.0")

        var seenReleaseIDs: Set<String> = []
        for entry in loaded.releases {
            #expect(seenReleaseIDs.insert(entry.id).inserted, "Duplicate release ID \(entry.id)")
            #expect(!entry.changes.isEmpty, "Empty release \(entry.version)")
            for change in entry.changes {
                #expect(!change.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @Test func parsesWhatsNewMetadataMarkersAndDecodesLegacyJSON() throws {
        let markdown = """
        ## v0.11.0 — 2026-12-07
        - **Smart Masks** — Isolate a subject on-device. <!-- whats-new try:control:smartMasks tutorial:smart-masks -->
        - **Depth Blur** — Pick focus and blur the background. <!-- whats-new tutorial:depth -->
        - **Quick Tip** — Compact card highlight. <!-- whats-new -->
        - **Internal Cleanup** — Routine maintenance without marker.
        """
        let changelog = ReleaseChangelog.parse(markdown)
        let release = try #require(changelog.releases.first)
        #expect(release.changes.count == 4)

        let first = release.changes[0]
        #expect(first.title == "Smart Masks")
        #expect(first.summary == "Isolate a subject on-device.")
        #expect(!first.summary.contains("whats-new"))
        #expect(first.isWhatsNew)
        #expect(first.tryItDestination == "control:smartMasks")
        #expect(first.tutorialID == "smart-masks")

        let second = release.changes[1]
        #expect(second.isWhatsNew)
        #expect(second.tryItDestination == nil)
        #expect(second.tutorialID == "depth")

        let third = release.changes[2]
        #expect(third.isWhatsNew)
        #expect(third.tryItDestination == nil)
        #expect(third.tutorialID == nil)

        let fourth = release.changes[3]
        #expect(!fourth.isWhatsNew)
        #expect(fourth.tryItDestination == nil)
        #expect(fourth.tutorialID == nil)

        // Legacy JSON without the new optional fields still decodes cleanly with defaults.
        let legacyJSON = #"{"id":"v0.9.0#0","title":"Legacy","summary":"Older bullet."}"#
        let decoded = try JSONDecoder().decode(ReleaseChange.self, from: Data(legacyJSON.utf8))
        #expect(decoded.id == "v0.9.0#0")
        #expect(decoded.title == "Legacy")
        #expect(decoded.summary == "Older bullet.")
        #expect(!decoded.isWhatsNew)
        #expect(decoded.tryItDestination == nil)
        #expect(decoded.tutorialID == nil)
    }

    @Test func comparesSemanticVersionsAndOrdersReleasesForDisplay() {
        #expect(ReleaseEntry.compareVersions("0.9.0", "0.10.0") == .orderedAscending)
        #expect(ReleaseEntry.compareVersions("v0.10.0", "0.10.0") == .orderedSame)
        #expect(ReleaseEntry.compareVersions("1.0.0", "0.10.0") == .orderedDescending)
        #expect(ReleaseEntry.compareVersions("0.3.1", "0.3.0") == .orderedDescending)

        let changelog = ReleaseChangelog.parse("""
        ## Unreleased
        - **Upcoming** — Not shipped yet.

        ## v0.10.0 — 2026-12-06
        - **Feature A** — Added A.

        ## v0.9.0 — 2026-12-05
        - **Feature B** — Added B.

        ## v0.8.0 — 2026-12-04
        - **Feature C** — Added C.
        """)

        let releaseDisplay = changelog.orderedForDisplay(installedVersion: "0.9.0", includeUnreleased: false)
        #expect(releaseDisplay.map(\.version) == ["v0.9.0", "v0.10.0", "v0.8.0"])

        let devDisplay = changelog.orderedForDisplay(installedVersion: "0.10.0", includeUnreleased: true)
        #expect(devDisplay.map(\.version) == ["v0.10.0", "Unreleased", "v0.9.0", "v0.8.0"])

        let noInstalled = changelog.orderedForDisplay(installedVersion: nil, includeUnreleased: false)
        #expect(noInstalled.map(\.version) == ["v0.10.0", "v0.9.0", "v0.8.0"])
    }

    @Test func selectsWhatsNewItemsSinceLastSeenVersionWithFallback() {
        let markedChangelog = ReleaseChangelog.parse("""
        ## Unreleased
        - **Draft** — Upcoming work. <!-- whats-new -->

        ## v0.10.0 — 2026-12-06
        - **Timeline** — Visual NLE timeline. <!-- whats-new try:control:timeline -->
        - **Routine Fix** — Minor cleanup.

        ## v0.9.0 — 2026-12-05
        - **Brushes** — Custom adjustment brushes. <!-- whats-new tutorial:smart-masks -->
        - **Other Fix** — Minor tweak.

        ## v0.8.0 — 2026-12-04
        - **Shot Match** — Match colour across shots. <!-- whats-new -->
        """)

        let upgraded = markedChangelog.whatsNewItems(
            since: "0.8.0",
            installedVersion: "0.10.0",
            includeUnreleased: false,
            limit: 5
        )
        #expect(upgraded.map(\.version) == ["v0.10.0", "v0.9.0"])
        #expect(upgraded.map { $0.change.title ?? "" } == ["Timeline", "Brushes"])
        #expect(upgraded[0].change.tryItDestination == "control:timeline")
        #expect(upgraded[1].change.tutorialID == "smart-masks")

        // When lastSeenVersion matches installedVersion or is nil, returns the installed release's items.
        let alreadySeen = markedChangelog.whatsNewItems(since: "0.10.0", installedVersion: "0.10.0")
        #expect(alreadySeen.map(\.version) == ["v0.10.0"])
        #expect(alreadySeen.map { $0.change.title ?? "" } == ["Timeline"])

        let firstVisit = markedChangelog.whatsNewItems(since: nil, installedVersion: "0.10.0")
        #expect(firstVisit.map { $0.change.title ?? "" } == ["Timeline"])

        // When no bullets are explicitly marked `whats-new`, falls back gracefully to the first `limit` bullets.
        let unmarkedChangelog = ReleaseChangelog.parse("""
        ## v0.10.0 — 2026-12-06
        - **One** — First item.
        - **Two** — Second item.
        - **Three** — Third item.
        """)
        let fallback = unmarkedChangelog.whatsNewItems(since: "0.9.0", installedVersion: "0.10.0", limit: 2)
        #expect(fallback.count == 2)
        #expect(fallback.map { $0.change.title ?? "" } == ["One", "Two"])
    }

    @Test func repositoryWhatsNewMarkersResolveValidTargetsAndTutorials() throws {
        let loaded = ReleaseChangelog.loadDefault()
        let v100rc1 = try #require(loaded.release(matching: "v1.0.0-rc1"))
        let whatsNewChanges = v100rc1.changes.filter(\.isWhatsNew)
        #expect(!whatsNewChanges.isEmpty, "v1.0.0-rc1 should have whats-new highlights in CHANGELOG.md")

        let validPrefixes: Set<String> = ["page", "control", "section", "setting"]
        let specialControls: Set<String> = ["timeline", "export.deliver", "commandPalette", "palette", "composite"]

        for change in whatsNewChanges {
            let destination = try #require(
                change.tryItDestination?.trimmingCharacters(in: .whitespacesAndNewlines),
                "Missing try: destination for v1.0.0-rc1 highlight '\(change.title ?? change.id)'"
            )
            #expect(!destination.isEmpty)
            let parts = destination.split(separator: ":", maxSplits: 1).map(String.init)
            #expect(parts.count == 2, "Expected prefixed try: target (page:/control:/section:/setting:) for '\(destination)'")
            if parts.count == 2 {
                let prefix = parts[0].lowercased()
                let payload = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                #expect(validPrefixes.contains(prefix), "Unsupported try: prefix '\(prefix)' in '\(destination)'")
                #expect(!payload.isEmpty, "Empty payload in try: target '\(destination)'")
                switch prefix {
                case "page":
                    let validPages = TutorialGuide.knownPageNames.union(["composite", "compose", "styles", "workflows"])
                    #expect(validPages.contains(payload.lowercased()), "Unknown page '\(payload)' in '\(destination)'")
                case "control":
                    let isKnown = specialControls.contains(payload) || PaletteDestination(rawValue: payload) != nil
                    #expect(isKnown, "Unknown control '\(payload)' in '\(destination)'")
                case "setting":
                    #expect(SettingsRegistry.descriptor(for: payload) != nil, "Unknown setting '\(payload)' in '\(destination)'")
                case "section":
                    #expect(!payload.isEmpty)
                default:
                    break
                }
            }

            if let tutorialID = change.tutorialID {
                #expect(
                    TutorialGuide(rawValue: tutorialID) != nil,
                    "Unknown tutorialID '\(tutorialID)' in v0.11.0 highlight '\(change.title ?? change.id)'"
                )
            }
        }
    }

    /// Help › Tutorials is the only home for tutorials: every guide is listed there, and changelog / What's New items
    /// in any release may link only to a listed guide, never to one reachable from the changelog alone.
    @Test func everyChangelogTutorialLinkOpensAGuideListedInHelp() throws {
        let catalog = TutorialGuide.helpCatalog
        #expect(Set(catalog) == Set(TutorialGuide.allCases), "Every tutorial must be listed in Help › Tutorials")
        #expect(catalog.count == TutorialGuide.allCases.count, "No tutorial may be listed twice in Help")

        let loaded = ReleaseChangelog.loadDefault()
        for release in loaded.releases {
            for change in release.changes {
                guard let tutorialID = change.tutorialID else { continue }
                let guide = TutorialGuide(rawValue: tutorialID)
                #expect(guide != nil, "Unknown tutorial '\(tutorialID)' in \(release.version) item '\(change.title ?? change.id)'")
                if let guide {
                    #expect(catalog.contains(guide), "Tutorial '\(tutorialID)' in \(release.version) is not listed in Help › Tutorials")
                }
            }
        }
    }
}
