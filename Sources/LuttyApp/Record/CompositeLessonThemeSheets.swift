import AppKit
import LuttyComposite
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Modal sheets for saving, renaming, removing and replacing missing fonts in Composite lesson themes.
@MainActor
struct CompositeLessonThemeSheetHost: View {
    @ObservedObject var composite: CompositeWorkspace
    let sheet: CompositeWorkspace.LessonThemeSheet

    var body: some View {
        switch sheet {
        case .save(let initialName):
            SaveCompositeLessonThemeSheet(composite: composite, initialName: initialName)
        case .rename(let currentName):
            RenameCompositeLessonThemeSheet(composite: composite, currentName: currentName)
        case .remove(let saved):
            RemoveCompositeLessonThemeSheet(composite: composite, saved: saved)
        case .replaceMissingFonts(let saved, let missingFonts):
            ReplaceMissingFontsLessonThemeSheet(
                composite: composite,
                saved: saved,
                missingFonts: missingFonts
            )
        }
    }
}

// MARK: - Save as Theme

@MainActor
private struct SaveCompositeLessonThemeSheet: View {
    @ObservedObject var composite: CompositeWorkspace
    @StateObject private var nameText: ValueBox<String>
    @StateObject private var pendingReplaceName = ValueBox<String?>(nil)
    @StateObject private var errorText = ValueBox<String?>(nil)
    @FocusState private var fieldFocused: Bool

    init(composite: CompositeWorkspace, initialName: String) {
        self.composite = composite
        _nameText = StateObject(wrappedValue: ValueBox(initialName))
    }

    var body: some View {
        let trimmed = nameText.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = composite.lessonThemePreviewForSaving()
        let summary = preview.summary == "Default look" ? "default look" : preview.summary
        let keptNames = preview.keptUserNames
        let confirmingReplace = pendingReplaceName.value != nil

        LuttySheet(
            title: "Save Lesson Theme",
            subtitle: "Saves this lesson’s layouts, images, fonts, colours and title-card style (\(summary)) for reuse in other lessons. Recordings, timing, titles and names are never included.",
            primaryTitle: confirmingReplace ? "Replace" : "Save",
            primaryDisabled: trimmed.isEmpty,
            primaryDisabledReason: "Type a name first.",
            width: 400,
            onCancel: { composite.lessonThemeSheet = nil },
            onPrimary: { submit(replace: confirmingReplace) }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                LuttyFormRow("Name", field: true) {
                    TextField("Theme name", text: $nameText.value)
                        .textFieldStyle(.plain)
                        .font(LuttyTheme.bodyFont)
                        .padding(.horizontal, 10)
                        .frame(height: LuttyTheme.formControlHeight)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                .fill(LuttyTheme.canvas)
                        }
                        .focused($fieldFocused)
                        .onSubmit { submit(replace: confirmingReplace) }
                        .onChange(of: nameText.value) { _, _ in
                            pendingReplaceName.value = nil
                            errorText.value = nil
                        }
                        .accessibilityLabel("Theme name")
                        .accessibilityIdentifier("lutty.composite.themeSheet.saveName")
                }

                if !keptNames.isEmpty {
                    Text("Names kept in this theme: \(keptNames.joined(separator: ", "))")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("lutty.composite.themeSheet.keptNames")
                }

                if let existing = pendingReplaceName.value {
                    LuttyBanner(
                        severity: .warning,
                        title: "Replace “\(existing)”?",
                        message: "A theme with that name already exists. Replacing it updates the saved theme only; lessons that already use it won’t change.",
                        dismissal: .dismiss { pendingReplaceName.value = nil }
                    )
                    .accessibilityIdentifier("lutty.composite.themeSheet.replacePrompt")
                }

                if let error = errorText.value {
                    LuttyBanner(
                        severity: .warning,
                        message: error,
                        dismissal: .dismiss { errorText.value = nil }
                    )
                    .accessibilityIdentifier("lutty.composite.themeSheet.error")
                }
            }
        }
        .onAppear {
            fieldFocused = true
            DispatchQueue.main.async {
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Save Lesson Theme")
        .accessibilityIdentifier("lutty.composite.themeSheet.save")
    }

    private func submit(replace: Bool) {
        errorText.value = nil
        do {
            _ = try composite.saveCurrentLessonTheme(named: nameText.value, replace: replace)
            composite.lessonThemeSheet = nil
        } catch let conflict as CompositeLessonThemeExistsError {
            pendingReplaceName.value = conflict.existingName
        } catch {
            errorText.value = FailureText.plainReason(for: error)
        }
    }
}

