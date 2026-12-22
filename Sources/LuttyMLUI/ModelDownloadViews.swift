import LuttyCore
import SwiftUI
import LuttyDesignSystem
import LuttyAppServices

// Plan 00 stage 5: the building blocks every ML feature uses. `OnDeviceBadge` is the "where it runs" marker
// (Plan 65 UX-201: On-Device, never bare "local", "AI" or "ML", and engine detail lives in the badge tooltip
// rather than in ad-hoc captions). `InlineModelDownloadPrompt` downloads a missing model in place under the
// control that needs it, and `ModelActionButton` runs its action at once when the model is ready, or opens
// the prompt and runs the action automatically once the model installs.

/// The capsule that marks a feature as running on this Mac. Pass `detail` to name the engine or model in the
/// tooltip, such as "Camera motion is analysed with Vision registration."
package struct OnDeviceBadge: View {
    package var detail: String?

    private var tooltipDetail: String {
        let base = "Your photos, videos, and audio never leave this Mac. "
            + "Network access is used only to download verified model files."
        guard let detail, !detail.isEmpty else { return base }
        return "\(base) \(detail)"
    }

    package var body: some View {
        Label("On-Device", systemImage: "lock.shield")
            .labelStyle(OnDeviceBadgeLabelStyle())
            .font(LuttyTheme.captionFont.weight(.medium))
            .foregroundStyle(LuttyTheme.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(LuttyTheme.raised, in: Capsule())
            .overlay(Capsule().strokeBorder(LuttyTheme.divider, lineWidth: 1))
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(detail.map { "On-Device. Runs on this Mac. \($0)" }
                                ?? "On-Device. Runs on this Mac.")
            .optionTooltip("Runs on This Mac", detail: tooltipDetail)
    }

    package init(detail: String? = nil) {
        self.detail = detail
    }
}

/// Subtle Plan 94 badge marking data that came directly from a photo's embedded camera auxiliary data.
/// Shared by Depth Effects (depth maps) and Smart Masks (mattes); `detail` names which.
package struct FromCameraBadge: View {
    package var detail: String = "This data was captured by the camera and embedded in the photo."

    package var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "camera")
            Text("From camera")
        }
        .font(LuttyTheme.captionFont.weight(.medium))
        .foregroundStyle(LuttyTheme.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(LuttyTheme.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(LuttyTheme.divider, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("From camera. \(detail)")
        .optionTooltip("From Camera", detail: detail)
    }

    package init(
        detail: String = "This data was captured by the camera and embedded in the photo."
    ) {
        self.detail = detail
    }
}

private struct OnDeviceBadgeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}

