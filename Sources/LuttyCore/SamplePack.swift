import Foundation

/// The app pins one verified archive. A portable build keeps its expanded pack
/// beside the app. The installer shares identical packs across app updates.
package enum SamplePack {
    package static func directory(
        for app: URL,
        installationRoot: URL = URL(fileURLWithPath: "/Library/Application Support/Lutty", isDirectory: true)
    ) -> URL? {
        let marker = "Samples.sha256"
        func digest(_ folder: URL) -> String? {
            try? String(contentsOf: folder.appending(path: marker), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let expected = digest(app.appending(path: "Contents/Resources")),
              expected.utf8.count == 64,
              expected.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        for pack in [
            app.deletingLastPathComponent().appending(path: "Lutty_Samples.bundle"),
            installationRoot.appending(path: expected),
        ] where digest(pack) == expected {
            let samples = pack.appending(path: "Samples")
            if FileManager.default.fileExists(atPath: samples.appending(path: "Media").path) {
                return samples
            }
        }
        return nil
    }
}