// MARK: - Rename Theme

@MainActor
private struct RenameCompositeLessonThemeSheet: View {
    @ObservedObject var composite: CompositeWorkspace
    let currentName: String
    @StateObject private var nameText: ValueBox<String>
    @StateObject private var errorText = ValueBox<String?>(nil)
    @FocusState private var fieldFocused: Bool

    init(composite: CompositeWorkspace, currentName: String) {
        self.composite = composite
        self.currentName = currentName
        _nameText = StateObject(wrappedValue: ValueBox(currentName))
    }

    var body: some View {
        let trimmed = nameText.value.trimmingCharacters(in: .whitespacesAndNewlines)

        LuttySheet(
            title: "Rename Theme",
            subtitle: "Renames “\(currentName)” in your saved themes. Lessons that already use it won’t change.",
            primaryTitle: "Rename",
            primaryDisabled: trimmed.isEmpty,
            primaryDisabledReason: "Type a name first.",
            width: 370,
            onCancel: { composite.lessonThemeSheet = nil },
            onPrimary: { submit() }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                LuttyFormRow("Name", field: true) {
                    TextField("Theme name", text: $nameText.value)
                        .textFieldStyle(.plain)
                        .font(LuttyTheme.bodyFont)
                        .padding(.horizontal, 10)
                        .frame(height: LuttyTheme.formControlHeight)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                .fill(LuttyTheme.canvas)
                        }
                        .focused($fieldFocused)
                        .onSubmit { submit() }
                        .onChange(of: nameText.value) { _, _ in
                            errorText.value = nil
                        }
                        .accessibilityLabel("New theme name")
                        .accessibilityIdentifier("lutty.composite.themeSheet.renameName")
                }

                if let error = errorText.value {
                    LuttyBanner(
                        severity: .warning,
                        message: error,
                        dismissal: .dismiss { errorText.value = nil }
                    )
                    .accessibilityIdentifier("lutty.composite.themeSheet.renameError")
                }
            }
        }
        .onAppear {
            fieldFocused = true
            DispatchQueue.main.async {
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rename Theme")
        .accessibilityIdentifier("lutty.composite.themeSheet.rename")
    }

    private func submit() {
        errorText.value = nil
        do {
            _ = try composite.renameLessonTheme(currentName, to: nameText.value)
            composite.lessonThemeSheet = nil
        } catch {
            errorText.value = FailureText.plainReason(for: error)
        }
    }
}

// MARK: - Remove Theme

@MainActor
private struct RemoveCompositeLessonThemeSheet: View {
    @ObservedObject var composite: CompositeWorkspace
    let saved: SavedCompositeLessonTheme
    @StateObject private var errorText = ValueBox<String?>(nil)

