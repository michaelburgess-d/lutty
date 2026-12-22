import Foundation
@testable import LuttyCamera
import ImageCaptureCore
import os
import LuttyFoundationTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CameraWatcherTests {
    private let camera = FoundCamera(key: "1", name: "Sony A7C II", link: .remote)

    @Test("Only removable, local volumes with the format and folders of a Sony card count")
    func volumes() throws {
        let path = URL(filePath: "/Volumes/Untitled/")
        func description(removable: Bool = true, ejectable: Bool = true, network: Bool = false, format: String? = "exfat", path: URL?) -> [String: Any] {
            var all: [String: Any] = ["DAMediaRemovable": removable, "DAMediaEjectable": ejectable, "DAVolumeNetwork": network]
            all["DAVolumePath"] = path
            all["DAVolumeKind"] = format
            return all
        }
        #expect(CardVolumeSource.candidate(description(path: path)) == path)
        #expect(CardVolumeSource.candidate(description(removable: false, path: path)) == path)
        #expect(CardVolumeSource.candidate(description(removable: false, ejectable: false, path: path)) == nil)
        #expect(CardVolumeSource.candidate(description(network: true, path: path)) == nil)
        #expect(CardVolumeSource.candidate(description(path: nil)) == nil)
        // Backup disks are never looked into, so macOS does not ask about them.
        #expect(CardVolumeSource.candidate(description(format: "msdos", path: path)) == path)
        for format in ["apfs", "hfs", "ntfs", nil] { #expect(CardVolumeSource.candidate(description(format: format, path: path)) == nil) }

        let card = try CardFixture()
        defer { card.remove() }
        #expect(CardVolumeSource.looksLikeCard(card.root))
        try FileManager.default.removeItem(at: card.root.appending(path: "DCIM"))
        #expect(CardVolumeSource.looksLikeCard(card.root))
        try FileManager.default.removeItem(at: card.root.appending(path: "PRIVATE"))
        // What the camera's own small volume looks like.
        try Data().write(to: card.root.appending(path: "LICENSE"))
        #expect(!CardVolumeSource.looksLikeCard(card.root) && !CardVolumeSource.looksLikeCard(card.root, isCamera: true))
        // Other makers' cards, whose RAW files Lutty would leave behind.
        for folder in ["100CANON", "100NIKON", "101_PANA", "MSDCF", "1000MSDCF"] {
            try FileManager.default.createDirectory(at: card.root.appending(path: "DCIM/\(folder)"), withIntermediateDirectories: true)
        }
        #expect(!CardVolumeSource.looksLikeCard(card.root))
        try FileManager.default.createDirectory(at: card.root.appending(path: "DCIM/101MSDCF"), withIntermediateDirectories: true)
        #expect(CardVolumeSource.looksLikeCard(card.root))
        // Before the person allowed removable volumes, only the camera itself says what it is.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: card.root.path)
        #expect(!CardVolumeSource.looksLikeCard(card.root) && CardVolumeSource.looksLikeCard(card.root, isCamera: true))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: card.root.path)

        #expect(CardVolumeSource.camera(vendor: 0x054C, product: "ILCE-7CM2") == "Sony A7C II")
        #expect(CardVolumeSource.camera(vendor: 0x054C, product: "ILCE-7M4") == "Sony ILCE-7M4")
        #expect(CardVolumeSource.camera(vendor: 0x054C, product: "MRW-G2") == nil)
        #expect(CardVolumeSource.camera(vendor: 0x05E3, product: "USB3.0 Card Reader") == nil)
        #expect(CardVolumeSource.camera(vendor: nil, product: nil) == nil)
    }
}
