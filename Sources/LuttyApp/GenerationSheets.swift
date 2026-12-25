import AppKit
import Foundation
import LuttyCore
import LuttyFoundation
import SwiftUI
import LuttyGeneration

/// Two decimals, as money is written. `GenerationMoney.exact` keeps the published figure for Details.
func generationMoney(_ amount: Decimal) -> String { GenerationMoney.text(amount) }

/// OpenRouter pages Lutty opens in the browser, only when a person presses the button that says so.
enum OpenRouterPage: String {
    case keys = "https://openrouter.ai/settings/keys"
    case credits = "https://openrouter.ai/settings/credits"
    case activity = "https://openrouter.ai/activity"

    @MainActor func open() {
        if let url = URL(string: rawValue) { NSWorkspace.shared.open(url) }
    }
}

extension GenerationNotice.Severity {
    var banner: LuttyNoticeSeverity {
        switch self {
        case .info: .info
        case .warning: .warning
        case .error: .error
        }
    }
}

/// The current Cloud AI notice with its one action. Codes stay behind Details.
struct GenerationNoticeBanner: View {
    @ObservedObject var model: GenerationWorkspace
    /// Runs every action except Try Again. Nil shows the words only, as inside a sheet that already holds the fix.
    var perform: ((GenerationNotice.Action) -> Void)?
    @StateObject private var details = ValueBox(false)

