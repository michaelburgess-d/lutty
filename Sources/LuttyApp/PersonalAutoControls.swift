import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Remember My Tweaks and its options, for the Auto Adjust menu. Internal names stay Personal Auto; only display
/// strings changed (UX-002).
struct PersonalAutoMenuItems: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let isOn = workspace.personalAutoIsOn
        let remember = workspace.personalAutoRememberAvailability
        let update = ActionAvailability.when(
            workspace.personalAutoUpdateAvailable,
            item: "Update Remembered Tweaks",
            requirement: !isOn ? "turn on Normalise Source first" : "already using your latest remembered tweaks"
        )
        let baseline = ActionAvailability.when(
            isOn,
            item: "Measure Changes From Here",
            requirement: "turn on Normalise Source first"
        )
        Section("Remembered Tweaks") {
            Button(remember.inlineLabel("Remember My Tweaks…"), action: workspace.reviewPersonalAuto)
                .disabled(remember.isDisabled)
            Button(update.inlineLabel("Update Remembered Tweaks"), action: workspace.updateItemPersonalAuto)
                .disabled(update.isDisabled)
            if workspace.batchSelection.count > 1 {
                Button("Update Remembered Tweaks on \(workspace.batchSelection.count) Selected Files") {
                    workspace.updatePersonalAuto(for: Array(workspace.batchSelection), scope: .batch)
                }
                .disabled(workspace.personalAutoBatchUpdating)
            }
            Button(baseline.inlineLabel("Measure Changes From Here"), action: workspace.restartPersonalAutoBaseline)
                .disabled(baseline.isDisabled)
        }
    }
}

/// Compact Remembered Tweaks status & capture row shown directly beside Auto Adjust in `Styles › Look › Adjustments`
/// (Plan 115 §2.4), keeping `"Auto Adjust + my tweaks"` truthful and one click away right where sliders are nudged.
struct AdjustmentsPersonalAutoBar: View {
    @ObservedObject var workspace: Workspace

    private var showsRow: Bool {
        workspace.personalAutoActiveItemBias != nil
            || workspace.personalAutoSavedPreviewBias != nil
            || workspace.personalAutoBaseline != nil
            || workspace.personalAutoIsOn
            || workspace.personalAutoUpdateAvailable
            || workspace.personalAutoNotice != nil
    }

