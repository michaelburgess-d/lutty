import LuttyCore
import SwiftUI

/// The stars on a picture: ★5 for five stars, a cross for a reject, and the camera's own rating, more quietly, when Lutty
/// has no mark for it. Nothing when there is nothing to say. The tile speaks for it.
struct PictureStarsBadge: View {
    let mark: MediaMark
    let cameraStars: Int

    var body: some View {
        let stars = mark.stars(camera: cameraStars)
        Group {
            if mark == .reject {
                Image(systemName: mark.icon).foregroundStyle(LuttyTheme.error)
            } else if stars > 0 {
                Text("★\(stars)").foregroundStyle(mark == .pick ? LuttyTheme.warning : Color.white.opacity(0.85))
            }
        }
        .font(LuttyTheme.microFont.weight(mark == .pick ? .bold : .semibold))
        .fixedSize()
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background {
            if mark == .reject || stars > 0 { Capsule().fill(Color.black.opacity(0.65)) }
        }
        .accessibilityHidden(true)
    }

    /// The same in words, or nil.
    static func spoken(mark: MediaMark, cameraStars: Int) -> String? {
        if mark != .unmarked { return mark.title }
        return cameraStars > 0 ? "\(cameraStars == 1 ? "1 star" : "\(cameraStars) stars") from the camera" : nil
    }
}

/// Says that a tile stands for two files.
struct PicturePairBadge: View {
    static let title = "RAW+JPEG"

    var body: some View {
        Text(Self.title)
            .font(LuttyTheme.microFont.weight(.semibold))
            .foregroundStyle(Color.white.opacity(0.85))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.65), in: Capsule())
            .accessibilityHidden(true)
    }
}

/// What is wrong with a picture, in Cull. Nothing when it is fine or not checked yet.
struct PictureProblemBadge: View {
    let analysis: CullAnalysis?
    /// The symbol alone, on a tile too small for words.
    var compact = false

    var body: some View {
        if let problem = CullBrowsing.problem(analysis) {
            HStack(spacing: 2) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LuttyTheme.warning)
                if !compact { Text(problem).lineLimit(1) }
            }
            .font(LuttyTheme.microFont.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.black.opacity(0.65), in: Capsule())
            .accessibilityHidden(true)
        }
    }
}