    var body: some View {
        if let notice = model.notice {
            let action = offered(notice)
            VStack(alignment: .leading, spacing: 4) {
                LuttyBanner(
                    severity: notice.severity.banner,
                    title: notice.message.isEmpty ? nil : notice.title,
                    message: notice.message.isEmpty ? notice.title : notice.message,
                    actionTitle: action?.title,
                    action: { run(action) },
                    dismissal: .dismiss { model.clearNotice() }
                )
                // A new notice is read out even when it replaces one that was still showing.
                .id(notice.text)
                if let code = notice.details {
                    Button(details.value ? "Hide Details" : "Details") { details.value.toggle() }
                        .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                        .accessibilityValue(details.value ? "Shown" : "Hidden")
                        .optionTooltip("Details", detail: "The exact message from OpenRouter, useful when asking for help.")
                    if details.value {
                        Text(code).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.generation.notice")
        }
    }

    private func run(_ action: GenerationNotice.Action?) {
        guard let action else { return }
        if action == .tryAgain {
            model.retryNotice()
        } else if let perform {
            perform(action)
        }
    }

    private func offered(_ notice: GenerationNotice) -> GenerationNotice.Action? {
        guard let action = notice.action else { return nil }
        return action == .tryAgain ? (model.canRetry ? action : nil) : (perform == nil ? nil : action)
    }
}

struct GenerationReviewSheet: View {
    let quote: GenerationQuote
    /// The name the model's tile shows. The model ID stays below it for the record.
    var modelName: String?
    @ObservedObject var model: GenerationWorkspace
    let submit: (GenerationQuote) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var settingLimit = ValueBox(false)

    private var budget: GenerationBudget { model.budget }

    private var limitReached: GenerationBudget.LimitReached? {
        quote.upperBoundUSD.flatMap { budget.blocks($0, spent: model.periodSpendUSD) }
    }

    private var approveTitle: String {
        guard let upper = quote.upperBoundUSD else { return "Approve" }
        return "Approve up to \(GenerationMoney.text(upper, rounding: .up))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review the Cost").font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            LabeledContent("Model") {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(modelName ?? quote.request.modelID)
                    if modelName != nil {
                        Text(quote.request.modelID).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                    }
                }
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            }
            LabeledContent("Runs on", value: quote.provider ?? "Unavailable")
            if let estimate = quote.estimatedUSD {
                LabeledContent("Expected cost", value: GenerationMoney.text(estimate))
                    .optionTooltip("Expected Cost", detail: "Exactly \(GenerationMoney.exact(estimate)) at the published price.")
            }
            LabeledContent("Most it can cost", value: quote.upperBoundUSD.map { GenerationMoney.text($0, rounding: .up) } ?? "Unavailable")
                .optionTooltip("Most It Can Cost", detail: quote.upperBoundUSD.map {
                    "Exactly \(GenerationMoney.exact($0)) at the highest published price for these settings."
                } ?? "This model publishes no maximum price for these settings.")
            if let perJobCap = budget.perJobUSD {
                LabeledContent("Your limit for one request", value: GenerationMoney.text(perJobCap, rounding: .down))
            }
            LabeledContent("Spent from Lutty", value: budget.spentText(model.periodSpendUSD))
                .accessibilityIdentifier("lutty.generation.review.periodSpend")
            if budget.periodUSD == nil {
                HStack(spacing: 8) {
                    Text("No spending limit set.").foregroundStyle(LuttyTheme.secondary)
                    Button("Set Limit…") { settingLimit.value = true }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .optionTooltip("Set Limit…", detail: "Choose the most Lutty may spend in 30 days. This request isn’t sent yet.")
                }
                .accessibilityIdentifier("lutty.generation.review.noLimit")
            }
            if let directory = quote.request.outputDirectory {
                // The folder name first, then where it is with the home folder shortened, in full in the tooltip.
                let destination = EditorLabels.outputDestination(directory)
                LabeledContent("Save to") {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(destination.folder)
                        Text(destination.location).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(2).truncationMode(.middle)
                    }
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
                    .optionTooltip(destination.folder, detail: directory.path)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(directory.path)
            }
            if let references = quote.request.references, !references.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Files sent to OpenRouter").font(.callout.weight(.semibold))
                    ForEach(references, id: \.file) { reference in
                        if let frame = reference.videoFrame {
                            Label("\(reference.file.itemName) · frame at \(frame.seconds.formatted(.number.precision(.fractionLength(2)))) s",
                                  systemImage: "viewfinder").lineLimit(2)
                        } else {
                            Label(reference.file.itemName,
                                  systemImage: reference.role == .sourceVideo ? "film" : "paperclip").lineLimit(1)
                        }
                    }
                    if references.contains(where: { $0.role == .sourceVideo }) {
                        LuttyRowNote("The whole MP4 is sent, with its sound and any location or camera details stored in it.",
                                     font: LuttyTheme.captionFont)
                    } else if quote.request.stripReferenceMetadata != false {
                        LuttyRowNote("Lutty removes location, camera and other details before sending.",
                                     font: LuttyTheme.captionFont)
                    } else {
                        LuttyRowNote("Location, camera and other details stored in these files are sent too.",
                                     font: LuttyTheme.captionFont)
                    }
                }
            }
            if !quote.warnings.isEmpty {
                ForEach(quote.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(LuttyTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let limitReached, quote.canSubmit {
                HStack(spacing: 8) {
                    Label(limitReached.message(), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(LuttyTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Change Limit…") { settingLimit.value = true }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .optionTooltip("Change Limit", detail: "Set how much Lutty may spend. Nothing is sent when you do.")
                }
            }
            Text("Nothing has been sent yet. When you approve, OpenRouter receives your description and any files listed above.")
                .font(.callout).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without sending or paying for anything.",
                    role: .cancel
                ) { dismiss() }
                Button(approveTitle) {
                    submit(quote)
                    dismiss()
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .disabled(!quote.canSubmit || limitReached != nil)
                .accessibilityIdentifier("lutty.generation.review.approve")
                .optionTooltip(approveTitle, detail: "Send this request to OpenRouter and pay for the result.")
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(LuttyTheme.inspector)
        .sheet(isPresented: $settingLimit.value) { GenerationBudgetSheet(model: model, suggestsLimit: true) }
    }
}

struct GenerationKeySheet: View {
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft = Draft()

    @MainActor private final class Draft: ObservableObject {
        @Published var key = ""
        @Published var saving = false
        @Published var lookup: Task<Void, Never>?
        @Published var limit = GenerationLimitChoice(budget: .init(), alreadyConnected: false)
        @Published var cloudAIOn = false
        @Published var showsOtherWays = false
        @Published var confirmingDisconnect = false
        @Published var loaded = false
        @Published var failed = false
        /// Whether a key was already in use when the sheet opened. A failed attempt from here doesn't change it.
        var alreadyConnected = false
        /// What the sheet opened with, so Save is offered only for a real change.
        var original: (limit: GenerationLimitChoice, cloudAIOn: Bool)?
    }

    private var busy: Bool { draft.saving || draft.lookup != nil }
    private var connected: Bool { model.credentialSource != .disconnected || model.hasCredential }
    private var typedKey: String { draft.key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var choices: GenerationWorkspace.ConnectionChoices {
        .init(limit: draft.limit.toSave(openedWith: draft.original?.limit, alreadyConnected: draft.alreadyConnected),
              cloudAIOn: draft.cloudAIOn)
    }

    private var changed: Bool {
        guard let original = draft.original else { return false }
        return original.limit != draft.limit || original.cloudAIOn != draft.cloudAIOn
    }

    private var canSave: Bool {
        !busy && draft.loaded && draft.limit.isValid && (!typedKey.isEmpty || (connected && changed))
    }

    private var status: (text: String, symbol: String)? {
        if model.keyRejected { return ("OpenRouter didn’t accept this key", "exclamationmark.triangle") }
        if model.credentialSource == .gopass {
            return model.hasCredential ? ("Connected through gopass", "lock.shield") : ("Set to use gopass", "lock.shield")
        }
        return model.hasCredential ? ("Key saved in your Mac’s keychain", "checkmark.shield") : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(connected ? "OpenRouter Key" : "Connect OpenRouter").font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let status {
                Label(status.text, systemImage: status.symbol)
            } else {
                Text("Cloud AI uses OpenRouter, a paid service. You pay OpenRouter for what you make.")
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 5) {
                SecureField(connected ? "New key" : "OpenRouter key", text: $draft.key)
                    .disabled(busy)
                    .accessibilityIdentifier("lutty.generation.key.field")
                HStack(spacing: 8) {
                    Text("Stored in your Mac’s keychain.")
                        .font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    Button("Get a Key from OpenRouter") { OpenRouterPage.keys.open() }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .accessibilityHint("Opens your browser.")
                        .optionTooltip("Get a Key from OpenRouter", detail: "Opens the keys page on openrouter.ai in your browser.")
                }
            }
            LuttyDivider()
            limitControls
            LuttyDivider()
            LuttyToggleRow(
                title: "Turn on Cloud AI",
                isOn: $draft.cloudAIOn,
                detail: "You can turn this off at any time in Settings › Cloud AI.",
                caption: draft.cloudAIOn
                    ? "Lutty will contact OpenRouter to check your key and load models and prices. No pictures are sent until you approve a cost."
                    : "Off: your key is saved, and Lutty doesn’t contact OpenRouter."
            )
            .disabled(busy)
            .accessibilityIdentifier("lutty.generation.key.cloudAI")
            LuttyDivider()
            otherWays
            if let usage = model.keyUsage {
                LabeledContent("Limit set on OpenRouter", value: usage.limitUSD.map { GenerationMoney.text($0, rounding: .down) } ?? "None")
                if let remaining = usage.remainingUSD {
                    LabeledContent("Left on this key", value: GenerationMoney.text(remaining, rounding: .down))
                }
            }
            if busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(draft.lookup != nil ? "Reading your key from gopass" : "Saving").foregroundStyle(LuttyTheme.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            GenerationNoticeBanner(model: model)
            if draft.failed { GenerationLimitRetry { await load() } }
            buttons
        }
        .padding(20)
        .frame(width: 460)
        .luttyFormControls()
        .background(LuttyTheme.inspector)
        .task { await load() }
        .onDisappear { draft.lookup?.cancel() }
    }

    private var limitControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttySegments(
                title: "Spending limit",
                selection: $draft.limit.limited,
                choices: [.init(true, "Limit"), .init(false, "No Limit")],
                showsTitle: true,
                detail: { $0 ? "Lutty stops before a request that could take you over this amount."
                    : "Lutty won’t stop you spending. A limit set on OpenRouter still applies." }
            )
            if draft.limit.limited {
                HStack(spacing: 6) {
                    TextField("Spending limit in US dollars", text: $draft.limit.amount)
                        .labelsHidden()
                        .frame(width: 90)
                        .accessibilityLabel("Spending limit in US dollars")
                        .accessibilityIdentifier("lutty.generation.key.limit")
                    Text("US dollars").foregroundStyle(LuttyTheme.secondary)
                }
                if !draft.limit.isValid {
                    LuttyRowNote("Type an amount above zero, or choose No Limit.")
                }
            }
            LuttyRowNote(draft.limit.limited
                ? "Counts what Lutty spent \(model.budget.periodText). You approve every cost as well."
                : "You still approve every cost before anything is sent.")
        }
        .disabled(busy || !draft.loaded)
    }

    private var otherWays: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                draft.showsOtherWays.toggle()
            } label: {
                Label("Other ways to connect", systemImage: draft.showsOtherWays ? "chevron.down" : "chevron.right")
            }
            .buttonStyle(LuttyLinkButtonStyle(quiet: true))
            .accessibilityValue(draft.showsOtherWays ? "Expanded" : "Collapsed")
            .optionTooltip("Other Ways to Connect", detail: "Use a key already on this Mac instead of pasting one.")
            if draft.showsOtherWays {
                if model.credentialSource != .gopass && !model.hasCredential {
                    Button("Use the Key in My Keychain", systemImage: "key") { connectFromKeychain() }
                        .disabled(busy || !draft.loaded || !draft.limit.isValid)
                        .optionTooltip("Use the Key in My Keychain", detail: "Use a key Lutty saved earlier on this Mac.")
                }
                HStack {
                    Button("Use gopass", systemImage: "lock") { connectFromGopass() }
                        .disabled(busy || !draft.loaded || !draft.limit.isValid)
                        .optionTooltip("Use gopass", detail: "Read the key from the gopass password manager each time it is needed.")
                    if let lookup = draft.lookup {
                        LuttyIconButton(
                            title: "Cancel Lookup",
                            systemImage: "xmark",
                            detail: "Stop reading the key from gopass.",
                            role: .cancel
                        ) { lookup.cancel() }
                    }
                }
                LuttyRowNote("gopass is a password manager for Terminal. Lutty looks for lutty/openrouter-api-key, then openrouter/api-key, and never stores the key itself.",
                             font: LuttyTheme.captionFont)
            }
        }
    }

