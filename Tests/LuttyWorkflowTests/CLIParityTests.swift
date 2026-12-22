import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify
@testable import LuttyWorkflow

/// `cli-parity.json` lists everything the app can do and the command that does the same.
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

    /// A new menu action or Automation step needs an entry that names its command, or an exemption that says why it
    /// has none. `Scripts/dev test parity` checks that the commands listed here are the ones lutty-cli has.
    @Test func parityInventoryAudit() throws {
        let inventory = try JSONDecoder().decode(Inventory.self, from: Data(contentsOf: Self.inventoryURL))
        #expect(inventory.version == 1)

        let expected = ["shortcutAction": Set(ShortcutAction.allCases.map(\.rawValue)),
                        "automationStep": try Self.automationStepKinds()]
        for (kind, ids) in expected {
            let listed = Set(inventory.entries.filter { $0.kind == kind }.map(\.id))
            let unlisted = ids.subtracting(listed).sorted(), stale = listed.subtracting(ids).sorted()
            #expect(unlisted.isEmpty, "\(kind) missing from cli-parity.json: \(unlisted)")
            #expect(stale.isEmpty, "\(kind) in cli-parity.json that no longer exists: \(stale)")
        }

        let commands = Set(inventory.commands.map(\.id))
        for entry in inventory.entries {
            let name = "\(entry.kind) \(entry.id)"
            if entry.decision == "exempt" {
                #expect(!entry.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(name) is exempt without a reason")
            } else {
                #expect(!entry.cli.isEmpty, "\(name) has no command and no exemption")
            }
            let unknown = entry.cli.filter { !commands.contains($0) }
            #expect(unknown.isEmpty, "\(name) names commands that don't exist: \(unknown)")
        }
    }
}
