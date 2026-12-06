import LuttyCore
import SwiftUI

// Plan 65 UX-200 / UXP-6: one analysis status row for inspector sections and one 18 pt chip for tiles.
// `AnalysisStatusInput` is a thin adapter over the existing session models (`StabilisationSession.State`,
// `DepthStatus`, `SmartMaskStatus`, the depth and mask progress values, and scheduler pauses reported as
// `AnalysisPauseReason.rawValue`); it invents no new analysis state. The row, the chip, the info area's
// Progress slot and the Jobs row should all project the same input so they cannot disagree.

/// The five standardised analysis states, with the caller's feature name and display strings.
struct AnalysisStatusInput: Equatable {
    enum State: Equatable {
        /// `fraction` is `nil` for indeterminate work.
        case analysing(fraction: Double?)
        case ready(cached: Bool)
        case outdated
        case paused(reason: String)
        case failed(message: String)
    }

    var state: State
    /// The feature that owns the analysis, such as "Stabilisation", "Depth" or "Smart Mask".
    var feature: String
    /// What is being analysed, such as "camera motion" ("Analysing camera motion").
    var subject: String
    /// Ready detail ("14 shots", "Current frame") or the outdated reason ("Source changed").
    var detail: String?
    /// Full analysing line when the backend already composes one ("Finding subject…", "Tracking 42 / 240 frames").
    var analysingLabel: String?
    /// The result came from embedded camera data, so the row also shows `FromCameraBadge`.
    var fromCamera: Bool = false

    var isAnalysing: Bool {
        if case .analysing = state { return true }
        return false
    }

    var fraction: Double? {
        guard case .analysing(let fraction) = state, let fraction, fraction.isFinite else { return nil }
        return min(1, max(0, fraction))
    }

    /// The standard single line: "Analysing shots · 62%", "Ready · Cached · 14 shots",
    /// "Outdated · Source changed", "Paused · Low Power Mode", "Analysis failed · Corrupt audio".
    var lineText: String {
        switch state {
        case .analysing:
            let base = analysingLabel ?? "Analysing \(subject)"
            guard let fraction else { return base }
            return "\(base) · \(Int((fraction * 100).rounded()))%"
        case .ready(let cached):
            var text = cached ? "Ready · Cached" : "Ready"
            if let detail, !detail.isEmpty { text += " · \(detail)" }
            return text
        case .outdated:
            guard let detail, !detail.isEmpty else { return "Outdated" }
            return "Outdated · \(detail)"
        case .paused(let reason):
            return reason.isEmpty ? "Paused" : "Paused · \(reason)"
        case .failed(let message):
            return message.isEmpty ? "Analysis failed" : "Analysis failed · \(message)"
        }
    }

    /// The chip's tooltip and accessibility text, naming the feature ("Analysing · Moments · 45%").
    var chipText: String {
        switch state {
        case .analysing:
            guard let fraction else { return "Analysing · \(feature)" }
            return "Analysing · \(feature) · \(Int((fraction * 100).rounded()))%"
        case .ready:
            return "Ready · \(feature)"
        case .outdated:
            return "Outdated · \(feature)"
        case .paused(let reason):
            return reason.isEmpty ? "Paused · \(feature)" : "Paused · \(feature) · \(reason)"
        case .failed:
            return "Analysis failed · \(feature)"
        }
    }
}

// MARK: - Adapters over the existing models

extension AnalysisStatusInput {
    /// `StabilisationSession` state. `nil` for `.idle`, which is not an analysis state.
    init?(stabilisation state: StabilisationSession.State) {
        switch state {
        case .idle:
            return nil
        case .analysing(let progress):
            self.init(state: .analysing(fraction: progress), feature: "Stabilisation", subject: "camera motion")
        case .ready(let cached):
            self.init(state: .ready(cached: cached), feature: "Stabilisation", subject: "camera motion")
        case .stale:
            self.init(state: .outdated, feature: "Stabilisation", subject: "camera motion",
                      detail: "Source changed")
        case .failed(let message):
            self.init(state: .failed(message: message.isEmpty ? "Could not track camera motion reliably" : message),
                      feature: "Stabilisation", subject: "camera motion")
        }
    }