    var body: some View {
        LuttySheet(
            title: "Remove “\(saved.name)”?",
            subtitle: "This removes “\(saved.name)” (\(saved.theme.summary)) from your saved themes. Lessons that already use it won’t change.",
            primaryTitle: "Remove Theme",
            width: 380,
            onCancel: { composite.lessonThemeSheet = nil },
            onPrimary: { confirmRemove() }
        ) {
            if let error = errorText.value {
                LuttyBanner(
                    severity: .warning,
                    message: error,
                    dismissal: .dismiss { errorText.value = nil }
                )
                .accessibilityIdentifier("lutty.composite.themeSheet.removeError")
            } else {
                Text("This can’t be undone.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Remove Theme")
        .accessibilityIdentifier("lutty.composite.themeSheet.remove")
    }

    private func confirmRemove() {
        errorText.value = nil
        do {
            try composite.removeLessonTheme(named: saved.name)
            composite.lessonThemeSheet = nil
        } catch {
            errorText.value = FailureText.plainReason(for: error)
        }
    }
}

// MARK: - Missing Font Replacement

@MainActor
private struct ReplaceMissingFontsLessonThemeSheet: View {
    private static let fontNames: [String] = {
        let installed = CompositeLessonTheme.installedFontFamilies()
        return installed.isEmpty ? ["Helvetica Neue"] : installed
    }()
    private static let fontChoices = fontNames.map { LuttyChoice($0, $0) }
    private static let fallbackFont: String = fontNames.contains("Helvetica Neue")
        ? "Helvetica Neue"
        : (fontNames.first ?? "Helvetica Neue")

    @ObservedObject var composite: CompositeWorkspace
    let saved: SavedCompositeLessonTheme
    let missingFonts: [String]

    @StateObject private var replacements: ValueBox<[String: String]>

    init(
        composite: CompositeWorkspace,
        saved: SavedCompositeLessonTheme,
        missingFonts: [String]
    ) {
        self.composite = composite
        self.saved = saved
        self.missingFonts = missingFonts
        let initial = Dictionary(uniqueKeysWithValues: missingFonts.map { ($0, Self.fallbackFont) })
        _replacements = StateObject(wrappedValue: ValueBox(initial))
    }

    private var title: String {
        missingFonts.count > 1
            ? "Missing Fonts in “\(saved.name)”"
            : "Missing Font in “\(saved.name)”"
    }

    private var subtitle: String {
        if missingFonts.count == 1, let only = missingFonts.first {
            return "“\(only)” isn’t installed on this Mac. Choose a replacement before applying “\(saved.name)”."
        }
        let quoted = missingFonts.map { "“\($0)”" }.joined(separator: ", ")
        return "\(quoted) aren’t installed on this Mac. Choose replacements before applying “\(saved.name)”."
    }

    var body: some View {
        LuttySheet(
            title: title,
            subtitle: subtitle,
            primaryTitle: "Apply Theme",
            width: 410,
            onCancel: { composite.lessonThemeSheet = nil },
            onPrimary: { applyWithReplacements() }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                ForEach(missingFonts, id: \.self) { missing in
                    let label = missingFonts.count == 1 ? "Replacement font" : missing
                    LuttyPicker(
                        label,
                        selection: Binding(
                            get: { replacements.value[missing] ?? Self.fallbackFont },
                            set: { replacements.value[missing] = $0 }
                        ),
                        choices: Self.fontChoices,
                        accessibilityTitle: "Replacement font for \(missing)"
                    )
                    .optionTooltip(
                        "Replacement Font",
                        detail: "Used in place of “\(missing)” when applying this theme."
                    )
                    .accessibilityIdentifier(
                        missingFonts.count == 1
                            ? "lutty.composite.themeSheet.replaceFont"
                            : "lutty.composite.themeSheet.replaceFont.\(missing)"
                    )
                }

                Text("Your saved theme “\(saved.name)” won’t be changed.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Replace Missing Font")
        .accessibilityIdentifier("lutty.composite.themeSheet.replaceFonts")
    }

    private func applyWithReplacements() {
        var resolved: [String: String] = [:]
        for missing in missingFonts {
            resolved[missing] = replacements.value[missing] ?? Self.fallbackFont
        }
        composite.lessonThemeSheet = nil
        composite.applyLessonTheme(saved, fontReplacements: resolved)
    }
}
