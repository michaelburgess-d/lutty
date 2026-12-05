import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StyleBrushDefaultsTests {
    private func makeTempStore(_ name: String) throws -> SettingsStore {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-brush-defaults-test-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return SettingsStore(directory: dir)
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

    @Test func storeInitReadsDefaultsAndOverrides() throws {
        let store = try makeTempStore("overrides")
        #expect(StyleBrushDefaults(store: store) == .factory)

        try store.set(.double(0.115), for: StyleBrushDefaults.sizeKey)
        try store.set(.double(0.45), for: StyleBrushDefaults.hardnessKey)
        try store.set(.double(0.60), for: StyleBrushDefaults.featherKey)

        let loaded = StyleBrushDefaults(store: store)
        #expect(loaded == StyleBrushDefaults(size: 0.115, hardness: 0.45, feather: 0.60))
    }

    @Test func settingDefaultRemovesOverride() throws {
        let store = try makeTempStore("clear-override")
        try store.set(.double(0.08), for: StyleBrushDefaults.sizeKey)
        #expect(store.isOverridden(StyleBrushDefaults.sizeKey))

        let snappedDefault = StyleBrushDefaults.snap(0.050000000000000003)
        try store.set(.double(snappedDefault), for: StyleBrushDefaults.sizeKey)
        #expect(!store.isOverridden(StyleBrushDefaults.sizeKey))
        #expect(StyleBrushDefaults(store: store).size == StyleBrushDefaults.factory.size)
    }

    @Test func outOfRangeValuesAreRejected() throws {
        let store = try makeTempStore("range")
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
