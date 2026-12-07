import LuttyCore
import SwiftUI

enum FrameFXSupport {
    /// Probed once per app launch: availability depends on OS/hardware only.
    /// (Super Resolution ASSET status is dynamic and must be queried live elsewhere.)
    static let capabilities = FrameProcessingCapabilities.probe()
}

/// Video-only Motion section under Styles › Adjustments (`Plans/40-frame-processing-NEXT.md`).
/// Callers gate insertion on `workspace.isVideo && FrameFXSupport.capabilities.motionBlur.available`.
struct MotionFrameFXControls: View {
    @Binding var adjustments: PictureAdjustments
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        LuttyDisclosure(
            "Motion",
            id: "styles.controls.motion",
            detail: adjustments.motionBlur != 0 ? "Adjusted" : nil,
            level: .group
        ) {
            LuttySlider(
                title: "Motion Blur",
                value: $adjustments.motionBlur,
                range: 0...1,
                step: 0.01,
                readout: percentReadout(adjustments.motionBlur),
                resetTo: 0,
                accessibilityTitle: "Motion blur",
                defaultLabel: "0%",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip(
                "Motion Blur",
                detail: "Adds optical-flow motion blur to soften high-shutter footage. 50% approximates a 180° shutter. On-device."
            )

            LuttyRowNote(captionText)
        }
        .resetAction(
            title: "Reset Motion",
            detail: "Resets Motion Blur to neutral. ⌘Z restores it.",
            target: "neutral",
            disabled: adjustments.motionBlur == 0
        ) {
            onEditingChanged(false)
            adjustments.motionBlur = 0
            onEditingChanged(false)
        }
    }

    private var captionText: String {
        if adjustments.motionBlur > 0 {
            return "Approx. \(Int((adjustments.motionBlur * 360).rounded()))° shutter · On-device"
        }
        return "On-device"
    }

    private func percentReadout(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }
}
