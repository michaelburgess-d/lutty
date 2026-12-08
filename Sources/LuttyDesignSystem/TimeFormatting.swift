import Foundation

/// Locale-safe (`en_US_POSIX`), carry-safe timecode, duration, and byte formatters shared across `LuttyApp`.
///
/// Every formatter clamps non-finite or negative values to `0` and rounds integer ticks (seconds, tenths, or
/// centiseconds) before decomposing minutes/hours so rollover boundaries never produce `"0:60.0"` or `"00:59.00"`.
package enum LuttyTimeFormat {
    private static let posix = Locale(identifier: "en_US_POSIX")
    /// Upper clamp (~11.4 years in seconds) so `* 100` integer conversions can never overflow `Int`.
    private static let maxSeconds: Double = 359_999_999

    private static func clamped(_ seconds: Double) -> Double {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return min(maxSeconds, seconds)
    }

    /// Formats `seconds` as `M:SS` under one hour, or `H:MM:SS` at one hour and above.
    ///
    /// Default rounding is `.down` (matching live transport playhead readouts so `59.9s` stays `0:59`).
    /// Pass `rounding: .toNearestOrAwayFromZero` for rounded interval labels (e.g. `59.6s` → `"1:00"`).
    package static func clock(_ seconds: Double, rounding: FloatingPointRoundingRule = .down) -> String {
        let total = Int(clamped(seconds).rounded(rounding))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", locale: posix, hours, minutes, secs)
        }
        return String(format: "%d:%02d", locale: posix, minutes, secs)
    }

    /// Formats `seconds` as `M:SS.t` with carry-safe tenths rounding (e.g. `59.96` → `"1:00.0"`, never `"0:60.0"`).
    ///
    /// Uses `en_US_POSIX` integer formatting so decimal dots never become commas under European locales.
    package static func tenths(_ seconds: Double, rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> String {
        let totalTenths = Int((clamped(seconds) * 10.0).rounded(rounding))
        let minutes = totalTenths / 600
        let secs = (totalTenths / 10) % 60
        let tenth = totalTenths % 10
        return String(format: "%d:%02d.%d", locale: posix, minutes, secs, tenth)
    }

    /// Formats `seconds` as `MM:SS.cc` with carry-safe centisecond rounding (e.g. `59.999` → `"01:00.00"`).
    package static func centiseconds(_ seconds: Double) -> String {
        let totalCentiseconds = Int((clamped(seconds) * 100.0).rounded())
        let centis = totalCentiseconds % 100
        let totalSeconds = totalCentiseconds / 100
        let minutes = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d.%02d", locale: posix, minutes, secs, centis)
    }

    /// Compact duration label (`M:SS` at ≥ 60s, `X.Xs` at 10–59.9s, `X.XXs` below 10s), carry-safe and POSIX.
    package static func compactDuration(_ seconds: Double) -> String {
        let safe = clamped(seconds)
        let totalTenths = Int((safe * 10.0).rounded())
        if totalTenths >= 600 {
            let totalSeconds = Int(safe.rounded())
            return String(format: "%d:%02d", locale: posix, totalSeconds / 60, totalSeconds % 60)
        }
        let totalCentiseconds = Int((safe * 100.0).rounded())
        if totalCentiseconds >= 1000 {
            return String(format: "%d.%ds", locale: posix, totalTenths / 10, totalTenths % 10)
        }
        return String(format: "%d.%02ds", locale: posix, totalCentiseconds / 100, totalCentiseconds % 100)
    }

    /// Formats `seconds` as `<value>s` with fixed decimal places (default 1, e.g. `"3.5s"`) in `en_US_POSIX`.
    package static func seconds(_ seconds: Double, decimals: Int = 1) -> String {
        let safe = clamped(seconds)
        let places = max(0, min(6, decimals))
        return String(format: "%.\(places)fs", locale: posix, safe)
    }

    /// Formats a byte count using system `.file` units (`ByteCountFormatter`).
    package static func bytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
