import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// The Remember My Tweaks row under Normalise Source: the "Auto Adjust + my tweaks" marker,
/// Remember My Tweaks and the update action. Internal names stay Personal Auto; only display strings changed (UX-002).
struct PersonalAutoControls: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let isOn = workspace.personalAutoIsOn
        let rememberAvailability = workspace.personalAutoRememberAvailability
        let updateAvailability = ActionAvailability.when(
            workspace.personalAutoUpdateAvailable,
            item: "Update Remembered Tweaks",
            requirement: !isOn ? "turn on Normalise Source first" : "already using your latest remembered tweaks"
        )
        let baselineAvailability = ActionAvailability.when(
            isOn,
            item: "Measure Changes From Here",
            requirement: "turn on Normalise Source first"
        )
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PersonalAutoBadge(workspace: workspace)
                LuttyIconButton(title: "Remember My Tweaks", systemImage: "person.crop.circle.badge.plus",
                                detail: rememberAvailability.tooltip(
                                    whenEnabled: "Saves how you tweaked Adjustments, so Auto Adjust includes it next time. "
                                        + "Applies per camera, Input Profile and media kind."
                                ),
                                showsTitle: true, action: workspace.reviewPersonalAuto)
                    .disabled(rememberAvailability.isDisabled)
                LuttyIconMenu(title: "Remembered Tweaks Options", systemImage: "chevron.down",
                              detail: "Updates this file to your current remembered tweaks, or restarts measurement from here.") {
                    Button(updateAvailability.inlineLabel("Update Remembered Tweaks"), action: workspace.updateItemPersonalAuto)
                        .disabled(updateAvailability.isDisabled)
                        .help(updateAvailability.menuHelpTag ?? updateHelpText)
                    Button(baselineAvailability.inlineLabel("Measure Changes From Here"), action: workspace.restartPersonalAutoBaseline)
                        .disabled(baselineAvailability.isDisabled)
                        .help(baselineAvailability.menuHelpTag ?? "Measure Remember My Tweaks from the current Adjustments sliders.")
                }
                .disabled(workspace.selection == nil)
            }
            if let notice = workspace.personalAutoNotice {
                Text(notice)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(workspace.selection == nil)
        .onAppear(perform: workspace.presentPersonalAuto)
        .onChange(of: workspace.selection) { _, _ in
            workspace.personalAutoNotice = nil
            workspace.presentPersonalAuto()
        }
        .onChange(of: workspace.mediaInfoRevision) { _, _ in workspace.presentPersonalAuto() }
        .onChange(of: workspace.grade.input) { _, _ in workspace.presentPersonalAuto() }
        .onChange(of: isOn) { _, _ in workspace.presentPersonalAuto() }
    }

    private var updateHelpText: String {
        let target = workspace.personalAutoPreference?.key.map { " (\(PersonalAutoText.key($0)))" } ?? ""
        return workspace.grade.autoBias == nil
            ? "This file does not include your current remembered tweaks\(target)."
            : "This file keeps earlier remembered tweaks. Updating copies the current ones\(target)."
    }
}

/// Compact Remembered Tweaks status & capture row shown directly beside Auto Adjust in `Styles › Look › Adjustments`
/// (Plan 115 §2.4), keeping `"Auto Adjust + my tweaks"` truthful and one click away right where sliders are nudged.
struct AdjustmentsPersonalAutoBar: View {
    @ObservedObject var workspace: Workspace

    private var activeBias: AutoBias? {
        if workspace.personalAutoIsOn, let itemBias = workspace.grade.autoBias, !itemBias.isEmpty {
            return itemBias
        }
        return workspace.personalAutoPreference?.offset
    }

    private var showsRow: Bool {
        activeBias != nil || workspace.personalAutoBaseline != nil || workspace.personalAutoIsOn
    }

