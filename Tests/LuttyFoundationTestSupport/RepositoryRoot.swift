import Foundation

/// The checkout being tested, for its samples and inventories. SwiftPM runs tests from the package folder.
/// Don't use `#filePath` for this: the shared compile cache replaces the checkout's path with a placeholder.
public let repositoryRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
