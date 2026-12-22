import Foundation
import os

/// Stable identifier for a compile-time feature plugin built on top of `LuttyFoundation` and `LuttyCore`.
public struct LuttyPluginID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public var description: String { rawValue }

    public static let generation = LuttyPluginID(rawValue: "lutty.plugin.generation")
    public static let record = LuttyPluginID(rawValue: "lutty.plugin.record")
    public static let timeline = LuttyPluginID(rawValue: "lutty.plugin.timeline")
    public static let camera = LuttyPluginID(rawValue: "lutty.plugin.camera")
}

/// Capabilities that a feature plugin can contribute to host applications (`LuttyApp`, `LuttyCLI`).
public enum LuttyPluginCapability: String, Hashable, Codable, CaseIterable, Sendable {
    case inspectorPanel
    case stageCanvas
    case cliCommands
    case automationSteps
    case settingsGroup
    case backgroundJobs
    case mediaCapture
    case exportPipeline
    case aiProvider
}

/// Static metadata describing a feature plugin's identity, declared surface areas, and module dependencies.
public struct LuttyPluginDescriptor: Hashable, Codable, Sendable {
    public let id: LuttyPluginID
    public let displayName: String
    public let summary: String
    public let capabilities: Set<LuttyPluginCapability>
    public let settingsPrefixes: [String]
    public let cliCommandPrefixes: [String]
    public let dependsOn: [LuttyPluginID]

    public init(
        id: LuttyPluginID,
        displayName: String,
        summary: String,
        capabilities: Set<LuttyPluginCapability>,
        settingsPrefixes: [String] = [],
        cliCommandPrefixes: [String] = [],
        dependsOn: [LuttyPluginID] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.summary = summary
        self.capabilities = capabilities
        self.settingsPrefixes = settingsPrefixes
        self.cliCommandPrefixes = cliCommandPrefixes
        self.dependsOn = dependsOn
    }
}

/// Contract implemented by every compile-time feature plugin module sitting on top of `LuttyCore`.
///
/// Built-in features (`LuttyGeneration`, `LuttyRecord`, `LuttyTimeline`, and future plugins) conform
/// to `LuttyFeaturePlugin` so host apps (`LuttyApp`, `LuttyCLI`) can discover, validate, and inspect
/// feature capabilities through a uniform registry without introducing circular dependencies in `LuttyCore`.
public protocol LuttyFeaturePlugin: Sendable {
    static var descriptor: LuttyPluginDescriptor { get }
}

/// Errors reported when validating a set of registered feature plugins.
public enum LuttyPluginRegistryError: Error, Equatable, LocalizedError, Sendable {
    case duplicatePluginID(LuttyPluginID)
    case missingDependency(plugin: LuttyPluginID, dependency: LuttyPluginID)
    case dependencyCycle([LuttyPluginID])

    public var errorDescription: String? {
        switch self {
        case .duplicatePluginID(let id):
            "Duplicate Lutty feature plugin registered: \(id.rawValue)."
        case .missingDependency(let plugin, let dependency):
            "Lutty feature plugin '\(plugin.rawValue)' depends on unregistered plugin '\(dependency.rawValue)'."
        case .dependencyCycle(let cycle):
            "Cyclic Lutty feature plugin dependency: \(cycle.map(\.rawValue).joined(separator: " -> "))."
        }
    }
}

/// Thread-safe registry of feature plugins loaded into a Lutty host process (`LuttyApp` or `LuttyCLI`).
public final class LuttyPluginRegistry: Sendable {
    public static let shared = LuttyPluginRegistry()

    private struct State {
        var order: [LuttyPluginID] = []
        var descriptors: [LuttyPluginID: LuttyPluginDescriptor] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Registers a feature plugin descriptor. Throws if a plugin with the same `id` is already registered.
    public func register(_ descriptor: LuttyPluginDescriptor) throws {
        try state.withLock { current in
            if current.descriptors[descriptor.id] != nil {
                throw LuttyPluginRegistryError.duplicatePluginID(descriptor.id)
            }
            current.order.append(descriptor.id)
            current.descriptors[descriptor.id] = descriptor
        }
    }

    /// Registers a `LuttyFeaturePlugin` type by its static descriptor.
    public func register<P: LuttyFeaturePlugin>(_ plugin: P.Type) throws {
        try register(plugin.descriptor)
    }

    /// Registers a descriptor idempotently (no-op if a plugin with the same `id` is already registered).
    public func registerIfNeeded(_ descriptor: LuttyPluginDescriptor) {
        state.withLock { current in
            guard current.descriptors[descriptor.id] == nil else { return }
            current.order.append(descriptor.id)
            current.descriptors[descriptor.id] = descriptor
        }
    }

    /// Registers a `LuttyFeaturePlugin` type idempotently.
    public func registerIfNeeded<P: LuttyFeaturePlugin>(_ plugin: P.Type) {
        registerIfNeeded(plugin.descriptor)
    }

    /// Returns the registered descriptor for `id`, if present.
    public func descriptor(for id: LuttyPluginID) -> LuttyPluginDescriptor? {
        state.withLock { $0.descriptors[id] }
    }

    /// Returns all registered plugin descriptors in registration order.
    public func allDescriptors() -> [LuttyPluginDescriptor] {
        state.withLock { current in
            current.order.compactMap { current.descriptors[$0] }
        }
    }

    /// Returns registered plugin descriptors advertising `capability`, in registration order.
    public func plugins(with capability: LuttyPluginCapability) -> [LuttyPluginDescriptor] {
        allDescriptors().filter { $0.capabilities.contains(capability) }
    }

    /// Verifies that every plugin's declared dependencies are registered and acyclic, returning
    /// descriptors in topological dependency order (dependencies before dependents).
    @discardableResult
    public func validateDependencies() throws -> [LuttyPluginDescriptor] {
        let snapshot = state.withLock { $0 }
        for id in snapshot.order {
            guard let desc = snapshot.descriptors[id] else { continue }
            for dep in desc.dependsOn where snapshot.descriptors[dep] == nil {
                throw LuttyPluginRegistryError.missingDependency(plugin: id, dependency: dep)
            }
        }

        enum VisitState { case visiting, visited }
        var visit: [LuttyPluginID: VisitState] = [:]
        var stack: [LuttyPluginID] = []
        var sorted: [LuttyPluginDescriptor] = []

        func dfs(_ id: LuttyPluginID) throws {
            switch visit[id] {
            case .visited:
                return
            case .visiting:
                let start = stack.firstIndex(of: id) ?? 0
                throw LuttyPluginRegistryError.dependencyCycle(Array(stack[start...]) + [id])
            case nil:
                break
            }
            visit[id] = .visiting
            stack.append(id)
            if let desc = snapshot.descriptors[id] {
                for dep in desc.dependsOn {
                    try dfs(dep)
                }
                sorted.append(desc)
            }
            stack.removeLast()
            visit[id] = .visited
        }

        for id in snapshot.order {
            try dfs(id)
        }
        return sorted
    }
}
