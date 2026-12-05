import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AutoBiasStoreTests {
    @Test func atomicallyMergesAnArchiveAndKeepsOtherPreferences() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyAutoBias-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = AutoBiasStore(directory: folder.appending(path: "source"))
        let destination = AutoBiasStore(directory: folder.appending(path: "destination"))
        let archive = folder.appending(path: "my-auto.json")
        #expect(try destination.entries().isEmpty)

        let still = AutoBiasKey(profile: .display, kind: .still)
        let stillFallback = AutoBiasKey(kind: .still)
        let video = AutoBiasKey(kind: .video)
        let warmth = try AutoBias(offsets: [.warmth: 0.25])
        let shadow = try AutoBias(offsets: [.shadows: 0.5])
        try source.set([.init(key: still, offset: warmth, strength: 0.5), .init(key: stillFallback, offset: shadow)])
        try source.exportPreferences(to: archive)
        try destination.set([.init(key: still, offset: shadow), .init(key: video, offset: shadow)])
        try destination.importPreferences(from: archive)

        let entries = try destination.entries()
        let exact = AutoBiasStore.resolve(entries, profile: .display, kind: .still)
        #expect(try exact?.resolvedOffset()?.offsets == [.warmth: 0.125])
        #expect(AutoBiasStore.resolve(entries, profile: .cameraRaw, kind: .still)?.offset == shadow)
        #expect(AutoBiasStore.resolve(entries, profile: .appleLog, kind: .video)?.offset == shadow)

        let stored = destination.directory.appending(path: "offsets.json")
        let prior = try Data(contentsOf: stored)
        #expect(try object(prior)["version"] as? Int == 1)
        let duplicate = AutoBiasStore.Entry(key: still, offset: warmth)
        #expect(throws: LuttyError.self) { try destination.set([duplicate, duplicate]) }
        try Data(#"{"version":3,"entries":[]}"#.utf8).write(to: archive)
        #expect(throws: LuttyError.self) { try destination.importPreferences(from: archive) }
        #expect(try Data(contentsOf: stored) == prior)

        let removed = try #require(exact)
        try destination.remove(still)
        try destination.changeStrength(0.1, for: removed)
        #expect(try destination.entries().allSatisfy { $0.key != still })
    }

    @Test func legacyVersionOnePreferencesRemainCompatibleAndRejectMalformedOrMislabelledKeys() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyAutoBias-legacy-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = AutoBiasStore(directory: folder)
        let stored = folder.appending(path: "offsets.json")

        let legacyJSON = """
        {
          "entries": [
            {"key": {}, "offset": {"contrast": -0.125}, "strength": 1},
            {"key": {"kind": "still"}, "offset": {"shadows": 0.5}, "strength": 1},
            {"key": {"kind": "still", "profile": "display"}, "offset": {"warmth": 0.25}, "strength": 0.5}
          ],
          "version": 1
        }
        """
        try Data(legacyJSON.utf8).write(to: stored)

        let entries = try store.entries()
        #expect(entries.count == 3)
        #expect(entries.allSatisfy { $0.key.camera == nil })

        let iphone = try #require(AutoBiasCameraIdentity(make: "Apple", model: "iPhone 17 Pro"))
        #expect(try AutoBiasStore.resolve(entries, profile: .display, kind: .still)?.resolvedOffset()?.offsets == [.warmth: 0.125])
        #expect(try AutoBiasStore.resolve(entries, camera: iphone, profile: .display, kind: .still)?.resolvedOffset()?.offsets == [.warmth: 0.125])
        #expect(AutoBiasStore.resolve(entries, camera: iphone, profile: .cameraRaw, kind: .still)?.offset.offsets == [.shadows: 0.5])
        #expect(AutoBiasStore.resolve(entries, camera: iphone, profile: .appleLog, kind: .video)?.offset.offsets == [.contrast: -0.125])

        let archive = folder.appending(path: "exported.json")
        try store.exportPreferences(to: archive)
        let exported = try object(Data(contentsOf: archive))
        #expect(exported["version"] as? Int == 1)
        let exportedEntries = try #require(exported["entries"] as? [[String: Any]])
        #expect(exportedEntries.allSatisfy { ($0["key"] as? [String: Any])?["camera"] == nil })

        // Version 1 must reject mislabelled camera keys.
        let mislabelled = """
        {
          "version": 1,
          "entries": [
            {"key": {"camera": {"make": "Apple", "model": "iPhone 17 Pro"}, "kind": "video"}, "offset": {"warmth": 0.1}, "strength": 1}
          ]
        }
        """
        try Data(mislabelled.utf8).write(to: archive)
        #expect(throws: LuttyError.self) { try store.importPreferences(from: archive) }

        // Future version with unknown key fields reports a version error rather than corrupt JSON.
        let future = """
        {
          "version": 3,
          "entries": [
            {"key": {"lens": "24mm", "kind": "still"}, "offset": {"warmth": 0.1}, "strength": 1}
          ]
        }
        """
        try Data(future.utf8).write(to: archive)
        #expect(throws: LuttyError.self) { try store.importPreferences(from: archive) }

        let zeroVersion = #"{"version":0,"entries":[]}"#
        try Data(zeroVersion.utf8).write(to: archive)
        #expect(throws: LuttyError.self) { try store.importPreferences(from: archive) }

        // Unknown key fields and invalid camera objects fail decoding cleanly.
        for malformed in [
            #"{"version":2,"entries":[{"key":{"camra":{"make":"Apple"},"kind":"video"},"offset":{"warmth":0.1},"strength":1}]}"#,
            #"{"version":2,"entries":[{"key":{"camera":{},"kind":"video"},"offset":{"warmth":0.1},"strength":1}]}"#,
            #"{"version":2,"entries":[{"key":{"camera":{"make":"  "},"kind":"video"},"offset":{"warmth":0.1},"strength":1}]}"#,
            #"{"version":2,"entries":[{"key":{"camera":{"make":"Unknown","model":"iPhone 17 Pro"}},"offset":{"warmth":0.1},"strength":1}]}"#,
            #"{"version":2,"entries":[{"key":{"camera":{"make":"Apple","extra":"1"}},"offset":{"warmth":0.1},"strength":1}]}"#,
            #"{"version":2,"entries":[{"key":{"camera":{"make":"Apple\u0000","model":"iPhone 17 Pro"}},"offset":{"warmth":0.1},"strength":1}]}"#,
        ] {
            try Data(malformed.utf8).write(to: archive)
            #expect(throws: DecodingError.self) { try store.importPreferences(from: archive) }
        }
    }

    @Test func cameraIdentityNormalizesMakeModelAndMatchesPlan53MetadataReader() async throws {
        let apple = try #require(AutoBiasCameraIdentity(make: "  Apple  ", model: "iPhone   17\tPro\n"))
        let appleLower = try #require(AutoBiasCameraIdentity(make: "apple", model: "iphone 17 pro"))
        #expect(apple.make == "Apple" && apple.model == "iPhone 17 Pro")
        #expect(apple.displayName == "Apple iPhone 17 Pro")
        #expect(apple == appleLower)
        #expect(apple.hashValue == appleLower.hashValue)
        #expect(Set([apple, appleLower]).count == 1)

        let canon = try #require(AutoBiasCameraIdentity(make: "Canon", model: "Canon EOS R5"))
        #expect(canon.displayName == "Canon EOS R5")

        let makeOnly = try #require(AutoBiasCameraIdentity(make: "Apple"))
        let modelOnly = try #require(AutoBiasCameraIdentity(model: "iPhone 17 Pro"))
        #expect(makeOnly != apple && modelOnly != apple && makeOnly != modelOnly)

        #expect(AutoBiasCameraIdentity(make: nil, model: nil) == nil)
        #expect(AutoBiasCameraIdentity(make: "   ", model: "\n\t") == nil)
        #expect(AutoBiasCameraIdentity(make: "Unknown", model: "unknown") == nil)
        #expect(AutoBiasCameraIdentity(make: "Apple\u{0000}", model: "iPhone 17 Pro") == nil)

        var metadata = MediaMetadata()
        metadata.make = "SONY"
        metadata.model = "ILCE-7M4"
        let sony = try #require(AutoBiasCameraIdentity(metadata: metadata))
        #expect(sony == AutoBiasCameraIdentity(make: "Sony", model: "ilce-7m4"))
        #expect(AutoBiasKey.preferred(metadata: metadata, profile: .slog3Cine, kind: .video) == AutoBiasKey(camera: sony, kind: .video))
        #expect(AutoBiasKey.preferred(metadata: MediaMetadata(), profile: .slog3Cine, kind: .video) == AutoBiasKey(profile: .slog3Cine, kind: .video))

        // End-to-end check with Plan 53's MediaMetadataReader on generated stills.
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyAutoBias-reader-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let taggedFile = folder.appending(path: "tagged.jpg")
        let untaggedFile = folder.appending(path: "untagged.jpg")
        try writeStill(taggedFile, make: "Apple", model: "iPhone 17 Pro")
        try writeStill(untaggedFile)

        let taggedMetadata = try await MediaMetadataReader.read(taggedFile)
        let untaggedMetadata = try await MediaMetadataReader.read(untaggedFile)
        #expect(AutoBiasCameraIdentity(metadata: taggedMetadata) == apple)
        #expect(AutoBiasCameraIdentity(metadata: untaggedMetadata) == nil)

        let cameraBias = try AutoBias(offsets: [.warmth: 0.2])
        let profileBias = try AutoBias(offsets: [.contrast: -0.1])
        let entries = [
            AutoBiasStore.Entry(key: AutoBiasKey(camera: apple, kind: .still), offset: cameraBias),
            AutoBiasStore.Entry(key: AutoBiasKey(profile: .display, kind: .still), offset: profileBias),
        ]
        #expect(AutoBiasStore.resolve(entries, metadata: taggedMetadata, profile: .display, kind: .still)?.offset == cameraBias)
        #expect(AutoBiasStore.resolve(entries, metadata: untaggedMetadata, profile: .display, kind: .still)?.offset == profileBias)
    }

    @Test func resolvesDeterministicFallbackAndIsolatesCamerasAndKinds() throws {
        let iphone = try #require(AutoBiasCameraIdentity(make: "Apple", model: "iPhone 17 Pro"))
        let sony = try #require(AutoBiasCameraIdentity(make: "SONY", model: "ILCE-7M4"))
        let fuji = try #require(AutoBiasCameraIdentity(make: "FUJIFILM", model: "X-T5"))

        let camProfileKind = try AutoBias(offsets: [.exposure: 0.25])
        let camKind = try AutoBias(offsets: [.warmth: 0.2])
        let camProfile = try AutoBias(offsets: [.tint: 0.15])
        let camOnly = try AutoBias(offsets: [.shadows: 0.1])
        let sonyVideo = try AutoBias(offsets: [.contrast: -0.2])
        let profileKind = try AutoBias(offsets: [.saturation: 0.125])
        let profileOnly = try AutoBias(offsets: [.vibrance: 0.125])
        let kindOnly = try AutoBias(offsets: [.highlights: -0.1])
        let global = try AutoBias(offsets: [.blackPoint: 0.05])

        let fullEntries: [AutoBiasStore.Entry] = [
            .init(key: AutoBiasKey(), offset: global),
            .init(key: AutoBiasKey(kind: .video), offset: kindOnly),
            .init(key: AutoBiasKey(profile: .appleLog), offset: profileOnly),
            .init(key: AutoBiasKey(profile: .appleLog, kind: .video), offset: profileKind),
            .init(key: AutoBiasKey(camera: sony, kind: .video), offset: sonyVideo),
            .init(key: AutoBiasKey(camera: iphone), offset: camOnly),
            .init(key: AutoBiasKey(camera: iphone, profile: .slog3Cine), offset: camProfile),
            .init(key: AutoBiasKey(camera: iphone, kind: .video), offset: camKind),
            .init(key: AutoBiasKey(camera: iphone, profile: .appleLog, kind: .video), offset: camProfileKind),
        ]

        // Entry order never affects resolution.
        for candidateList in [fullEntries, Array(fullEntries.reversed())] {
            #expect(AutoBiasStore.resolve(candidateList, camera: iphone, profile: .appleLog, kind: .video)?.offset == camProfileKind)
            #expect(AutoBiasStore.resolve(candidateList, camera: iphone, profile: .display, kind: .video)?.offset == camKind)
            #expect(AutoBiasStore.resolve(candidateList, camera: iphone, profile: .slog3Cine, kind: .still)?.offset == camProfile)
            #expect(AutoBiasStore.resolve(candidateList, camera: iphone, profile: .display, kind: .still)?.offset == camOnly)
            #expect(AutoBiasStore.resolve(candidateList, camera: sony, profile: .appleLog, kind: .video)?.offset == sonyVideo)
            // Legacy lookup never leaks camera-specific entries.
            #expect(AutoBiasStore.resolve(candidateList, profile: .appleLog, kind: .video)?.offset == profileKind)
            #expect(AutoBiasStore.resolve(candidateList, camera: nil, profile: .appleLog, kind: .video)?.offset == profileKind)
        }

        // Core Plan 92 fallback ladder: camera+kind > profile+kind > profile > kind > global.
        let ladder: [AutoBiasStore.Entry] = [
            .init(key: AutoBiasKey(), offset: global),
            .init(key: AutoBiasKey(kind: .video), offset: kindOnly),
            .init(key: AutoBiasKey(profile: .appleLog), offset: profileOnly),
            .init(key: AutoBiasKey(profile: .appleLog, kind: .video), offset: profileKind),
            .init(key: AutoBiasKey(camera: iphone, kind: .video), offset: camKind),
            .init(key: AutoBiasKey(camera: sony, kind: .video), offset: sonyVideo),
        ]
        #expect(AutoBiasStore.resolve(ladder, camera: iphone, profile: .appleLog, kind: .video)?.offset == camKind)
        // Camera+video stays isolated from stills on the same camera.
        #expect(AutoBiasStore.resolve(ladder, camera: iphone, profile: .display, kind: .still)?.offset == global)
        // Another camera stays isolated from iPhone and Sony and falls through profile+kind > profile > kind > global.
        #expect(AutoBiasStore.resolve(ladder, camera: fuji, profile: .appleLog, kind: .video)?.offset == profileKind)
        #expect(AutoBiasStore.resolve(ladder, camera: fuji, profile: .appleLog, kind: .still)?.offset == profileOnly)
        #expect(AutoBiasStore.resolve(ladder, camera: fuji, profile: .slog3Cine, kind: .video)?.offset == kindOnly)
        #expect(AutoBiasStore.resolve(ladder, camera: fuji, profile: .cameraRaw, kind: .still)?.offset == global)

        // A muted (strength 0) camera preset wins resolution and resolves to nil rather than leaking a fallback.
        let muted: [AutoBiasStore.Entry] = [
            .init(key: AutoBiasKey(camera: iphone, kind: .video), offset: camKind, strength: 0),
            .init(key: AutoBiasKey(profile: .appleLog, kind: .video), offset: profileKind),
        ]
        let matched = try #require(AutoBiasStore.resolve(muted, camera: iphone, profile: .appleLog, kind: .video))
        #expect(matched.key == AutoBiasKey(camera: iphone, kind: .video))
        #expect(try matched.resolvedOffset() == nil)

        // Camera identity matches (canonicalMake, canonicalModel) strictly without stepping down
        // from (make, model) to (make, nil) or (nil, model).
        let makeOnly = try #require(AutoBiasCameraIdentity(make: "Apple"))
        let modelOnly = try #require(AutoBiasCameraIdentity(model: "iPhone 17 Pro"))
        let makeOnlyBias = try AutoBias(offsets: [.brilliance: 0.15])
        let modelOnlyBias = try AutoBias(offsets: [.vibrance: 0.25])
        let camStillBias = try AutoBias(offsets: [.exposure: -0.15])
        let strictCameraEntries: [AutoBiasStore.Entry] = [
            .init(key: AutoBiasKey(camera: makeOnly, kind: .video), offset: makeOnlyBias),
            .init(key: AutoBiasKey(camera: modelOnly, kind: .video), offset: modelOnlyBias),
            .init(key: AutoBiasKey(profile: .appleLog, kind: .video), offset: profileKind),
            .init(key: AutoBiasKey(camera: iphone, kind: .still), offset: camStillBias),
        ]
        #expect(
            AutoBiasStore.resolve(strictCameraEntries, camera: iphone, profile: .appleLog, kind: .video)?.key
                == AutoBiasKey(profile: .appleLog, kind: .video)
        )
        #expect(AutoBiasStore.resolve(strictCameraEntries, camera: iphone, profile: .appleLog, kind: .video)?.offset == profileKind)
        #expect(
            AutoBiasStore.resolve(strictCameraEntries, camera: makeOnly, profile: .appleLog, kind: .video)?.key
                == AutoBiasKey(camera: makeOnly, kind: .video)
        )
        #expect(AutoBiasStore.resolve(strictCameraEntries, camera: makeOnly, profile: .appleLog, kind: .video)?.offset == makeOnlyBias)
        #expect(AutoBiasStore.resolve(strictCameraEntries, camera: makeOnly, profile: .display, kind: .still) == nil)
        #expect(
            AutoBiasStore.resolve(strictCameraEntries, camera: modelOnly, profile: .appleLog, kind: .video)?.key
                == AutoBiasKey(camera: modelOnly, kind: .video)
        )
        #expect(AutoBiasStore.resolve(strictCameraEntries, camera: modelOnly, profile: .appleLog, kind: .video)?.offset == modelOnlyBias)
        #expect(AutoBiasStore.resolve(strictCameraEntries, camera: modelOnly, profile: .display, kind: .still) == nil)
    }

    @Test func persistsVersionTwoCameraEntriesMergesWithLegacyAndDowngradesWhenRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyAutoBias-v2-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let storeA = AutoBiasStore(directory: folder.appending(path: "store-a"))
        let storeB = AutoBiasStore(directory: folder.appending(path: "store-b"))
        let archiveV2 = folder.appending(path: "v2.json")
        let archiveV1 = folder.appending(path: "v1.json")

        let iphone = try #require(AutoBiasCameraIdentity(make: "Apple", model: "iPhone 17 Pro"))
        let iphoneLower = try #require(AutoBiasCameraIdentity(make: "apple", model: "iPhone  17 Pro"))
        let sony = try #require(AutoBiasCameraIdentity(make: "SONY", model: "ILCE-7M4"))
        let warmth = try AutoBias(offsets: [.warmth: 0.25])
        let contrast = try AutoBias(offsets: [.contrast: -0.25])
        let shadows = try AutoBias(offsets: [.shadows: 0.5])

        let legacyKey = AutoBiasKey(profile: .display, kind: .still)
        let iphoneKey = AutoBiasKey(camera: iphone, kind: .video)
        let sonyKey = AutoBiasKey(camera: sony, kind: .still)

        // Start as version 1, then upgrade to version 2 when adding camera entries.
        try storeA.set(.init(key: legacyKey, offset: shadows))
        let storedA = storeA.directory.appending(path: "offsets.json")
        #expect(try object(Data(contentsOf: storedA))["version"] as? Int == 1)

        try storeA.set([.init(key: sonyKey, offset: contrast), .init(key: iphoneKey, offset: warmth)])
        let dataA = try Data(contentsOf: storedA)
        #expect(try object(dataA)["version"] as? Int == 2)

        // Same entries inserted in reverse order produce byte-identical JSON.
        try storeB.set([.init(key: iphoneKey, offset: warmth), .init(key: legacyKey, offset: shadows), .init(key: sonyKey, offset: contrast)])
        #expect(try Data(contentsOf: storeB.directory.appending(path: "offsets.json")) == dataA)

        // Case/whitespace-equivalent camera keys are treated as duplicates in one batch,
        // and replace in place across updates.
        #expect(throws: LuttyError.self) {
            try storeA.set([
                .init(key: AutoBiasKey(camera: iphone, kind: .video), offset: warmth),
                .init(key: AutoBiasKey(camera: iphoneLower, kind: .video), offset: contrast),
            ])
        }
        try storeA.set(.init(key: AutoBiasKey(camera: iphoneLower, kind: .video), offset: contrast))
        #expect(try storeA.entries().count == 3)
        #expect(try AutoBiasStore.resolve(storeA.entries(), camera: iphone, profile: .appleLog, kind: .video)?.offset == contrast)

        // Strength updates and removal match canonically.
        let currentIPhone = try #require(AutoBiasStore.resolve(try storeA.entries(), camera: iphone, profile: .appleLog, kind: .video))
        try storeA.changeStrength(0.5, for: currentIPhone)
        #expect(try AutoBiasStore.resolve(storeA.entries(), camera: iphone, profile: .appleLog, kind: .video)?.resolvedOffset()?.offsets == [.contrast: -0.125])

        // Export v2 and import into a fresh v1 store, then import a v1 archive into the v2 store.
        try storeA.exportPreferences(to: archiveV2)
        let legacyOnlyStore = AutoBiasStore(directory: folder.appending(path: "legacy-only"))
        let globalKey = AutoBiasKey()
        try legacyOnlyStore.set(.init(key: globalKey, offset: warmth))
        try legacyOnlyStore.exportPreferences(to: archiveV1)
        #expect(try object(Data(contentsOf: archiveV1))["version"] as? Int == 1)

        try legacyOnlyStore.importPreferences(from: archiveV2)
        #expect(try legacyOnlyStore.entries().count == 4)
        #expect(try object(Data(contentsOf: legacyOnlyStore.directory.appending(path: "offsets.json")))["version"] as? Int == 2)

        try storeA.importPreferences(from: archiveV1)
        #expect(try AutoBiasStore.resolve(storeA.entries(), camera: iphone, profile: .appleLog, kind: .video)?.key == iphoneKey)
        #expect(try AutoBiasStore.resolve(storeA.entries(), profile: .cameraRaw, kind: .still)?.key == globalKey)

        // Removing all camera keys downgrades stored format back to version 1.
        try storeA.remove(AutoBiasKey(camera: iphoneLower, kind: .video))
        try storeA.remove(sonyKey)
        #expect(try storeA.entries().allSatisfy { $0.key.camera == nil })
        #expect(try object(Data(contentsOf: storedA))["version"] as? Int == 1)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func writeStill(_ file: URL, make: String? = nil, model: String? = nil) throws {
        let context = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try #require(context.makeImage())
        var tiff: [CFString: Any] = [:]
        if let make { tiff[kCGImagePropertyTIFFMake] = make }
        if let model { tiff[kCGImagePropertyTIFFModel] = model }
        let properties: [CFString: Any] = tiff.isEmpty ? [:] : [kCGImagePropertyTIFFDictionary: tiff]
        let destination = try #require(CGImageDestinationCreateWithURL(
            file as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
}