/// A model's licence as a small capsule button, such as "Apache-2.0". It shows the model's verbatim notice.
package struct ModelLicenceBadge: View {
    package let spdx: String
    package let action: () -> Void

    package var body: some View {
        Button(action: action) {
            Text(spdx)
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(LuttyTheme.raised, in: Capsule())
                .overlay(Capsule().strokeBorder(LuttyTheme.divider, lineWidth: 1))
                .fixedSize()
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Licence \(spdx)")
        .accessibilityHint("Shows the full licence notice.")
        .optionTooltip("Licence · \(spdx)", detail: "Show the model’s full licence notice and acknowledgements.")
    }

    package init(spdx: String, action: @escaping () -> Void) {
        self.spdx = spdx
        self.action = action
    }
}

/// The inline card that downloads a missing model in place: name, exact size, on-device badge, licence, then
/// Download and Cancel. It switches in the same slot to progress, verification and optimisation, and shows the
/// offline, low-disk, unsupported and failed states with their actions.
package struct InlineModelDownloadPrompt: View {
    package let modelID: String
    @ObservedObject package var controller: ModelStoreController
    /// Collapses the card: Cancel before a download starts, or after a failure.
    package var dismiss: () -> Void
    /// Runs on the main actor once the model installs, such as the feature action that asked for it. It is
    /// withdrawn if the prompt leaves the screen first, and the action must re-check its target when it runs.
    package var onInstalled: (@MainActor () -> Void)?
    /// The feature's fallback when this Mac cannot run the model, shown as Use Basic Mode.
    package var basicMode: (() -> Void)?
    /// Optional feature fallback rendered once inside this card's own button rows, such as "Use Quick
    /// Subject", so callers never stack a second fallback button below the card. Takes precedence over
    /// `basicMode` on unsupported hardware.
    package var fallbackTitle: String? = nil
    package var onFallback: (() -> Void)? = nil
    @StateObject private var completions = PromptCompletions()

    package var body: some View {
        let state = controller.availability(modelID)
        Group {
            if let model = controller.descriptor(modelID) {
                content(model, state: state)
            } else {
                Label("Unknown model ‘\(modelID)’.", systemImage: "questionmark.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius).strokeBorder(LuttyTheme.divider, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.accessibilityLabel(state, name: controller.descriptor(modelID)?.displayName ?? modelID))
        .task { await controller.refreshIfNeeded() }
        // A feature action must not run against whatever is on screen after the person moved on.
        .onDisappear {
            for token in completions.tokens { controller.cancelCompletion(token) }
            completions.tokens.removeAll()
        }
    }

    /// Starts or retries the download, keeping the completion's token so it can be withdrawn.
    private func start(retrying: Bool) {
        let token = retrying ? controller.retry(modelID, completion: onInstalled)
            : controller.download(modelID, completion: onInstalled)
        if let token { completions.tokens.append(token) }
    }

    private static func accessibilityLabel(_ state: ModelAvailability, name: String) -> String {
        switch state {
        case .ready: "\(name) ready"
        case .active: "Downloading \(name)"
        case .failed: "\(name) download failed"
        case .offline: "\(name) download, offline"
        case .lowDisk: "\(name) download, not enough free space"
        case .unsupported, .unavailable: "\(name) unavailable on this Mac"
        case .needsRepair: "Repair \(name)"
        case .unknown, .missing: "Download \(name)"
        }
    }

    @ViewBuilder
    private func content(_ model: ModelDescriptor, state: ModelAvailability) -> some View {
        let size = model.sizeBytes.map(ModelFormat.bytes) ?? ""
        switch state {
        case .active(let activity):
            progress(model, activity: activity)
        case .offline:
            message(systemImage: "wifi.slash", tint: LuttyTheme.secondary,
                    text: "Offline — connect to download \(model.shortName) (\(size)).") {
                LuttyIconButton(title: "Retry", systemImage: "arrow.clockwise",
                                detail: "Check the connection and download again.", showsTitle: true) {
                    start(retrying: true)
                }
                fallbackButton
                cancelButton
            }
        case .lowDisk(let required, let available):
            message(systemImage: "exclamationmark.triangle.fill", tint: .orange,
                    text: "Not enough free space. Need \(ModelFormat.bytes(required)), "
                        + "\(ModelFormat.bytes(available)) free.") {
                if controller.openSettings != nil {
                    LuttyIconButton(title: "Settings › On-Device Models…", systemImage: "cpu",
                                    detail: "See what on-device models use and remove ones you don’t need.", showsTitle: true) {
                        controller.requestModelsSettings()
                    }
                }
                fallbackButton
                cancelButton
            }
        case .unsupported:
            message(systemImage: "info.circle", tint: LuttyTheme.secondary, text: model.requirement) {
                if onFallback != nil {
                    fallbackButton
                } else if let basicMode {
                    LuttyIconButton(title: "Use Basic Mode", systemImage: "wand.and.rays",
                                    detail: "Use the feature’s built-in method instead of the model.",
                                    showsTitle: true) {
                        basicMode()
                        dismiss()
                    }
                }
                cancelButton
            }
        case .failed(let text, let partial):
            message(systemImage: "exclamationmark.triangle.fill", tint: .orange, text: text) {
                LuttyIconButton(title: partial > 0 ? "Resume" : "Retry", systemImage: "arrow.clockwise",
                                detail: partial > 0 ? "Continue from \(ModelFormat.bytes(partial))."
                                    : "Download \(model.shortName) again.",
                                prominent: true, showsTitle: true) {
                    start(retrying: true)
                }
                fallbackButton
                cancelButton
            }
        case .unavailable(let reason):
            message(systemImage: "info.circle", tint: LuttyTheme.secondary, text: reason) {
                fallbackButton
                cancelButton
            }
        case .ready:
            Label("\(model.shortName) model is ready.", systemImage: "checkmark.circle")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
        case .unknown, .missing, .needsRepair:
            firstUse(model, state: state, size: size)
        }
    }

    private func firstUse(_ model: ModelDescriptor, state: ModelAvailability, size: String) -> some View {
        let partial: Int64 = if case .missing(let bytes) = state { bytes } else { 0 }
        let repair = if case .needsRepair = state { true } else { false }
        return VStack(alignment: .leading, spacing: 8) {
            Text(repair ? "Repair \(model.shortName) model · \(size)" : "Download \(model.shortName) model · \(size)")
                .font(LuttyTheme.bodyFont.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                OnDeviceBadge()
                if let spdx = model.license?.spdx, !spdx.isEmpty {
                    Text(spdx)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if partial > 0 {
                Text("\(ModelFormat.bytes(partial)) already downloaded; Download resumes.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            LuttyFlowLayout(spacing: 8, rowSpacing: 6) {
                Button {
                    start(retrying: false)
                } label: {
                    Text(partial > 0 ? "Resume" : repair ? "Repair" : "Download")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .disabled(state == .unknown)
                .accessibilityLabel("Download \(model.displayName), \(size)")
                .accessibilityHint("Downloads model weights from a verified source. Runs on this Mac.")
                .optionTooltip("Download \(model.shortName) Model",
                               detail: "\(size) from a pinned HTTPS source, verified by SHA-256. "
                                   + "Your media never leaves this Mac.")
                fallbackButton
                cancelButton
            }
        }
    }

    private func progress(_ model: ModelDescriptor, activity: ModelDownloadActivity) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(model.shortName) model")
                    .font(LuttyTheme.bodyFont.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if activity.phase != .cancelling {
                    LuttyIconButton(title: "Cancel \(model.displayName) download", systemImage: "xmark",
                                    detail: "Stops the download. Downloaded bytes are kept, so Download resumes.") {
                        controller.cancel(modelID)
                    }
                }
            }
            ModelProgressBar(model: model, activity: activity)
        }
    }

    /// The single in-card fallback action (`fallbackTitle` / `onFallback`), shown once in each button row.
    @ViewBuilder
    private var fallbackButton: some View {
        if let fallbackTitle, let onFallback {
            Button {
                onFallback()
                dismiss()
            } label: {
                Text(fallbackTitle).font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .accessibilityLabel(fallbackTitle)
            .optionTooltip(fallbackTitle, detail: "Use the feature’s built-in method instead of downloading the model.")
        }
    }

    private var cancelButton: some View {
        Button {
            controller.dismissFailure(modelID)
            dismiss()
        } label: {
            Text("Cancel").font(LuttyTheme.secondaryFont.weight(.medium))
        }
        .buttonStyle(LuttyButtonStyle())
        .optionTooltip("Cancel", detail: "Close without downloading.")
    }

    private func message<Actions: View>(systemImage: String, tint: Color, text: String,
                                        @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(text).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(tint)
            }
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.primary)
            .accessibilityElement(children: .combine)
            LuttyFlowLayout(spacing: 8, rowSpacing: 6) { actions() }
        }
    }

    package init(
        modelID: String,
        controller: ModelStoreController,
        dismiss: @escaping () -> Void,
        onInstalled: (@MainActor () -> Void)? = nil,
        basicMode: (() -> Void)? = nil,
        fallbackTitle: String? = nil,
        onFallback: (() -> Void)? = nil
    ) {
        self.modelID = modelID
        self.controller = controller
        self.dismiss = dismiss
        self.onInstalled = onInstalled
        self.basicMode = basicMode
        self.fallbackTitle = fallbackTitle
        self.onFallback = onFallback
    }
}

/// A download's determinate bar, or a stage bar while verifying and optimising, with its caption.
package struct ModelProgressBar: View {
    package let model: ModelDescriptor
    package let activity: ModelDownloadActivity

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch activity.phase {
            case .downloading:
                ProgressView(value: activity.fraction)
                    .accessibilityLabel("\(model.displayName) download")
                    .accessibilityValue("\(Int((activity.fraction * 100).rounded())) percent, "
                        + "\(ModelFormat.bytes(activity.bytesDownloaded)) of \(ModelFormat.bytes(activity.totalBytes))")
            case .queued:
                ProgressView(value: 0)
                    .accessibilityLabel("\(model.displayName) download")
                    .accessibilityValue("Queued")
            default:
                ProgressView()
                    .progressViewStyle(.linear)
                    .accessibilityLabel("\(model.displayName) download")
                    .accessibilityValue(activity.caption)
            }
            Text(activity.caption)
                .font(LuttyTheme.captionFont.monospaced())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
    }

    package init(model: ModelDescriptor, activity: ModelDownloadActivity) {
        self.model = model
        self.activity = activity
    }
}

/// The completion tokens an `InlineModelDownloadPrompt` has handed to the controller.
@MainActor private final class PromptCompletions: ObservableObject {
    var tokens: [UUID] = []
}

/// Whether a `ModelActionButton`'s prompt is open. Outside the generic view, so it stays non-generic.
@MainActor private final class ModelActionPromptModel: ObservableObject {
    @Published var prompting = false
}

/// A feature button that needs a model. When the model is installed, bundled or part of macOS it runs `action`;
/// otherwise it opens an `InlineModelDownloadPrompt` beneath itself and runs `action` once the model installs.
package struct ModelActionButton<ButtonLabel: View>: View {
    package let modelID: String
    @ObservedObject package var controller: ModelStoreController
    package var prominent = false
    /// Shown as Use Basic Mode when this Mac cannot run the model.
    package var basicMode: (() -> Void)?
    package let action: @MainActor () -> Void
    @ViewBuilder package let label: () -> ButtonLabel
    // SwiftUI's `@State` is a macro the Command Line Tools cannot expand, so view state lives in a small model.
    @StateObject private var model = ModelActionPromptModel()

    private var prompting: Bool {
        get { model.prompting }
        nonmutating set { model.prompting = newValue }
    }

    package init(modelID: String, controller: ModelStoreController, prominent: Bool = false,
         basicMode: (() -> Void)? = nil, action: @escaping @MainActor () -> Void,
         @ViewBuilder label: @escaping () -> ButtonLabel) {
        self.modelID = modelID
        self.controller = controller
        self.prominent = prominent
        self.basicMode = basicMode
        self.action = action
        self.label = label
    }

    package var body: some View {
        let state = controller.availability(modelID)
        VStack(alignment: .leading, spacing: 8) {
            Button(action: press) { label() }
                .buttonStyle(LuttyButtonStyle(prominent: prominent))
                .accessibilityValue(Self.accessibilityValue(state))
            if prompting || Self.showsProgress(state) {
                InlineModelDownloadPrompt(modelID: modelID, controller: controller, dismiss: { prompting = false },
                                          onInstalled: { [action] in action() }, basicMode: basicMode)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: prompting)
        .task { await controller.refreshIfNeeded() }
        .onChange(of: state == .ready) { _, ready in
            if ready { prompting = false }
        }
    }

    private func press() {
        switch controller.availability(modelID) {
        case .ready:
            prompting = false
            action()
        case .unknown:
            Task {
                await controller.refresh()
                if controller.isReady(modelID) { action() } else { prompting = true }
            }
        default:
            prompting.toggle()
        }
    }

    /// A download started elsewhere, such as from Settings, still shows its progress under the button.
    private static func showsProgress(_ state: ModelAvailability) -> Bool {
        if case .active = state { return true }
        return false
    }

    private static func accessibilityValue(_ state: ModelAvailability) -> String {
        switch state {
        case .ready, .unknown: ""
        case .active(let activity): activity.caption
        default: "Model not downloaded"
        }
    }
}

extension ModelActionButton where ButtonLabel == Label<Text, Image> {
    /// A titled button with an SF Symbol, such as "Click" with "cursorarrow.rays".
    package init(_ title: String, systemImage: String, modelID: String, controller: ModelStoreController,
         prominent: Bool = false, basicMode: (() -> Void)? = nil, action: @escaping @MainActor () -> Void) {
        self.init(modelID: modelID, controller: controller, prominent: prominent, basicMode: basicMode,
                  action: action) {
            Label(title, systemImage: systemImage)
        }
    }
}
