import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StyleBrushDefaultsTests {
    private func makeTempStore(_ name: String) throws -> (store: SettingsStore, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-brush-defaults-test-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (SettingsStore(directory: dir), dir)
    }

    @Test func factoryMatchesRegistryDefaults() throws {
        let sizeDescriptor = try #require(SettingsRegistry.descriptor(for: StyleBrushDefaults.sizeKey))
        let hardnessDescriptor = try #require(SettingsRegistry.descriptor(for: StyleBrushDefaults.hardnessKey))
        let featherDescriptor = try #require(SettingsRegistry.descriptor(for: StyleBrushDefaults.featherKey))

        #expect(sizeDescriptor.defaultValue == .double(StyleBrushDefaults.factory.size))
        #expect(hardnessDescriptor.defaultValue == .double(StyleBrushDefaults.factory.hardness))
        #expect(featherDescriptor.defaultValue == .double(StyleBrushDefaults.factory.feather))
        #expect(StyleBrushDefaults.factory == StyleBrushDefaults(size: 0.05, hardness: 0.75, feather: 0.20))
    }

    @Test func initClampsOutOfRangeAndFallsBackForNonFiniteValues() {
        let low = StyleBrushDefaults(size: 0.001, hardness: -0.25, feather: -0.5)
        #expect(low == StyleBrushDefaults(size: 0.005, hardness: 0, feather: 0))

        let high = StyleBrushDefaults(size: 0.5, hardness: 1.5, feather: 2.0)
        #expect(high == StyleBrushDefaults(size: 0.2, hardness: 1, feather: 1))

        let nanDefaults = StyleBrushDefaults(size: .nan, hardness: .nan, feather: .nan)
        #expect(nanDefaults == .factory)

        let posInfDefaults = StyleBrushDefaults(size: .infinity, hardness: .infinity, feather: .infinity)
        #expect(posInfDefaults == .factory)

        let negInfDefaults = StyleBrushDefaults(size: -.infinity, hardness: -.infinity, feather: -.infinity)
        #expect(negInfDefaults == .factory)
    }

    @Test func strokeDefaultHardnessRemainsUnchanged() {
        let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.05)
        #expect(stroke.hardness == 0.8)
    }

    @Test func storeInitReadsDefaultsAndOverrides() throws {
        let (store, dir) = try makeTempStore("overrides")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(StyleBrushDefaults(store: store) == .factory)

        try store.set(.double(0.115), for: StyleBrushDefaults.sizeKey)
        try store.set(.double(0.45), for: StyleBrushDefaults.hardnessKey)
        try store.set(.double(0.60), for: StyleBrushDefaults.featherKey)

        let loaded = StyleBrushDefaults(store: store)
        #expect(loaded == StyleBrushDefaults(size: 0.115, hardness: 0.45, feather: 0.60))
    }

    @Test func settingDefaultRemovesOverride() throws {
        let (store, dir) = try makeTempStore("clear-override")
        defer { try? FileManager.default.removeItem(at: dir) }
        try store.set(.double(0.08), for: StyleBrushDefaults.sizeKey)
        try store.set(.double(0.40), for: StyleBrushDefaults.hardnessKey)
        try store.set(.double(0.55), for: StyleBrushDefaults.featherKey)
        #expect(store.isOverridden(StyleBrushDefaults.sizeKey))
        #expect(store.isOverridden(StyleBrushDefaults.hardnessKey))
        #expect(store.isOverridden(StyleBrushDefaults.featherKey))

        let snappedSize = StyleBrushDefaults.snap(0.050000000000000003)
        try store.set(.double(snappedSize), for: StyleBrushDefaults.sizeKey)
        #expect(!store.isOverridden(StyleBrushDefaults.sizeKey))
        #expect(StyleBrushDefaults(store: store).size == StyleBrushDefaults.factory.size)

        let snappedHardness = StyleBrushDefaults.snap(0.7499999999999999)
        try store.set(.double(snappedHardness), for: StyleBrushDefaults.hardnessKey)
        #expect(!store.isOverridden(StyleBrushDefaults.hardnessKey))
        #expect(StyleBrushDefaults(store: store).hardness == StyleBrushDefaults.factory.hardness)

        let snappedFeather = StyleBrushDefaults.snap(0.20000000000000004)
        try store.set(.double(snappedFeather), for: StyleBrushDefaults.featherKey)
        #expect(!store.isOverridden(StyleBrushDefaults.featherKey))
        #expect(StyleBrushDefaults(store: store).feather == StyleBrushDefaults.factory.feather)

        // Batch reset clears all three brush default overrides at once.
        try store.set(.double(0.11), for: StyleBrushDefaults.sizeKey)
        try store.set(.double(0.35), for: StyleBrushDefaults.hardnessKey)
        try store.set(.double(0.50), for: StyleBrushDefaults.featherKey)
        let resetKeys = try store.reset(keys: StyleBrushDefaults.allKeys)
        #expect(Set(resetKeys) == Set(StyleBrushDefaults.allKeys))
        #expect(StyleBrushDefaults.allKeys.allSatisfy { !store.isOverridden($0) })
        #expect(StyleBrushDefaults(store: store) == .factory)
    }

    @Test func outOfRangeValuesAreRejected() throws {
        let (store, dir) = try makeTempStore("range")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: Error.self) {
            try store.set(.double(0.001), for: StyleBrushDefaults.sizeKey)
        }
        #expect(throws: Error.self) {
            try store.set(.double(0.5), for: StyleBrushDefaults.sizeKey)
        }
        #expect(throws: Error.self) {
            try store.set(.double(-0.1), for: StyleBrushDefaults.hardnessKey)
        }
        #expect(throws: Error.self) {
            try store.set(.double(1.2), for: StyleBrushDefaults.hardnessKey)
        }
        #expect(throws: Error.self) {
            try store.set(.double(-0.05), for: StyleBrushDefaults.featherKey)
        }
        #expect(throws: Error.self) {
            try store.set(.double(1.5), for: StyleBrushDefaults.featherKey)
        }
        #expect(throws: Error.self) {
            try store.set(.double(.nan), for: StyleBrushDefaults.sizeKey)
        }
        #expect(StyleBrushDefaults(store: store) == .factory)
    }

    @Test func snapClearsFloatingPointDrift() {
        #expect(StyleBrushDefaults.snap(0.050000000000000003) == 0.05)
        #expect(StyleBrushDefaults.snap(0.7499999999999999) == 0.75)
        #expect(StyleBrushDefaults.snap(0.20000000000000004) == 0.20)
        #expect(StyleBrushDefaults.snap(0.005000000000000001) == 0.005)

        let zero = StyleBrushDefaults.snap(-0.0001)
        #expect(zero == 0)
        #expect(zero.sign == .plus)

        #expect(StyleBrushDefaults.snap(.nan).isNaN)
        #expect(StyleBrushDefaults.snap(.infinity) == .infinity)
        #expect(StyleBrushDefaults.snap(-.infinity) == -.infinity)
    }

    @Test func rebaseFollowsUntouchedAndPreservesMovedValues() {
        // Exact match follows new default.
        #expect(StyleBrushDefaults.rebase(0.05, from: 0.05, to: 0.08) == 0.08)

        // Tiny floating-point drift (< 1e-9) still follows new default.
        #expect(StyleBrushDefaults.rebase(0.05 + 1e-12, from: 0.05, to: 0.09) == 0.09)
        #expect(StyleBrushDefaults.rebase(0.75 - 5e-10, from: 0.75, to: 0.50) == 0.50)

        // Manually moved values are preserved.
        #expect(StyleBrushDefaults.rebase(0.12, from: 0.05, to: 0.08) == 0.12)
        #expect(StyleBrushDefaults.rebase(0.05 + 1e-6, from: 0.05, to: 0.08) == 0.05 + 1e-6)
    }
}
