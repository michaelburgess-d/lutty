import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// The Personal Auto row under Source Auto: the "+ mine" marker, Make This My Auto and the update action.
struct PersonalAutoControls: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let isOn = workspace.personalAutoIsOn
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PersonalAutoBadge(workspace: workspace)
                LuttyIconButton(title: "Make This My Auto", systemImage: "person.crop.circle.badge.plus",
                                detail: "Save how you adjusted Picture after Auto, so Auto includes it next time.",
                                showsTitle: true, action: workspace.reviewPersonalAuto)
                    .disabled(!isOn)
                LuttyIconMenu(title: "My Auto Options", systemImage: "chevron.down",
                              detail: "Update this item to your current My Auto, or measure from here.") {
                    Button("Update to Current My Auto", action: workspace.updateItemPersonalAuto)
                        .disabled(!workspace.personalAutoUpdateAvailable)
                    Button("Measure Changes From Here", action: workspace.restartPersonalAutoBaseline)
                        .disabled(!isOn)
                }
                .disabled(workspace.selection == nil)
            }
            if workspace.personalAutoUpdateAvailable {
                Button("Update to Current My Auto", action: workspace.updateItemPersonalAuto)
                    .buttonStyle(.link)
                    .font(LuttyTheme.secondaryFont)
                    .help(updateHelpText)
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
        .sheet(item: $workspace.personalAutoReview) { review in
            PersonalAutoReviewSheet(workspace: workspace, review: review)
        }
    }

    private var updateHelpText: String {
        let target = workspace.personalAutoPreference?.key.map { " (\(PersonalAutoText.key($0)))" } ?? ""
        return workspace.grade.autoBias == nil
            ? "This item does not include your current My Auto\(target)."
            : "This item keeps an earlier My Auto. Updating copies the current one\(target)."
    }
}

struct PersonalAutoBadge: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.personalAutoIsOn, let bias = workspace.grade.autoBias {
            Button(action: workspace.clearItemPersonalAuto) {
                Text("+ mine").font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .accessibilityLabel("My Auto included")
            .accessibilityValue(PersonalAutoText.summary(bias))
            .accessibilityHint("Turns off My Auto for this item.")
            .optionTooltip("My Auto Included", detail: PersonalAutoText.summary(bias))
        }
    }
}

/// Reviews the offset Make This My Auto will save, and where it applies.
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
            Text("Make This My Auto").font(LuttyTheme.sectionFont)
            Text("My Auto for \(target)").font(LuttyTheme.bodyFont)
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
            Text(review.baseline.fromEnabling
                 ? "Measured from the Picture values when you turned on Auto."
                 : "Auto was already on, so this is measured from the Picture values when this item was shown in "
                    + "Styles. Earlier settings from before Auto are not known.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(review.camera != nil
                   ? "Also use for all \(PersonalAutoText.kind(review.kind, plural: true)) from cameras without their own setting"
                   : "Also use for all \(PersonalAutoText.kind(review.kind, plural: true)) without their own setting",
                   isOn: $options.includeFallback)
            Toggle("Use on this item now", isOn: $options.applyHere)
                .accessibilityHint("Moves the change from the sliders into My Auto, so the picture stays the same.")
            Text(options.applyHere
                 ? "The picture stays the same: these changes move from the sliders into My Auto."
                 : "Only the preference is saved. This item keeps its current edit.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                LuttyIconButton(title: "Cancel", systemImage: "xmark", role: .cancel, showsTitle: true) {
                    workspace.personalAutoReview = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                LuttyIconButton(title: "Save", systemImage: "checkmark", prominent: true, showsTitle: true) {
                    workspace.savePersonalAuto(review, includeFallback: options.includeFallback, applyHere: options.applyHere)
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

/// Settings › Tools › My Auto: each saved offset with its camera, input and kind, a strength slider and Remove.
struct PersonalAutoSettings: View {
    /// False where a surrounding disclosure already says My Auto.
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
                    self.message = "My Auto could not be read: " + error.localizedDescription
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
                self?.message = error.map { "Could not export My Auto. " + $0 }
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
                message = "My Auto could not be changed. " + failure
            } else {
                load()
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if showsTitle { Text("My Auto").font(LuttyTheme.sectionFont) }
                Spacer()
                LuttyIconButton(title: "Import My Auto", systemImage: "square.and.arrow.down",
                                detail: "Import offsets and replace matching camera, profile and kind preferences.",
                                action: model.importPreferences)
                LuttyIconButton(title: "Export My Auto", systemImage: "square.and.arrow.up",
                                action: model.exportPreferences)
            }
            Text("Offsets Auto adds for each camera, input and kind. Edited items keep their saved offsets until you update them in Styles.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
            }
            if model.entries.isEmpty {
                Text("No My Auto saved. Choose Make This My Auto beside Source Auto in Styles.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            }
            ForEach(model.entries, id: \.key) { entry in
                row(entry)
            }
        }
        .onAppear(perform: model.load)
        .confirmationDialog("Remove this My Auto?", isPresented: Binding(
            get: { model.pendingRemoval != nil }, set: { if !$0 { model.pendingRemoval = nil } }
        ), presenting: model.pendingRemoval) { key in
            Button("Remove", role: .destructive) { model.remove(key) }
        } message: { key in
            Text("Auto stops adding it for \(PersonalAutoText.key(key)). Items already edited keep their copy.")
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
                LuttyIconButton(title: "Remove My Auto for \(title)", systemImage: "trash", role: .destructive) {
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
