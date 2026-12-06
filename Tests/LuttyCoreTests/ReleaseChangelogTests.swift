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
            "v0.10.0", "v0.9.0", "v0.8.0", "v0.7.0", "v0.6.0", "v0.5.0", "v0.3.1", "v0.3.0", "v0.2.0", "v0.1.0",
        ]
        for version in expectedVersions {
            let match = loaded.release(matching: version)
            #expect(match != nil, "Missing expected release \(version)")
        }
        #expect(loaded.release(matching: "latest")?.version == "v0.10.0")

        var seenReleaseIDs: Set<String> = []
        for entry in loaded.releases {
            #expect(seenReleaseIDs.insert(entry.id).inserted, "Duplicate release ID \(entry.id)")
            #expect(!entry.changes.isEmpty, "Empty release \(entry.version)")
            for change in entry.changes {
                #expect(!change.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
