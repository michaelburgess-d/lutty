import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify
@testable import LuttyWorkflow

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
