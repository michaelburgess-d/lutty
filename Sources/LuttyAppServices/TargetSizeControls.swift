import LuttyCore
import SwiftUI
import LuttyDesignSystem

package struct TargetSizeControls: View {
    @Binding package var budget: DeliveryBudget
    package let isVideo: Bool
    package let plan: ProductionExport.Plan?

    package var body: some View {
        Toggle("Fit to Target Size", isOn: $budget.enabled)
            .optionTooltip("Fit to Target Size", detail: "Lowers the quality only as far as needed to stay under a file size you choose.")
        if budget.enabled {
            LuttyFormRow("Target Size", field: true) {
                // The field and its unit fill the same column as the pickers around it.
                HStack(spacing: 6) {
                    TextField("Target Size", text: $budget.megabytes)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .accessibilityLabel("Target size in megabytes")
                    Text("MB")
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .frame(width: LuttyTheme.formFieldWidth)
            }
            if budget.targetBytes == nil {
                Text("Enter a size of at least 0.004096 MB.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
            } else if let plan, let loss = plan.qualityLoss, let ratio = plan.compressionRatio {
                let ratioText = ratio < 0.1 ? "<0.1:1" :
                    "\(ratio.formatted(.number.precision(.fractionLength(0...1)))):1"
                let formatLabel = plan.videoBitrate != nil ? plan.codec.uppercased() : "JPEG"
                let consequenceLine = "\(formatLabel) · ~\(ratioText) · \(loss.title) loss"
                let tooltipDetail: String = {
                    var rows = [
                        "\(loss.title) expected quality loss",
                        "Source-to-target ratio: \(ratioText)",
                    ]
                    if let videoBitrate = plan.videoBitrate, let fps = plan.framesPerSecond {
                        rows.append("Video: \(plan.codec.uppercased()) · \(fps.formatted(.number.precision(.fractionLength(0...2)))) fps")
                        rows.append("Video bitrate: \((Double(videoBitrate) / 1000).formatted(.number.precision(.fractionLength(0)))) kbps")
                    } else {
                        rows.append("Format: JPEG")
                    }
                    if isVideo {
                        rows.append("Planned audio: \(audioDescription(plan))")
                    }
                    return rows.joined(separator: "\n")
                }()
                let severe = loss == .severe || loss == .extreme
                Label(consequenceLine, systemImage: qualityIcon(loss))
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(severe ? LuttyTheme.warning : LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .optionTooltip("Target Size Plan", detail: tooltipDetail)
            }
        }
        if isVideo {
            LuttyPicker("Audio", selection: $budget.audio,
                        choices: DeliveryBudget.Audio.allCases.map { .init($0, $0.title) })
            .optionTooltip("Audio", detail: "How the sound is saved, or None for a silent video.")
            .onChange(of: budget.audio) { _, mode in
                if let rate = budget.audioKbps, !mode.bitrates.contains(rate) {
                    budget.audioKbps = nil
                }
            }
            if budget.audio != .none {
                LuttyPicker("Audio bitrate", selection: $budget.audioKbps,
                            choices: [.init(nil, "Automatic")] + budget.audio.bitrates.map { .init($0, "\($0) kbps") })
                .optionTooltip("Audio Bitrate", detail: "Higher sounds better and leaves less of the size for the picture.")
            }
        }
    }

    private func audioDescription(_ plan: ProductionExport.Plan) -> String {
        guard let bitrate = plan.audioBitrate else { return plan.audioMode.title }
        return "\(plan.audioMode.title) · \(bitrate / 1000) kbps AAC"
    }

    private func qualityIcon(_ loss: DeliveryBudget.QualityLoss) -> String {
        switch loss {
        case .light, .moderate: "speedometer"
        case .high, .severe, .extreme: "exclamationmark.triangle"
        }
    }

    package init(
        budget: Binding<DeliveryBudget>,
        isVideo: Bool,
        plan: ProductionExport.Plan?
    ) {
        self._budget = budget
        self.isVideo = isVideo
        self.plan = plan
    }
}
