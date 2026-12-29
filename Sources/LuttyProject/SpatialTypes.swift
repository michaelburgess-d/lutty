#if os(macOS)
import Foundation
import LuttyCore

public struct SpatialView: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var url: URL
    public var included = true
    public var reason: String?
    public var group: UUID?
    public var sharpness: Double?
    public var metadata: [String: String] = [:]
    public init(url: URL, id: UUID = UUID()) { self.url = url; self.id = id }
}

public struct SpatialSession: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var name: String
    public var views: [SpatialView]
    public var warnings: [String] = []
    public var widthMetres: Double?
    public var artifactID: UUID?
    public var movie: SpatialMovie?
    public var mask = true
    public init(name: String, views: [SpatialView]) { self.name = name; self.views = views }
    public var inputs: [URL] { views.filter(\.included).map(\.url) }
}

public enum SpatialPreset: String, CaseIterable, Codable, Sendable {
    case glb, html, website, game, exploration, assets
}
#endif
