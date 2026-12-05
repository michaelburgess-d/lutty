import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CLIParityTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .absoluteURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let inventoryURL = repoRoot.appending(path: "Tests/Resources/cli-parity.json")

    private struct Inventory: Decodable {
        struct Entry: Decodable {
            let kind: String
            let id: String
            let `where`: String
            let cli: [String]
            let status: String
            let history: String
            let missing: String
            let decision: String
            let reason: String
        }

        struct CommandEntry: Decodable {
            let id: String
            let inCapabilities: Bool
            let inCLIdoc: Bool
        }

        let version: Int
        let generated: String
        let source: String
        let entries: [Entry]
        let commands: [CommandEntry]
    }

    private static func automationStepKinds() throws -> Set<String> {
        let probeJSON = Data(#"{"id":"00000000-0000-0000-0000-000000000000","title":"probe","dependencyNames":{}}"#.utf8)
        let probeStep = try JSONDecoder().decode(AutomationStep.self, from: probeJSON)
        let stepMetadataFields: Set<String> = ["id", "title", "dependencyNames", "lutDependencies"]
        var kinds = Set(
            Mirror(reflecting: probeStep).children
                .compactMap(\.label)
                .filter { !stepMetadataFields.contains($0) }
        )
        // CropChange carries an embedded autoFrameMode request tracked as its own parity step kind.
        kinds.insert("crop.autoFrame")

        // Exhaustively cover every AutomationUnifyStep.Change case so a new case is caught at compile time.
        let sampleUnifyChanges: [AutomationUnifyStep.Change] = [
            .style(.slideshow),
            .styleDefaults,
            .options(UnifyOptions(), fields: []),
            .sources([]),
        ]
        for change in sampleUnifyChanges {
            let name: String = switch change {
            case .style: "unify.style"
            case .styleDefaults: "unify.styleDefaults"
            case .options: "unify.options"
            case .sources: "unify.sources"
            }
            kinds.insert(name)
        }

        // Discover top-level workflow step collections beyond `steps` and `unify` (e.g., `audioMatch`).
        let probeWorkflow = AutomationWorkflow(name: "probe")
        let workflowMetadataFields: Set<String> = ["id", "declaredVersion", "name", "steps", "unify"]
        for label in Mirror(reflecting: probeWorkflow).children.compactMap(\.label) {
            guard !workflowMetadataFields.contains(label), !label.hasPrefix("mislabelled") else { continue }
            kinds.insert(label)
        }
        return kinds
    }

    private static func formatCategory(_ title: String, items: [String], limit: Int = 20) -> String {
        guard !items.isEmpty else { return "  \(title): 0" }
        let shown = items.prefix(limit).joined(separator: ", ")
        let suffix = items.count > limit ? " ... (+\(items.count - limit) more)" : ""
        return "  \(title): \(items.count) [\(shown)\(suffix)]"
    }

    @Test func parityInventoryAudit() throws {
        let data = try Data(contentsOf: Self.inventoryURL)
        let inventory = try JSONDecoder().decode(Inventory.self, from: data)
        #expect(inventory.version == 1)
        #expect(!inventory.entries.isEmpty)

        let shortcutEntries = inventory.entries.filter { $0.kind == "shortcutAction" }
        let shortcutInventoryIDs = Set(shortcutEntries.map(\.id))
        let allShortcutIDs = Set(ShortcutAction.allCases.map(\.rawValue))

        let missingShortcutEntries = ShortcutAction.allCases
            .map(\.rawValue)
            .filter { !shortcutInventoryIDs.contains($0) }
            .sorted()

        let staleShortcutEntries = shortcutEntries
            .map(\.id)
            .filter { !allShortcutIDs.contains($0) }
            .sorted()

        let automationEntries = inventory.entries.filter { $0.kind == "automationStep" }
        let automationInventoryIDs = Set(automationEntries.map(\.id))
        let allAutomationKinds = try Self.automationStepKinds()

        let missingAutomationEntries = allAutomationKinds
            .filter { !automationInventoryIDs.contains($0) }
            .sorted()

        let staleAutomationEntries = automationEntries
            .map(\.id)
            .filter { !allAutomationKinds.contains($0) }
            .sorted()

        let uncoveredWithoutCommand = inventory.entries
            .filter { ($0.status == "none" || $0.status == "partial") && $0.decision != "exempt" && $0.cli.isEmpty }
            .map { "\($0.kind):\($0.id)" }
            .sorted()

        let partialWithCommandCount = inventory.entries
            .filter { $0.status == "partial" && $0.decision != "exempt" && !$0.cli.isEmpty }
            .count

        let exemptWithoutReason = inventory.entries
            .filter { $0.decision == "exempt" && $0.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { "\($0.kind):\($0.id)" }
            .sorted()

        let strict = ProcessInfo.processInfo.environment["LUTTY_PARITY_STRICT"] == "1"
        let lines = [
            "CLIParityTests report (\(strict ? "strict" : "report-only"); entries=\(inventory.entries.count), shortcuts=\(allShortcutIDs.count), automationSteps=\(allAutomationKinds.count), partialWithCommand=\(partialWithCommandCount)):",
            Self.formatCategory("missingShortcutEntries", items: missingShortcutEntries),
            Self.formatCategory("missingAutomationEntries", items: missingAutomationEntries),
            Self.formatCategory("uncoveredWithoutCommand", items: uncoveredWithoutCommand),
            Self.formatCategory("exemptWithoutReason", items: exemptWithoutReason),
            Self.formatCategory("staleShortcutEntries", items: staleShortcutEntries),
            Self.formatCategory("staleAutomationEntries", items: staleAutomationEntries),
        ]
        print(lines.joined(separator: "\n"))

        if strict {
            #expect(missingShortcutEntries.isEmpty, "ShortcutAction cases missing from cli-parity.json: \(missingShortcutEntries)")
            #expect(missingAutomationEntries.isEmpty, "Automation step kinds missing from cli-parity.json: \(missingAutomationEntries)")
            #expect(uncoveredWithoutCommand.isEmpty, "Non-exempt entries with no CLI command: \(uncoveredWithoutCommand)")
            #expect(exemptWithoutReason.isEmpty, "Exempt entries with an empty reason: \(exemptWithoutReason)")
            #expect(staleShortcutEntries.isEmpty, "Inventory shortcut entries that no longer exist: \(staleShortcutEntries)")
            #expect(staleAutomationEntries.isEmpty, "Inventory automation entries that no longer exist: \(staleAutomationEntries)")
        }
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct QuickExportConfigurationTests {
    @Test func codableRoundTripAndMediaSpecificSettings() throws {
        let destination = URL(fileURLWithPath: "/tmp/lutty-quick-export", isDirectory: true)
        let config = QuickExportConfiguration(
            preset: "custom",
            aspect: "keep",
            location: true,
            settings: ["fill": "blur"],
            destination: destination,
            stillSettings: ["format": "png", "longEdge": "1024"],
            videoSettings: ["codec": "hevc", "longEdge": "1920"]
        )

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(QuickExportConfiguration.self, from: data)
        #expect(decoded == config)

        let stillURL = URL(fileURLWithPath: "/tmp/photo.jpg")
        let rawURL = URL(fileURLWithPath: "/tmp/photo.ARW")
        let videoURL = URL(fileURLWithPath: "/tmp/clip.mp4")
        let movURL = URL(fileURLWithPath: "/tmp/clip.mov")

        #expect(decoded.settings(for: stillURL) == ["format": "png", "longEdge": "1024"])
        #expect(decoded.settings(for: rawURL) == ["format": "png", "longEdge": "1024"])
        #expect(decoded.settings(for: videoURL) == ["codec": "hevc", "longEdge": "1920"])
        #expect(decoded.settings(for: movURL) == ["codec": "hevc", "longEdge": "1920"])

        let fallbackOnly = QuickExportConfiguration(
            preset: "instagram-feed",
            aspect: "set",
            location: false,
            settings: ["fill": "matte", "matteWidth": "0.04"]
        )
        #expect(fallbackOnly.destination == nil)
        #expect(fallbackOnly.stillSettings == nil)
        #expect(fallbackOnly.videoSettings == nil)
        #expect(fallbackOnly.settings(for: stillURL) == ["fill": "matte", "matteWidth": "0.04"])
        #expect(fallbackOnly.settings(for: videoURL) == ["fill": "matte", "matteWidth": "0.04"])
    }

    @Test func legacyAppJSONDecodes() throws {
        // Matches UserDefaults `lutty.workflow.v1` JSON encoded by the original LuttyApp struct.
        let minimalAppJSON = Data(#"""
        {
          "preset": "high-def-image",
          "aspect": "keep",
          "location": true,
          "settings": {"colorSpace": "display-p3"}
        }
        """#.utf8)
        let minimal = try JSONDecoder().decode(QuickExportConfiguration.self, from: minimalAppJSON)
        #expect(minimal.preset == "high-def-image")
        #expect(minimal.aspect == "keep")
        #expect(minimal.location == true)
        #expect(minimal.settings == ["colorSpace": "display-p3"])
        #expect(minimal.destination == nil)
        #expect(minimal.stillSettings == nil)
        #expect(minimal.videoSettings == nil)
        #expect(minimal.settings(for: URL(fileURLWithPath: "/tmp/a.png")) == ["colorSpace": "display-p3"])

        let fullAppJSON = Data(#"""
        {
          "preset": "custom",
          "aspect": "set",
          "location": false,
          "settings": {"format": "jpeg"},
          "destination": "file:///tmp/exports/",
          "stillSettings": {"format": "tiff"},
          "videoSettings": {"codec": "h264", "longEdge": "1080"}
        }
        """#.utf8)
        let full = try JSONDecoder().decode(QuickExportConfiguration.self, from: fullAppJSON)
        #expect(full.preset == "custom")
        #expect(full.aspect == "set")
        #expect(full.location == false)
        #expect(full.destination?.path == "/tmp/exports")
        #expect(full.settings(for: URL(fileURLWithPath: "/tmp/still.png")) == ["format": "tiff"])
        #expect(full.settings(for: URL(fileURLWithPath: "/tmp/movie.mov")) == ["codec": "h264", "longEdge": "1080"])
    }
}
