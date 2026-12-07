import Foundation
import LuttyCore
import SwiftUI
import LuttyGeneration

func generationMoney(_ amount: Decimal) -> String {
    amount.formatted(.currency(code: "USD").precision(.fractionLength(2...8)))
}

struct GenerationReviewSheet: View {
    let quote: GenerationQuote
    /// The name the model's tile shows. The model ID stays below it for the record.
    var modelName: String?
    let budget: GenerationBudget
    var periodSpendUSD: Decimal = 0
    let submit: (GenerationQuote) -> Void
    @Environment(\.dismiss) private var dismiss

    private var tooExpensive: Bool {
        guard let upper = quote.upperBoundUSD else { return true }
        if let perJob = budget.perJobUSD, upper > perJob { return true }
        if let period = budget.periodUSD, periodSpendUSD + upper > period { return true }
        return false
    }

    private var periodSpendText: String {
        let days = budget.periodDays
        let dayWord = days == 1 ? "day" : "days"
        if let periodCap = budget.periodUSD {
            return "\(generationMoney(periodSpendUSD)) spent of \(generationMoney(periodCap)) in last \(days) \(dayWord)"
        }
        return "\(generationMoney(periodSpendUSD)) spent in last \(days) \(dayWord)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Cloud Cost").font(.title3.weight(.semibold))
            LabeledContent("Model") {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(modelName ?? quote.request.modelID)
                    if modelName != nil {
                        Text(quote.request.modelID).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            }
            LabeledContent("Provider", value: quote.provider ?? "Unavailable")
            if let estimate = quote.estimatedUSD {
                LabeledContent("Estimated cost", value: generationMoney(estimate))
            }
            LabeledContent("Maximum approved cost", value: quote.upperBoundUSD.map(generationMoney) ?? "Unavailable")
            if let perJobCap = budget.perJobUSD {
                LabeledContent("Per-job cap", value: generationMoney(perJobCap))
            }
            LabeledContent("Local period spend", value: periodSpendText)
                .accessibilityIdentifier("lutty.generation.review.periodSpend")
            if let directory = quote.request.outputDirectory {
                // The folder name first, then where it is with the home folder shortened, in full in the tooltip.
                let destination = EditorLabels.outputDestination(directory)
                LabeledContent("Save to") {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(destination.folder)
                        Text(destination.location).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle)
                    }
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
                    .help(directory.path)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(directory.path)
            }
            if let references = quote.request.references, !references.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Files sent to OpenRouter").font(.callout.weight(.semibold))
                    ForEach(references, id: \.file) { reference in
                        if let frame = reference.videoFrame {
                            Label("\(reference.file.lastPathComponent) · frame at \(frame.seconds.formatted(.number.precision(.fractionLength(2)))) s",
                                  systemImage: "viewfinder").lineLimit(2)
                        } else {
                            Label(reference.file.lastPathComponent,
                                  systemImage: reference.role == .sourceVideo ? "film" : "paperclip").lineLimit(1)
                        }
                    }
                    if references.contains(where: { $0.role == .sourceVideo }) {
                        Text("The complete MP4, including its audio and embedded metadata, is sent.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if quote.request.stripReferenceMetadata != false {
                        Text("Lutty removes supported metadata before upload.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !quote.warnings.isEmpty {
                ForEach(quote.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
            }
            if tooExpensive, quote.canSubmit {
                Text("The approved cost exceeds a local cap. Adjust the budget or choose different settings.")
                    .font(.callout).foregroundStyle(.orange)
            }
            Text("OpenRouter receives the prompt and the files listed above after you approve this request.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without submitting this generation request.",
                    role: .cancel
                ) { dismiss() }
                Button("Approve and Generate") {
                    submit(quote)
                    dismiss()
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .disabled(!quote.canSubmit || tooExpensive)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(LuttyTheme.inspector)
    }
}

struct GenerationKeySheet: View {
    @ObservedObject var model: GenerationWorkspace
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft = Draft()

    @MainActor private final class Draft: ObservableObject {
        @Published var key = ""
        @Published var saving = false
        @Published var lookup: Task<Void, Never>?
    }

    private var busy: Bool { draft.saving || draft.lookup != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OpenRouter Key").font(.title3.weight(.semibold))
            if model.credentialSource == .gopass {
                Label(model.hasCredential ? "Connected through gopass" : "gopass selected", systemImage: "lock.shield")
            } else if model.hasCredential {
                Label("Key saved in macOS Keychain", systemImage: "checkmark.shield")
            } else {
                Text("Enter a generation key from your OpenRouter account.").foregroundStyle(.secondary)
            }
            SecureField(model.hasCredential ? "Replacement API key" : "API key", text: $draft.key)
                .disabled(busy)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Button("From gopass", systemImage: "lock") { connectFromGopass() }.disabled(busy)
                    if let lookup = draft.lookup {
                        LuttyIconButton(
                            title: "Cancel Lookup",
                            systemImage: "xmark",
                            detail: "Stop reading the OpenRouter API key from gopass.",
                            role: .cancel
                        ) { lookup.cancel() }
                    }
                }
                Text("Lutty looks for `lutty/openrouter-api-key` first, then `openrouter/api-key`. Each authenticated request reads directly from gopass. Lutty only remembers your source choice.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.credentialSource != .gopass && !model.hasCredential {
                Button("Use Saved Keychain Key", systemImage: "key") { connectFromKeychain() }.disabled(busy)
            }
            if let usage = model.keyUsage {
                LabeledContent("Remote key cap", value: usage.limitUSD.map(generationMoney) ?? "None set")
                if let remaining = usage.remainingUSD { LabeledContent("Remaining", value: generationMoney(remaining)) }
            }
            if busy { ProgressView().controlSize(.small) }
            if let message = model.message { Text(message).font(.callout).foregroundStyle(.secondary) }
            HStack {
                if model.credentialSource != .disconnected {
                    LuttyIconButton(
                        title: model.credentialSource == .gopass ? "Disconnect gopass" : "Forget Key",
                        systemImage: "trash",
                        detail: model.credentialSource == .gopass
                            ? "Stop using gopass for OpenRouter API requests."
                            : "Remove the saved OpenRouter API key from macOS Keychain.",
                        role: .destructive
                    ) { updateKey(nil) }
                        .disabled(busy)
                }
                if model.hasCredential {
                    LuttyIconButton(
                        title: "Check Remote Cap",
                        systemImage: "gauge.medium",
                        detail: "Fetch the current spending limit and remaining balance for this API key."
                    ) {
                        Task { await model.refreshKeyUsage() }
                    }
                    .disabled(busy)
                }
                Spacer()
                LuttyIconButton(
                    title: "Done",
                    systemImage: "xmark",
                    detail: "Close this OpenRouter key sheet.",
                    role: .cancel
                ) { dismiss() }
                LuttyIconButton(
                    title: "Save Key",
                    systemImage: "checkmark",
                    detail: "Save this OpenRouter API key in macOS Keychain.",
                    prominent: true
                ) {
                    updateKey(draft.key.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                    .disabled(draft.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            }
        }
        .padding(20)
        .frame(width: 435)
        .luttyFormControls()
        .background(LuttyTheme.inspector)
        .onDisappear { draft.lookup?.cancel() }
    }

    private func connectFromGopass() {
        guard !busy else { return }
        draft.lookup = Task {
            let connected = await model.connectFromGopass()
            draft.lookup = nil
            if connected, !Task.isCancelled { dismiss() }
        }
    }

    private func connectFromKeychain() {
        draft.saving = true
        Task {
            let connected = await model.connectFromKeychain()
            draft.saving = false
            if connected { dismiss() }
        }
    }

    private func updateKey(_ value: String?) {
        draft.saving = true
        Task {
            let updated = await model.updateKey(value)
            draft.key = ""
            draft.saving = false
            if updated { dismiss() }
        }
    }
}

struct GenerationBudgetSheet: View {
    @ObservedObject var model: GenerationWorkspace
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft = Draft()

    @MainActor private final class Draft: ObservableObject {
        @Published var perJob = ""
        @Published var period = ""
        @Published var days = 30
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Generation Budget").font(.title3.weight(.semibold))
            Text("Local limits apply to both Lutty and its CLI on this Mac. Leave an amount blank to disable that limit.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Per job (USD)", text: $draft.perJob)
            TextField("Per period (USD)", text: $draft.period)
            Stepper("Rolling period  \(draft.days) days", value: $draft.days, in: 1...365)
            LabeledContent("Spent (last \(model.budget.periodDays) days)", value: generationMoney(model.periodSpendUSD))
            if let usage = model.keyUsage, let limit = usage.limitUSD {
                LabeledContent("OpenRouter key cap", value: generationMoney(limit))
            }
            if let message = model.message { Text(message).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without changing local generation spending limits.",
                    role: .cancel
                ) { dismiss() }
                LuttyIconButton(
                    title: "Save Budget",
                    systemImage: "checkmark",
                    detail: "Save these local per-job and rolling-period spending limits.",
                    prominent: true
                ) {
                    let budget = GenerationBudget(perJobUSD: amount(draft.perJob), periodUSD: amount(draft.period), periodDays: draft.days)
                    Task { if await model.updateBudget(budget) { dismiss() } }
                }
                .disabled(!valid(draft.perJob) || !valid(draft.period))
            }
        }
        .padding(20)
        .frame(width: 430)
        .luttyFormControls()
        .background(LuttyTheme.inspector)
        .task {
            await model.refreshBudget()
            let format = Decimal.FormatStyle.number.grouping(.never).precision(.fractionLength(0...20))
            draft.perJob = model.budget.perJobUSD.map { $0.formatted(format) } ?? ""
            draft.period = model.budget.periodUSD.map { $0.formatted(format) } ?? ""
            draft.days = model.budget.periodDays
        }
    }

    private func amount(_ value: String) -> Decimal? { try? Decimal(value, format: .number) }
    private func valid(_ value: String) -> Bool { value.isEmpty || (amount(value).map { $0 > 0 && !$0.isNaN } ?? false) }
}