    private var buttons: some View {
        HStack {
            if model.credentialSource != .disconnected {
                LuttyIconButton(
                    title: GenerationDisconnect.title,
                    systemImage: "trash",
                    detail: GenerationDisconnect.detail(model.credentialSource),
                    role: .destructive
                ) { draft.confirmingDisconnect = true }
                    .disabled(busy)
                    .generationDisconnectConfirmation(isPresented: $draft.confirmingDisconnect,
                                                      source: model.credentialSource, perform: disconnect)
            }
            if model.hasCredential {
                LuttyIconButton(
                    title: "Check Balance",
                    systemImage: "gauge.medium",
                    detail: settings.cloudAIEnabled
                        ? "Ask OpenRouter how much is left on this key."
                        : "Turn on Cloud AI to check your balance."
                ) {
                    Task { await model.refreshKeyUsage() }
                }
                .disabled(busy || !settings.cloudAIEnabled)
            }
            Spacer()
            LuttyIconButton(
                title: "Cancel",
                systemImage: "xmark",
                detail: "Close without changing anything.",
                role: .cancel
            ) { dismiss() }
            Button(typedKey.isEmpty && connected ? "Save" : "Save Key") { save() }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
                .accessibilityIdentifier("lutty.generation.key.save")
                .optionTooltip("Save", detail: draft.cloudAIOn
                    ? "Save these choices and use Cloud AI."
                    : "Save these choices. Cloud AI stays off.")
        }
    }

