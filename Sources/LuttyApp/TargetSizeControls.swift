import LuttyCore
import SwiftUI

struct TargetSizeControls: View {
    @Binding var budget: DeliveryBudget
    let isVideo: Bool
    let plan: ProductionExport.Plan?

    var body: some View {
        Toggle("Fit to Target Size", isOn: $budget.enabled)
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
                    .foregroundStyle(.orange)
            } else if let plan, let loss = plan.qualityLoss, let ratio = plan.compressionRatio {
                VStack(alignment: .leading, spacing: 4) {
                    Label("\(loss.title) expected quality loss", systemImage: qualityIcon(loss))
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(loss == .severe || loss == .extreme ? Color.orange : .secondary)
                    let ratioText = ratio < 0.1 ? "<0.1:1" :
                        "\(ratio.formatted(.number.precision(.fractionLength(0...1)))):1"
                    LuttyValueRow("Source-to-target ratio", value: ratioText)
                    if let videoBitrate = plan.videoBitrate, let fps = plan.framesPerSecond {
                        LuttyValueRow("Video",
                            value: "\(plan.codec.uppercased()) · \(fps.formatted(.number.precision(.fractionLength(0...2)))) fps")
                        LuttyValueRow("Video bitrate",
                            value: "\((Double(videoBitrate) / 1000).formatted(.number.precision(.fractionLength(0)))) kbps")
                    } else {
                        LuttyValueRow("Format", value: "JPEG")
                    }
                    if isVideo {
                        LuttyValueRow("Planned audio", value: audioDescription(plan))
                    }
                }
                .font(LuttyTheme.secondaryFont)
            }
        }
        if isVideo {
            LuttyPicker("Audio", selection: $budget.audio,
                        choices: DeliveryBudget.Audio.allCases.map { .init($0, $0.title) })
            .onChange(of: budget.audio) { _, mode in
                if let rate = budget.audioKbps, !mode.bitrates.contains(rate) {
                    budget.audioKbps = nil
                }
            }
            if budget.audio != .none {
                LuttyPicker("Audio bitrate", selection: $budget.audioKbps,
                            choices: [.init(nil, "Automatic")] + budget.audio.bitrates.map { .init($0, "\($0) kbps") })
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
}
