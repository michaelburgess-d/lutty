import Foundation
import LuttyCore

//     snap-checks rules
//     snap-checks render <output folder> <file>...

let arguments = CommandLine.arguments
do {
    switch arguments.dropFirst().first {
    case "rules":
        let folder = FileManager.default.temporaryDirectory.appending(path: "snap-checks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try await SnapChecks.rules(folder)
    case "render" where arguments.count > 3:
        let folder = URL(filePath: arguments[2])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await SnapChecks.render(arguments.dropFirst(3).map { URL(filePath: $0) }, into: folder)
    default:
        print("usage: snap-checks rules | render <output folder> <file>...")
        exit(2)
    }
} catch {
    print("FAIL \(error)")
    exit(1)
}
print(SnapChecks.failures == 0 ? "PASS" : "\(SnapChecks.failures) failed")
exit(SnapChecks.failures == 0 ? 0 : 1)