    /// Reads the current limit before showing one, so an existing setup never looks as if it had a limit it lacks.
    private func load() async {
        guard !draft.loaded else { return }
        draft.cloudAIOn = settings.cloudAIEnabled
        if draft.failed { model.clearNotice() }
        draft.failed = false
        guard await model.readBudget() else {
            draft.failed = true
            return
        }
        draft.alreadyConnected = connected
        draft.limit = GenerationLimitChoice(budget: model.budget, alreadyConnected: draft.alreadyConnected)
        draft.original = (draft.limit, draft.cloudAIOn)
        draft.loaded = true
    }

    private func connectFromGopass() {
        guard !busy, draft.loaded else { return }
        let choices = self.choices
        draft.lookup = Task {
            let connected = await model.connectFromGopass(choices)
            draft.lookup = nil
            if connected, !Task.isCancelled { dismiss() }
        }
    }

    private func connectFromKeychain() {
        guard draft.loaded else { return }
        finish { await model.connectFromKeychain($0) }
    }

    private func save() {
        guard canSave else { return }
        let key = typedKey
        finish { await key.isEmpty ? model.updateConnection($0) : model.updateKey(key, $0) }
    }

    private func disconnect() {
        draft.saving = true
        Task {
            let updated = await model.updateKey(nil)
            draft.key = ""
            draft.saving = false
            if updated { dismiss() }
        }
    }

    private func finish(_ work: @escaping @MainActor (GenerationWorkspace.ConnectionChoices) async -> Bool) {
        let choices = self.choices
        draft.saving = true
        Task {
            let saved = await work(choices)
            draft.saving = false
            if saved {
                draft.key = ""
                dismiss()
            }
        }
    }
}

/// Disconnect OpenRouter… reads the same in Settings and in the key sheet, and always asks first.
enum GenerationDisconnect {
    static let title = "Disconnect OpenRouter…"

    static func detail(_ source: GenerationWorkspace.CredentialSource) -> String {
        source == .gopass
            ? "Stop reading the key from gopass. gopass keeps it."
            : "Delete the key from your Mac’s keychain. It keeps working on OpenRouter until you delete it there."
    }

    static func message(_ source: GenerationWorkspace.CredentialSource) -> String {
        source == .gopass
            ? "Lutty stops reading your key from gopass, and gopass keeps it. Your spending limit and history stay."
            : "The key is deleted from this Mac. You can’t undo this. Your spending limit and history stay."
    }
}

