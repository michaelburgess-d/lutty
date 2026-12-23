import Combine
import Foundation
import LuttyCore
import SwiftUI

package struct TooltipPreferences: Codable, Equatable, Sendable {
    package enum Visibility: String, CaseIterable, Codable, Identifiable, Sendable {
        case timed, whileHovered, off

        package var id: Self { self }

        package var title: String {
            switch self {
            case .timed: "Timed"
            case .whileHovered: "While Hovered"
            case .off: "Off"
            }
        }
    }

    package var visibility: Visibility
    package var delay: Double
    package var duration: Double
    package static let fadeDuration = 0.5

    package init(visibility: Visibility = .timed, delay: Double = 0.3, duration: Double = 3.0) {
        self.visibility = visibility
        self.delay = delay
        self.duration = duration
    }
}

package enum LuttyAppearance: String, CaseIterable, Codable, Identifiable, Sendable {
    case neon, nearBlack, graphite

    package var id: Self { self }
    package var title: String {
        switch self {
        case .neon: "Neon"
        case .nearBlack: "Near Black"
        case .graphite: "Graphite"
        }
    }
}

/// Shared design-system preferences bridge populated by `LuttySettings` in `LuttyApp` so
/// `LuttyDesignSystem` never depends on the app target.
@MainActor
package final class LuttyDesignPreferences: ObservableObject {
    package static let shared = LuttyDesignPreferences()

    @Published package var appearance: LuttyAppearance = .neon
    @Published package var developerMode: Bool = false

    package var tooltipsProvider: @MainActor () -> TooltipPreferences = { TooltipPreferences() }
    package var shortcutBindingsProvider: @MainActor (ShortcutAction) -> [ShortcutChord] = { _ in [] }
    package var stylePreviewDelayProvider: @MainActor () -> Double = { 0.5 }
    package var valueScrollProvider: @MainActor () -> ValueScrollChoice = { .standard }

    package var tooltips: TooltipPreferences { tooltipsProvider() }
    package var stylePreviewDelay: Double { stylePreviewDelayProvider() }
    /// What scrolling does with the pointer over a value control.
    package var valueScroll: ValueScrollChoice { valueScrollProvider() }

    package func shortcutBindings(for action: ShortcutAction) -> [ShortcutChord] {
        shortcutBindingsProvider(action)
    }

    private init() {}
}

private struct TooltipsSuppressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while a guided tutorial overlay is active so hover tooltips do not overlap coach marks.
    package var luttyTooltipsSuppressed: Bool {
        get { self[TooltipsSuppressedKey.self] }
        set { self[TooltipsSuppressedKey.self] = newValue }
    }
}
