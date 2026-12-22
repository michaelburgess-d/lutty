import Foundation

package extension Cube {
    /// Identifies what table-LUT parsing produces for the same bytes. It changes with every parser change.
    static var tableParserVersion: Int { LUTParseCache.parserVersion }

    /// True for a style whose look depends on nothing but its own file, unlike a preset that can reference LUTs.
    static func isTable(_ file: URL) -> Bool { tableExtensions.contains(file.pathExtension.lowercased()) }
}