extension View {
    func generationDisconnectConfirmation(isPresented: Binding<Bool>, source: GenerationWorkspace.CredentialSource,
                                          perform: @escaping () -> Void) -> some View {
        confirmationDialog("Disconnect OpenRouter?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Disconnect OpenRouter", role: .destructive, action: perform)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(GenerationDisconnect.message(source))
        }
    }
}

/// Shown when a sheet can't read the limits it would change. Saving stays off until it can.
private struct GenerationLimitRetry: View {
    let load: () async -> Void

    var body: some View {
        HStack {
            LuttyRowNote("Nothing can be saved until Lutty has read your spending limits.")
            Spacer(minLength: 4)
            Button("Try Again") { Task { await load() } }
                .accessibilityIdentifier("lutty.generation.limit.retry")
                .optionTooltip("Try Again", detail: "Read your spending limits again.")
        }
    }
}

struct GenerationBudgetSheet: View {
    @ObservedObject var model: GenerationWorkspace
    /// Opened with Set Limit…, so the suggested amount is already typed. Nothing changes until Save.
    var suggestsLimit = false
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft = Draft()

    @MainActor private final class Draft: ObservableObject {
        @Published var perJob = ""
        @Published var period = ""
        @Published var days = 30
        /// Until the current limits are read, Save would replace them with empty ones.
        @Published var loaded = false
        @Published var failed = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Spending Limits").font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Lutty stops before a request that could go over a limit. Limits also apply to the lutty command in Terminal. Leave an amount empty for no limit.")
                .font(.callout).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LuttyFormRow("For one request (US$)") {
                TextField("No limit", text: $draft.perJob)
                    .accessibilityLabel("Limit for one request in US dollars")
            }
            LuttyFormRow("In total (US$)") {
                TextField("No limit", text: $draft.period)
                    .accessibilityLabel("Total limit in US dollars")
                    .accessibilityIdentifier("lutty.generation.budget.period")
            }
            if draft.period.isEmpty {
                let suggested = GenerationBudget.suggestedMonthlyUSD
                Button("Use \(GenerationMoney.text(suggested)) a Month") {
                    draft.period = Self.entry(suggested)
                    draft.days = 30
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .optionTooltip("Suggested Limit", detail: "Fill in the amount Lutty suggests for new setups. Nothing changes until you save.")
            }
            Stepper(draft.days == 1 ? "Counts the last day" : "Counts the last \(draft.days) days", value: $draft.days, in: 1...365)
            LabeledContent("Spent from Lutty", value: "\(generationMoney(model.periodSpendUSD)) \(model.budget.periodText)")
            if let usage = model.keyUsage, let limit = usage.limitUSD {
                LabeledContent("Limit set on OpenRouter", value: GenerationMoney.text(limit, rounding: .down))
            }
            GenerationNoticeBanner(model: model)
            if draft.failed { GenerationLimitRetry { await load() } }
            HStack {
                Spacer()
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without changing your limits.",
                    role: .cancel
                ) { dismiss() }
                LuttyIconButton(
                    title: "Save Limits",
                    systemImage: "checkmark",
                    detail: "Use these limits from the next request.",
                    prominent: true,
                    showsTitle: true
                ) {
                    let budget = GenerationBudget(perJobUSD: amount(draft.perJob), periodUSD: amount(draft.period), periodDays: draft.days)
                    Task { if await model.updateBudget(budget) { dismiss() } }
                }
                .disabled(!draft.loaded || !valid(draft.perJob) || !valid(draft.period))
            }
        }
        .padding(20)
        .frame(width: 430)
        .luttyFormControls()
        .background(LuttyTheme.inspector)
        .task { await load() }
    }

    private func load() async {
        guard !draft.loaded else { return }
        if draft.failed { model.clearNotice() }
        draft.failed = false
        guard await model.readBudget() else {
            draft.failed = true
            return
        }
        draft.perJob = model.budget.perJobUSD.map(Self.entry) ?? ""
        draft.period = model.budget.periodUSD.map(Self.entry)
            ?? (suggestsLimit ? Self.entry(GenerationBudget.suggestedMonthlyUSD) : "")
        draft.days = model.budget.periodDays
        draft.loaded = true
    }

    private static func entry(_ amount: Decimal) -> String {
        amount.formatted(.number.grouping(.never).precision(.fractionLength(0...20)))
    }

    private func amount(_ value: String) -> Decimal? { try? Decimal(value, format: .number) }
    private func valid(_ value: String) -> Bool { value.isEmpty || (amount(value).map { $0 > 0 && !$0.isNaN } ?? false) }
}
