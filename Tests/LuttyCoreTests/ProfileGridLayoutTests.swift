import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProfileGridLayoutTests {
    @Test func threeColumnGeometryAndAspectRatios() {
        let counts = [0, 1, 2, 3, 7, 9, 15]
        let available = CGSize(width: 900, height: 700)

        for aspect in ProfileGridAspect.allCases {
            for count in counts {
                let layout = ProfileGridLayout(in: available, itemCount: count, aspect: aspect)
                #expect(layout.columns == 3)
                #expect(layout.gutter == ProfileGridLayout.defaultGutter)
                let expectedRows = count == 0 ? 0 : (count + 2) / 3
                #expect(layout.rows == expectedRows)
                #expect(layout.cells.count == count)

                // Max column width cap: 3 * 240 + 2 * 2 = 724
                let expectedGridWidth: CGFloat = 3 * ProfileGridLayout.maxColumnWidth + 2 * ProfileGridLayout.defaultGutter
                #expect(abs(layout.gridFrame.width - expectedGridWidth) < 1e-6)
                #expect(abs(layout.gridFrame.minX - (available.width - expectedGridWidth) / 2) < 1e-6)
                #expect(abs(layout.cellSize.width - ProfileGridLayout.maxColumnWidth) < 1e-6)
                #expect(abs(layout.cellSize.height - ProfileGridLayout.maxColumnWidth / CGFloat(aspect.ratio)) < 1e-4)

                if count == 0 {
                    #expect(layout.contentHeight == 0)
                } else {
                    for index in 0..<count {
                        let cell = layout.cells[index]
                        let row = index / 3
                        let col = index % 3
                        let expectedX = layout.gridFrame.minX + CGFloat(col) * (layout.cellSize.width + layout.gutter)
                        let expectedY = CGFloat(row) * (layout.cellSize.height + layout.gutter)
                        #expect(abs(cell.minX - expectedX) < 1e-5)
                        #expect(abs(cell.minY - expectedY) < 1e-5)
                        #expect(abs(cell.width - layout.cellSize.width) < 1e-5)
                        #expect(abs(cell.height - layout.cellSize.height) < 1e-5)
                    }
                    let last = layout.cells.last!
                    #expect(abs(layout.contentHeight - last.maxY) < 1e-4)
                }
            }
        }

        // Narrower viewport scales column width down cleanly without exceeding available width
        let narrow = ProfileGridLayout(in: CGSize(width: 304, height: 600), itemCount: 4, aspect: .threeByFour)
        #expect(abs(narrow.cellSize.width - 100) < 1e-5)
        #expect(abs(narrow.gridFrame.minX - 0) < 1e-5)

        // Degenerate / non-finite sizes produce zero cells and zero height safely
        let degenerate = ProfileGridLayout(in: CGSize(width: CGFloat.nan, height: -10), itemCount: 5, aspect: .square)
        #expect(degenerate.cells.isEmpty)
        #expect(degenerate.contentHeight == 0)
    }

    @Test func deterministicOrderingAndReordering() {
        let a = URL(fileURLWithPath: "/tmp/a.jpg")
        let b = URL(fileURLWithPath: "/tmp/b.jpg")
        let c = URL(fileURLWithPath: "/tmp/c.jpg")
        let d = URL(fileURLWithPath: "/tmp/d.jpg")
        let ghost = URL(fileURLWithPath: "/tmp/missing.jpg")

        // Nil or empty custom order keeps library order
        #expect(ProfileGridLayout.ordered([a, b, c], customOrder: nil) == [a, b, c])
        #expect(ProfileGridLayout.ordered([a, b, c], customOrder: []) == [a, b, c])

        // Custom order preserves known files, drops missing files, appends newly added files at the end
        let ordered = ProfileGridLayout.ordered(
            [a, b, c, d],
            customOrder: [c.path, ghost.path, a.path]
        )
        #expect(ordered == [c, a, b, d])

        // Deterministic reorder helper moves source before destination
        #expect(ProfileGridLayout.reorder([a, b, c, d], moving: d, before: b) == [a, d, b, c])
        #expect(ProfileGridLayout.reorder([a, b, c, d], moving: a, before: c) == [b, a, c, d])
        #expect(ProfileGridLayout.reorder([a, b, c], moving: b, before: b) == [a, b, c])

        // Duplicate and unstandardized paths in ordered()
        let unstdB = URL(fileURLWithPath: "/tmp/./sub/../b.jpg")
        let orderedDedup = ProfileGridLayout.ordered(
            [a, b, b, c],
            customOrder: [unstdB.path, b.path, "/tmp/./c.jpg"]
        )
        #expect(orderedDedup == [b, c, a])

        // ProfileGridLayout.move allows moving any earlier tile to the last slot and forward-by-1
        #expect(ProfileGridLayout.move([a, b, c, d], from: a, to: d) == [b, c, d, a])
        #expect(ProfileGridLayout.move([a, b, c, d], from: a, to: b) == [b, a, c, d])
        #expect(ProfileGridLayout.move([a, b, c, d], from: b, to: d) == [a, c, d, b])
        #expect(ProfileGridLayout.move([a, b, c, d], from: d, to: b) == [a, d, b, c])
        #expect(ProfileGridLayout.move([a, b, c], from: b, to: b) == [a, b, c])
        #expect(ProfileGridLayout.move([a, b, c], from: ghost, to: b) == [a, b, c])
    }

    @Test func multiPreviewCellProfileGridUncroppedVsCroppedAndOffsetPixels() throws {
        // Synthesize a 9:16 vertical image (72x128) with 3 horizontal color bands:
        // Top band (y-down 0..<32) = RED, middle (32..<96) = GREEN, bottom (96..<128) = BLUE.
        let srcW = 72
        let srcH = 128
        var bytes = [UInt8](repeating: 0, count: srcW * srcH * 4)
        for y in 0..<srcH {
            let rgb: (UInt8, UInt8, UInt8) = y < 32 ? (230, 20, 20) : (y < 96 ? (20, 230, 20) : (20, 20, 230))
            for x in 0..<srcW {
                let idx = (y * srcW + x) * 4
                bytes[idx] = rgb.0
                bytes[idx + 1] = rgb.1
                bytes[idx + 2] = rgb.2
                bytes[idx + 3] = 255
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let srcCG = try #require(CGImage(
            width: srcW, height: srcH, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: srcW * 4, space: GradeEngine.sRGB,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let source = CIImage(cgImage: srcCG)
        let engine = GradeEngine()
        let cellSize = CGSize(width: 90, height: 120) // 3:4 cell

        func samplePixel(_ cg: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8) {
            var buf = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let ctx = try #require(CGContext(
                data: &buf, width: cg.width, height: cg.height,
                bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            let idx = (y * cg.width + x) * 4
            return (buf[idx], buf[idx + 1], buf[idx + 2])
        }

        // Compare mode (profileGridAspect == nil) letterboxes 9:16 inside 3:4 with black pillarbox edges
        let compareCG = try #require(MultiPreviewCell.cgImage(
            for: .init(source: source, grade: Grade(), time: nil, size: cellSize, profileGridAspect: nil),
            using: engine
        ))
        let compareEdge = try samplePixel(compareCG, x: 2, y: 60)
        #expect(compareEdge.r < 10 && compareEdge.g < 10 && compareEdge.b < 10)

        // Profile Grid mode (profileGridAspect == .threeByFour) fills the 3:4 cell with no black pillarbox
        let gridCenterCG = try #require(MultiPreviewCell.cgImage(
            for: .init(source: source, grade: Grade(), time: nil, size: cellSize,
                       profileGridAspect: .threeByFour, profileGridOffset: 0),
            using: engine
        ))
        let gridEdge = try samplePixel(gridCenterCG, x: 2, y: 60)
        #expect(gridEdge.g > 150)

        // profileGridOffset == +1 (top in y-up) includes the top RED band and crops off the bottom BLUE band
        let gridTopCG = try #require(MultiPreviewCell.cgImage(
            for: .init(source: source, grade: Grade(), time: nil, size: cellSize,
                       profileGridAspect: .threeByFour, profileGridOffset: 1.0),
            using: engine
        ))
        let topOfTopCrop = try samplePixel(gridTopCG, x: 45, y: 6)
        let bottomOfTopCrop = try samplePixel(gridTopCG, x: 45, y: 114)
        #expect(topOfTopCrop.r > 180 && topOfTopCrop.g < 80)
        #expect(bottomOfTopCrop.g > 180 && bottomOfTopCrop.b < 80)

        // profileGridOffset == -1 (bottom in y-up) crops off the top RED band and includes the bottom BLUE band
        let gridBottomCG = try #require(MultiPreviewCell.cgImage(
            for: .init(source: source, grade: Grade(), time: nil, size: cellSize,
                       profileGridAspect: .threeByFour, profileGridOffset: -1.0),
            using: engine
        ))
        let topOfBottomCrop = try samplePixel(gridBottomCG, x: 45, y: 6)
        let bottomOfBottomCrop = try samplePixel(gridBottomCG, x: 45, y: 114)
        #expect(topOfBottomCrop.g > 180 && topOfBottomCrop.r < 80)
        #expect(bottomOfBottomCrop.b > 180 && bottomOfBottomCrop.g < 80)
    }

    @Test func layoutPreferencesProfileGridRoundTripCompatAndReset() throws {
        var prefs = LayoutPreferences()
        #expect(prefs.multiStyle == .compare)
        #expect(prefs.profileGridAspect == .threeByFour)

        prefs.setMultiStyle(.profileGrid)
        prefs.setProfileGridAspect(.fourByFive)
        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(LayoutPreferences.self, from: data)
        #expect(decoded.multiStyle == .profileGrid)
        #expect(decoded.profileGridAspect == .fourByFive)

        prefs.toggleProfileGrid()
        #expect(prefs.multiStyle == .compare)
        prefs.toggleProfileGrid()
        #expect(prefs.multiStyle == .profileGrid)

        // Reset restores defaults
        prefs.reset()
        #expect(prefs.multiStyle == .compare)
        #expect(prefs.profileGridAspect == .threeByFour)

        // Legacy JSON missing multiStyle and profileGridAspect decodes cleanly with defaults
        let legacyJSON = Data(#"{"selector":"strip","lanes":true,"inspector":true}"#.utf8)
        let legacy = try JSONDecoder().decode(LayoutPreferences.self, from: legacyJSON)
        #expect(legacy.multiStyle == .compare)
        #expect(legacy.profileGridAspect == .threeByFour)
    }
}