    /// Depth estimation status. `nil` only for idle with no way to resolve depth yet; the caller shows its
    /// model-required empty state and download prompt for that case instead.
    init?(depthStatus status: DepthStatus, modelReady: Bool, hasCameraDepth: Bool, isVideo: Bool) {
        switch status {
        case .idle:
            if hasCameraDepth {
                self.init(state: .ready(cached: false), feature: "Depth", subject: "depth", fromCamera: true)
            } else if modelReady {
                self.init(state: .ready(cached: false), feature: "Depth", subject: "depth")
            } else {
                return nil
            }
        case .estimating:
            self.init(state: .analysing(fraction: nil), feature: "Depth", subject: "depth",
                      analysingLabel: "Estimating depth…")
        case .ready(let origin, _, let shotSummary):
            let detail = shotSummary.map(Self.depthSummaryDetail) ?? (isVideo ? "Current frame" : nil)
            self.init(state: .ready(cached: false), feature: "Depth", subject: "depth",
                      detail: detail, fromCamera: origin == .cameraAuxiliary)
        case .failed(let reason):
            self.init(state: .failed(message: reason), feature: "Depth", subject: "depth")
        }
    }

    /// Video depth stabilisation progress ("Stabilising · Shot 2 of 5" is composed by the backend).
    init(depthProgress progress: DepthAnalysisProgressState) {
        let label = progress.detail.isEmpty ? progress.stage : "\(progress.stage) · \(progress.detail)"
        self.init(state: .analysing(fraction: progress.fraction), feature: "Depth", subject: "depth",
                  analysingLabel: label)
    }

    /// Smart-mask video tracking progress for one style layer.
    init(maskTracking progress: SmartMaskTrackingProgress) {
        self.init(state: .analysing(fraction: progress.fraction), feature: "Smart Mask", subject: "mask",
                  analysingLabel: progress.stage)
    }

    /// `Workspace.depthTrackRangeSummary` spells the prefix "Stabilized"; display it in en-GB as a ready detail.
    static func depthSummaryDetail(_ summary: String) -> String {
        summary.replacingOccurrences(of: "Stabilized", with: "Stabilised")
    }
}

/// The one clear action per state, wired by the caller to its existing workspace methods.
/// `cancel` for analysing, `reanalyse` for ready and outdated, `runNow` for paused, `retry` for failed.
/// A failed state may add one secondary escape, such as "Disable".
struct AnalysisStatusActions {
    var cancel: (() -> Void)?
    var reanalyse: (() -> Void)?
    var runNow: (() -> Void)?
    var retry: (() -> Void)?
    var secondaryTitle: String?
    var secondaryDetail: String?
    var secondaryAction: (() -> Void)?
}

// MARK: - Inspector row

/// One line pinned at the top of the owning section: glyph, standard line, badges, and the state's action,
/// with a determinate bar underneath while analysing. The Jobs tray keeps its existing 500 ms delay in the
/// workspace (`jobDelayTask`); set `delaysAnalysingChrome` where a caller also wants this row's progress
/// chrome held back so sub-500 ms cached runs never flash.
struct AnalysisInspectorStatusRow: View {
    let input: AnalysisStatusInput
    var actions: AnalysisStatusActions = AnalysisStatusActions()
    var showsOnDeviceBadge = true
    /// Engine detail moved into the `OnDeviceBadge` tooltip, such as "Camera motion is analysed with Vision."
    var badgeDetail: String?
    var cameraBadgeDetail: String = "This data was captured by the camera and embedded in the photo."
    var delaysAnalysingChrome = false
    /// Indeterminate stage work (video tracking) shows a linear bar as well as the spinner.
    var showsIndeterminateBar = false

    @StateObject private var delay = AnalysisChromeDelay()

    private var showsChrome: Bool {
        !delaysAnalysingChrome || !input.isAnalysing || delay.visible
    }

    var body: some View {
        Group {
            if showsChrome {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        HStack(spacing: 6) {
                            glyph
                            Text(input.lineText)
                                .font(input.isAnalysing
                                      ? LuttyTheme.secondaryFont.monospacedDigit()
                                      : LuttyTheme.secondaryFont)
                                .foregroundStyle(textStyle)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            if input.fromCamera {
                                FromCameraBadge(detail: cameraBadgeDetail)
                            }
                            if showsOnDeviceBadge {
                                OnDeviceBadge(detail: badgeDetail)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(input.feature) status")
                        .accessibilityValue(accessibilityValue)

                        actionButtons
                    }

                    if input.isAnalysing {
                        if let fraction = input.fraction {
                            ProgressView(value: fraction)
                                .progressViewStyle(.linear)
                                .accessibilityLabel("\(input.feature) analysis progress")
                                .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
                        } else if showsIndeterminateBar {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .accessibilityLabel("\(input.feature) analysis progress")
                                .accessibilityValue(input.lineText)
                        }
                    }
                }
            }
        }
        .task(id: input.isAnalysing) {
            await delay.run(active: delaysAnalysingChrome && input.isAnalysing)
        }
        .accessibilityElement(children: .contain)
    }

    private var accessibilityValue: String {
        input.fromCamera ? "\(input.lineText), From camera" : input.lineText
    }