    var body: some View {
        Group {
            if showsRow {
                VStack(alignment: .leading, spacing: 4) {
                    LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                        if let bias = workspace.personalAutoActiveItemBias {
                            let source = workspace.personalAutoIsOn && workspace.grade.picture.autoTweaks.isEmpty
                                ? "Normalise Source" : "Auto Adjust"
                            let detail = [
                                PersonalAutoText.summary(bias),
                                "Click to turn off remembered tweaks on this file. ⌘Z brings them back.",
                            ].joined(separator: "\n")
                            LuttyChip(
                                "\(source) + my tweaks",
                                icon: "person.crop.circle.badge.checkmark",
                                detail: detail,
                                isSelected: true,
                                action: workspace.clearItemPersonalAuto
                            )
                            .accessibilityLabel("\(source) plus remembered tweaks")
                            .accessibilityValue(PersonalAutoText.summary(bias))
                        } else if let bias = workspace.personalAutoSavedPreviewBias {
                            let target = workspace.personalAutoPreference?.key.map { PersonalAutoText.key($0) }
                            let detail = [
                                target.map { "Saved for \($0)." },
                                PersonalAutoText.summary(bias),
                                "Auto Adjust and Enhance include these tweaks automatically. Click to manage in Settings.",
                            ].compactMap { $0 }.joined(separator: "\n")
                            LuttyChip(
                                "Remembered tweaks ready",
                                icon: "person.crop.circle",
                                detail: detail,
                                isSelected: false
                            ) {
                                workspace.requestedSettingsSection = .editing
                                LuttySectionRegistry.open("settings.editing.myAuto")
                                workspace.page = .settings
                            }
                            .accessibilityLabel("Remembered tweaks ready")
                            .accessibilityValue(PersonalAutoText.summary(bias))
                        }

                        if workspace.personalAutoUpdateAvailable {
                            LuttyIconButton(
                                title: "Update Remembered Tweaks",
                                systemImage: "arrow.triangle.2.circlepath",
                                detail: "Copy your latest remembered tweaks onto this file. ⌘Z restores the previous offset.",
                                showsTitle: true,
                                action: workspace.updateItemPersonalAuto
                            )
                        }

                        if workspace.personalAutoBaseline != nil || workspace.personalAutoIsOn {
                            LuttyIconButton(
                                title: "Remember My Tweaks",
                                systemImage: "person.crop.circle.badge.plus",
                                detail: "Saves how you tweaked Adjustments after Auto Adjust, Enhance or Normalise Source so Auto Adjust and Enhance include it next time.",
                                showsTitle: true,
                                action: workspace.reviewPersonalAuto
                            )
                            .disabled(workspace.personalAutoRememberAvailability.isDisabled)
                        }
                    }

                    if let notice = workspace.personalAutoNotice {
                        Text(notice)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .onAppear(perform: workspace.presentPersonalAuto)
        .onChange(of: workspace.selection) { _, _ in
            workspace.personalAutoNotice = nil
            workspace.presentPersonalAuto()
        }
        .onChange(of: workspace.mediaInfoRevision) { _, _ in workspace.presentPersonalAuto() }
        .onChange(of: workspace.grade.input) { _, _ in workspace.presentPersonalAuto() }
        .onChange(of: workspace.personalAutoIsOn) { _, _ in workspace.presentPersonalAuto() }
    }
}

/// Dismissible Stage 2 suggestion shown directly below the Enhance bar when the same direction of tweak
/// has followed Auto Adjust on five different files from the same camera and kind.
struct PersonalAutoSuggestionBanner: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Group {
            if let suggestion = workspace.personalAutoSuggestion,
               Workspace.enhanceTabs.contains(workspace.page) {
                let target = PersonalAutoText.key(suggestion.key.autoBiasKey)
                let summary = PersonalAutoText.summary(suggestion.offset)
                LuttyBanner(
                    severity: .info,
                    title: "Remembered Tweaks for \(target)",
                    message: "\(suggestion.prompt) (\(summary))",
                    systemImage: "sparkles",
                    actionTitle: "Remember My Tweaks",
                    action: workspace.acceptPersonalAutoSuggestion,
                    dismissal: .dismiss(workspace.dismissPersonalAutoSuggestion)
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .accessibilityIdentifier("lutty.enhance.personalAutoSuggestion")
            }
        }
        .onAppear { syncIfNeeded() }
        .onChange(of: workspace.selection) { _, _ in syncIfNeeded() }
        .onChange(of: workspace.mediaInfoRevision) { _, _ in syncIfNeeded() }
    }

    private func syncIfNeeded() {
        guard let selection = workspace.selection else {
            workspace.personalAutoSuggestion = nil
            return
        }
        if workspace.personalAutoPreference?.source != selection
            || workspace.personalAutoPreference?.infoRevision != workspace.mediaInfoRevision {
            workspace.presentPersonalAuto()
        }
    }
}

/// Reviews the offset Remember My Tweaks will save, and where it applies.
struct PersonalAutoReviewSheet: View {
    @ObservedObject var workspace: Workspace
    let review: PersonalAutoReview
    @StateObject private var options = Options()

    @MainActor private final class Options: ObservableObject {
        @Published var includeFallback = false
        @Published var applyHere = true
    }

    var body: some View {
        let target = PersonalAutoText.key(review.saveKey)
        VStack(alignment: .leading, spacing: 12) {
            Text("Remember My Tweaks").font(LuttyTheme.sectionFont)
            Text("Remembered tweaks for \(target)").font(LuttyTheme.bodyFont)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                ForEach(PersonalAutoText.rows(review.offset)) { row in
                    GridRow {
                        Text(row.control.personalAutoTitle)
                        Text(PersonalAutoText.value(row.control, row.offset)).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(LuttyTheme.bodyFont)
            Text(!workspace.personalAutoIsOn || review.baseline.applied != nil
                 ? "Measured from the last Auto Adjust result on this file. Future Auto Adjust and Enhance runs will include these tweaks."
                 : review.baseline.fromEnabling
                    ? "Measured from the Adjustments values when you turned on Normalise Source."
                    : "Measured from the Adjustments values when this file was shown in Styles, or when you chose Measure Changes "
                        + "From Here.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(review.camera != nil
                   ? "Also use for all \(PersonalAutoText.kind(review.kind, plural: true)) from cameras without their own setting"
                   : "Also use for all \(PersonalAutoText.kind(review.kind, plural: true)) without their own setting",
                   isOn: $options.includeFallback)
            if workspace.personalAutoIsOn {
                Toggle("Use on this file now", isOn: $options.applyHere)
                    .accessibilityHint("Moves the change from the sliders into your remembered tweaks, so the picture stays the same.")
                Text(options.applyHere
                     ? "The picture stays the same: these changes move from the sliders into your remembered tweaks."
                     : "Only the preference is saved. This file keeps its current edit.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without saving remembered tweaks.",
                    role: .cancel,
                    showsTitle: true
                ) {
                    workspace.personalAutoReview = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                LuttyIconButton(
                    title: "Save",
                    systemImage: "checkmark",
                    detail: "Save these remembered tweaks for future Auto Adjust and Enhance runs.",
                    prominent: true,
                    showsTitle: true
                ) {
                    workspace.savePersonalAuto(
                        review,
                        includeFallback: options.includeFallback,
                        applyHere: workspace.personalAutoIsOn && options.applyHere
                    )
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .luttyFormControls()
        .padding(16)
        .frame(width: 380)
        .background(LuttyTheme.inspector)
    }
}

/// Settings › Editing › Remembered Tweaks: each saved offset with its camera, Input Profile and kind,
/// a strength slider and Remove.
struct PersonalAutoSettings: View {
    /// False where a surrounding disclosure already says Remembered Tweaks.
    var showsTitle = true
    @StateObject private var model = Model()

    init(showsTitle: Bool = true) {
        self.showsTitle = showsTitle
    }

    @MainActor
    private final class Model: ObservableObject {
        @Published var entries: [AutoBiasStore.Entry] = []
        @Published var strengths: [AutoBiasKey: Double] = [:]
        @Published var message: String?
        @Published var pendingRemoval: AutoBiasKey?
        private var request = 0
        private var strengthSaves: [AutoBiasKey: Task<Void, Never>] = [:]

        func load() {
            request += 1
            let current = request
            Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try AutoBiasStore.shared.entries() }
                }.value
                guard let self, self.request == current else { return }
                switch result {
                case .success(let entries):
                    self.entries = entries
                    // A slider still waiting to be saved keeps its place.
                    self.strengths = Dictionary(uniqueKeysWithValues: entries.map {
                        ($0.key, self.strengthSaves[$0.key] == nil ? $0.strength : self.strengths[$0.key] ?? $0.strength)
                    })
                    self.message = nil
                case .failure(let error):
                    self.message = FailureText(doing: "read your remembered tweaks", error: error).text
                }
            }
        }

        /// Saves a strength shortly after the slider settles, so a drag writes the preferences once.
        func setStrength(_ value: Double, for entry: AutoBiasStore.Entry) {
            strengths[entry.key] = value
            strengthSaves[entry.key]?.cancel()
            // Holds the model, so closing Settings straight after a drag still saves it.
            strengthSaves[entry.key] = Task { [self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                strengthSaves[entry.key] = nil
                await write { try $0.changeStrength(value, for: entry) }
            }
        }

        func remove(_ key: AutoBiasKey) {
            pendingRemoval = nil
            strengthSaves.removeValue(forKey: key)?.cancel()
            Task { [weak self] in await self?.write { try $0.remove(key) } }
        }

        func importPreferences() {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            guard panel.runModal() == .OK, let file = panel.url else { return }
            for task in strengthSaves.values { task.cancel() }
            strengthSaves = [:]
            Task { [weak self] in await self?.write { try $0.importPreferences(from: file) } }
        }

        func exportPreferences() {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "Lutty Personal Auto.json"
            guard panel.runModal() == .OK, let file = panel.url else { return }
            Task { [weak self] in
                let error = await Task.detached(priority: .utility) { () -> String? in
                    do {
                        try AutoBiasStore.shared.exportPreferences(to: file)
                        return nil
                    } catch {
                        return FailureText(doing: "export your remembered tweaks",
                                           unaffected: "They are still saved in Lutty.", error: error).text
                    }
                }.value
                self?.message = error
            }
        }

        private func write(_ change: @escaping @Sendable (AutoBiasStore) throws -> Void) async {
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try change(AutoBiasStore.shared)
                    return nil
                } catch {
                    return FailureText(doing: "change your remembered tweaks", error: error).text
                }
            }.value
            if let failure {
                strengths = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.strength) })
                message = failure
            } else {
                NotificationCenter.default.post(name: .luttyAutoBiasStoreDidChange, object: nil)
                load()
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if showsTitle { Text("Remembered Tweaks").font(LuttyTheme.sectionFont) }
                Spacer()
                LuttyIconButton(title: "Import Remembered Tweaks", systemImage: "square.and.arrow.down",
                                detail: "Import offsets and replace matching camera, Input Profile and kind preferences.",
                                action: model.importPreferences)
                LuttyIconButton(title: "Export Remembered Tweaks", systemImage: "square.and.arrow.up",
                                detail: "Save your remembered tweaks to a JSON file.",
                                action: model.exportPreferences)
            }
            Text("Offsets Auto Adjust and Enhance add for each camera, Input Profile and kind. Edited files keep their offsets until you choose Update Remembered Tweaks, or run Auto Adjust or Enhance again.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message = model.message {
                LuttyBanner(severity: .warning, message: message, dismissal: .dismiss { model.message = nil })
            }
            if model.entries.isEmpty {
                Text("No remembered tweaks saved. Choose Remember My Tweaks beside Auto Adjust or Normalise Source in Styles.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            }
            ForEach(model.entries, id: \.key) { entry in
                row(entry)
            }
        }
        .onAppear(perform: model.load)
        .confirmationDialog("Remove these remembered tweaks?", isPresented: Binding(
            get: { model.pendingRemoval != nil }, set: { if !$0 { model.pendingRemoval = nil } }
        ), presenting: model.pendingRemoval) { key in
            Button("Remove", role: .destructive) { model.remove(key) }
        } message: { key in
            Text("Auto Adjust stops adding them for \(PersonalAutoText.key(key)). Files already edited keep their copy.")
        }
    }

    private func row(_ entry: AutoBiasStore.Entry) -> some View {
        let title = PersonalAutoText.key(entry.key)
        let strength = Binding(get: { model.strengths[entry.key] ?? entry.strength },
                               set: { model.setStrength($0, for: entry) })
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(LuttyTheme.bodyFont.weight(.medium))
                Spacer()
                LuttyIconButton(
                    title: "Remove Remembered Tweaks for \(title)",
                    systemImage: "trash",
                    detail: "Delete the remembered tweaks saved for \(title).",
                    role: .destructive
                ) {
                    model.pendingRemoval = entry.key
                }
            }
            Text(PersonalAutoText.summary(entry.offset))
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LuttySlider(title: "Strength", value: strength, range: 0...1, step: 0.05,
                        readout: strength.wrappedValue.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 1, accessibilityTitle: "Strength for \(title)")
        }
        .padding(8)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
    }
}