    var body: some View {
        Group {
            if showsRow {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let bias = activeBias {
                            let target = workspace.personalAutoPreference?.key.map { PersonalAutoText.key($0) }
                            let detail = [
                                target.map { "Applies to \($0)." },
                                PersonalAutoText.summary(bias),
                                workspace.personalAutoIsOn
                                    ? "Click to turn off remembered tweaks on this file."
                                    : "Auto Adjust and Enhance include these tweaks automatically. Click to manage in Settings.",
                            ].compactMap { $0 }.joined(separator: "\n")
                            Button {
                                if workspace.personalAutoIsOn && workspace.grade.autoBias != nil {
                                    workspace.clearItemPersonalAuto()
                                } else {
                                    workspace.requestedSettingsSection = .editing
                                    LuttySectionRegistry.open("settings.editing.myAuto")
                                    workspace.page = .settings
                                }
                            } label: {
                                Label("Auto Adjust + my tweaks", systemImage: "person.crop.circle.badge.checkmark")
                                    .font(LuttyTheme.captionFont.weight(.medium))
                                    .foregroundStyle(LuttyTheme.accent)
                                    .lineLimit(1)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(LuttyTheme.accent.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Auto Adjust plus remembered tweaks")
                            .accessibilityValue(PersonalAutoText.summary(bias))
                            .optionTooltip("Auto Adjust + My Tweaks", detail: detail)
                        }

                        if workspace.personalAutoBaseline != nil || workspace.personalAutoIsOn {
                            LuttyIconButton(
                                title: "Remember My Tweaks",
                                systemImage: "person.crop.circle.badge.plus",
                                detail: "Saves how you tweaked Adjustments after Auto Adjust or Normalise Source so Auto Adjust and Enhance include it next time.",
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
        .onReceive(NotificationCenter.default.publisher(for: .luttyAutoBiasStoreDidChange)) { _ in
            workspace.refreshPersonalAutoPreference()
        }
    }
}

struct PersonalAutoBadge: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.personalAutoIsOn, let bias = workspace.grade.autoBias {
            Button(action: workspace.clearItemPersonalAuto) {
                Text("Auto Adjust + my tweaks").font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .accessibilityLabel("Remembered tweaks included")
            .accessibilityValue(PersonalAutoText.summary(bias))
            .accessibilityHint("Turns off remembered tweaks for this file.")
            .optionTooltip("Auto Adjust + My Tweaks", detail: PersonalAutoText.summary(bias))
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
            Text(!workspace.personalAutoIsOn
                 ? "Measured from the last Auto Adjust result on this file. Future Auto Adjust and Enhance runs will include these tweaks."
                 : review.baseline.fromEnabling
                    ? "Measured from the Adjustments values when you turned on Normalise Source."
                    : "Normalise Source was already on, so this is measured from the Adjustments values when this file was shown in "
                        + "Styles. Earlier settings from before Normalise Source are not known.")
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
                    self.strengths = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.strength) })
                    self.message = nil
                case .failure(let error):
                    self.message = "Remembered tweaks could not be read: " + error.localizedDescription
                }
            }
        }

        /// Saves a strength shortly after the slider settles, so a drag writes the preferences once.
        func setStrength(_ value: Double, for entry: AutoBiasStore.Entry) {
            strengths[entry.key] = value
            strengthSaves[entry.key]?.cancel()
            strengthSaves[entry.key] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await self?.write { try $0.changeStrength(value, for: entry) }
            }
        }

        func remove(_ key: AutoBiasKey) {
            pendingRemoval = nil
            strengthSaves[key]?.cancel()
            Task { [weak self] in await self?.write { try $0.remove(key) } }
        }

        func importPreferences() {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            guard panel.runModal() == .OK, let file = panel.url else { return }
            for task in strengthSaves.values { task.cancel() }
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
                        return error.localizedDescription
                    }
                }.value
                self?.message = error.map { "Could not export remembered tweaks. " + $0 }
            }
        }

        private func write(_ change: @escaping @Sendable (AutoBiasStore) throws -> Void) async {
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try change(AutoBiasStore.shared)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure {
                strengths = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.strength) })
                message = "Remembered tweaks could not be changed. " + failure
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
            Text("Offsets Auto Adjust and Enhance add for each camera, Input Profile and kind. Edited files keep their saved offsets until you update them in Styles.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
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