    private var textStyle: Color {
        switch input.state {
        case .outdated, .failed: LuttyTheme.primary
        case .analysing, .ready, .paused: LuttyTheme.secondary
        }
    }

    @ViewBuilder
    private var glyph: some View {
        switch input.state {
        case .analysing:
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
        case .ready:
            Image(systemName: "checkmark.circle")
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
        case .outdated:
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 7, height: 7)
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.orange)
            }
            .accessibilityHidden(true)
        case .paused:
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.orange)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        switch input.state {
        case .analysing:
            if let cancel = actions.cancel {
                LuttyIconButton(title: "Cancel \(input.feature) Analysis", systemImage: "xmark",
                                detail: "Stop analysing. Results so far are kept where the feature supports it.") {
                    cancel()
                }
            }
        case .ready:
            if let reanalyse = actions.reanalyse {
                textButton("Re-analyse", prominent: false,
                           detail: "Run \(input.feature) analysis again on this file.", action: reanalyse)
            }
        case .outdated:
            if let reanalyse = actions.reanalyse {
                textButton("Re-analyse", prominent: true,
                           detail: "Run \(input.feature) analysis again on this file.", action: reanalyse)
            }
        case .paused:
            if let runNow = actions.runNow {
                textButton("Run Now", prominent: true,
                           detail: "Run \(input.feature) analysis now, ignoring the pause.", action: runNow)
            }
        case .failed:
            if let retry = actions.retry {
                textButton("Retry", prominent: true,
                           detail: "Run \(input.feature) analysis again on this file.", action: retry)
            }
            if let secondaryTitle = actions.secondaryTitle, let secondaryAction = actions.secondaryAction {
                textButton(secondaryTitle, prominent: false,
                           detail: actions.secondaryDetail ?? "\(secondaryTitle) \(input.feature).",
                           action: secondaryAction)
            }
        }
    }

    private func textButton(_ title: String, prominent: Bool, detail: String,
                            action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .lineLimit(1)
        }
        .buttonStyle(LuttyButtonStyle(prominent: prominent))
        .accessibilityLabel("\(title) \(input.feature)")
        .optionTooltip(title, detail: detail)
    }
}

// MARK: - Tile chip

/// An 18 pt badge for a tile's top-trailing corner: a progress ring while analysing, and a glyph for paused,
/// outdated and failed. Hidden when ready unless the active mode filters by analysis (`showsReady`, as in
/// Cull and Moments). Analysing chrome waits 500 ms so cached runs never flash a badge. Overlay it with
/// `.overlay(alignment: .topTrailing)` and a small inset; the hit target is 24 pt around the 18 pt disc.
struct AnalysisStatusChip: View {
    let input: AnalysisStatusInput?
    var showsReady = false

    @StateObject private var delay = AnalysisChromeDelay()

    private var isVisible: Bool {
        guard let input else { return false }
        if case .ready = input.state, !showsReady { return false }
        if input.isAnalysing, !delay.visible { return false }
        return true
    }

    var body: some View {
        Group {
            if let input, isVisible {
                ZStack {
                    Circle()
                        .fill(LuttyTheme.raised.opacity(0.92))
                        .overlay(Circle().strokeBorder(LuttyTheme.divider, lineWidth: 1))
                        .frame(width: 18, height: 18)
                    chipGlyph(for: input)
                }
                .frame(width: 24, height: 24)
                .contentShape(Circle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(input.chipText)
                .optionTooltip(input.feature,
                               detail: input.lineText.hasSuffix("…") ? input.lineText : "\(input.lineText).")
            }
        }
        .task(id: input?.isAnalysing ?? false) {
            await delay.run(active: input?.isAnalysing ?? false)
        }
    }

    @ViewBuilder
    private func chipGlyph(for input: AnalysisStatusInput) -> some View {
        switch input.state {
        case .analysing:
            if let fraction = input.fraction {
                ZStack {
                    Circle()
                        .stroke(LuttyTheme.divider, lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(LuttyTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 11, height: 11)
                .accessibilityHidden(true)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.6)
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
            }
        case .ready:
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
        case .outdated:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.orange)
                .accessibilityHidden(true)
        case .paused:
            Image(systemName: "pause.fill")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(LuttyTheme.primary)
                .accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.orange)
                .accessibilityHidden(true)
        }
    }
}

/// Holds analysing chrome back for 500 ms (the existing no-flash rule) and resets for the next run.
/// View state lives in a model because the Command Line Tools cannot expand SwiftUI's `@State` macro.
@MainActor
private final class AnalysisChromeDelay: ObservableObject {
    @Published var visible = false

    func run(active: Bool) async {
        if visible { visible = false }
        guard active else { return }
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        visible = true
    }
}
