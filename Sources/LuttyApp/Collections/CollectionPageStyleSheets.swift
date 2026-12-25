import AppKit
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI

/// Modal sheets for saving, renaming, removing and replacing missing fonts in collection page styles.
@MainActor
struct CollectionPageStyleSheetHost: View {
    @ObservedObject var collections: CollectionsController
    let sheet: CollectionsController.PageStyleSheet

    var body: some View {
        switch sheet {
        case .save(let initialName):
            SaveCollectionPageStyleSheet(collections: collections, initialName: initialName)
        case .rename(let currentName):
            RenameCollectionPageStyleSheet(collections: collections, currentName: currentName)
        case .remove(let saved):
            RemoveCollectionPageStyleSheet(collections: collections, saved: saved)
        case .replaceMissingFonts(let saved, let missingCreditFont, let missingSubtitleFont):
            ReplaceMissingFontsPageStyleSheet(
                collections: collections,
                saved: saved,
                missingCreditFont: missingCreditFont,
                missingSubtitleFont: missingSubtitleFont
            )
        }
    }
}

// MARK: - Save as Page Style

@MainActor
private struct SaveCollectionPageStyleSheet: View {
    @ObservedObject var collections: CollectionsController
    @StateObject private var nameText: ValueBox<String>
    @StateObject private var pendingReplaceName = ValueBox<String?>(nil)
    @StateObject private var errorText = ValueBox<String?>(nil)
    @FocusState private var fieldFocused: Bool

    init(collections: CollectionsController, initialName: String) {
        self.collections = collections
        _nameText = StateObject(wrappedValue: ValueBox(initialName))
    }

    var body: some View {
        let trimmed = nameText.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = collections.effectivePageStyleForSaving().summary
        let confirmingReplace = pendingReplaceName.value != nil

        LuttySheet(
            title: "Save Page Style",
            subtitle: "Saves the page setup and credit typography (\(summary)) for reuse in any project. Film titles, file names, notes and subtitle files are never included.",
            primaryTitle: confirmingReplace ? "Replace" : "Save",
            primaryDisabled: trimmed.isEmpty,
            primaryDisabledReason: "Type a name first.",
            width: 390,
            onCancel: { collections.pageStyleSheet = nil },
            onPrimary: { submit(replace: confirmingReplace) }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                LuttyFormRow("Name", field: true) {
                    TextField("Page style name", text: $nameText.value)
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
                        .accessibilityLabel("Page style name")
                        .accessibilityIdentifier("lutty.collections.pageStyleSheet.saveName")
                }

                if let existing = pendingReplaceName.value {
                    LuttyBanner(
                        severity: .warning,
                        title: "Replace “\(existing)”?",
                        message: "A page style with that name already exists. Replacing it updates the saved style only; collections that already use it won’t change.",
                        dismissal: .dismiss { pendingReplaceName.value = nil }
                    )
                    .accessibilityIdentifier("lutty.collections.pageStyleSheet.replacePrompt")
                }

                if let error = errorText.value {
                    LuttyBanner(
                        severity: .warning,
                        message: error,
                        dismissal: .dismiss { errorText.value = nil }
                    )
                    .accessibilityIdentifier("lutty.collections.pageStyleSheet.error")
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
        .accessibilityLabel("Save Page Style")
        .accessibilityIdentifier("lutty.collections.pageStyleSheet.save")
    }

    private func submit(replace: Bool) {
        errorText.value = nil
        do {
            _ = try collections.saveCurrentPageStyle(named: nameText.value, replace: replace)
            collections.pageStyleSheet = nil
        } catch let conflict as CollectionPageStyleExistsError {
            pendingReplaceName.value = conflict.existingName
        } catch {
            errorText.value = FailureText.plainReason(for: error)
        }
    }
}

// MARK: - Rename Page Style

@MainActor
private struct RenameCollectionPageStyleSheet: View {
    @ObservedObject var collections: CollectionsController
    let currentName: String
    @StateObject private var nameText: ValueBox<String>
    @StateObject private var errorText = ValueBox<String?>(nil)
    @FocusState private var fieldFocused: Bool

    init(collections: CollectionsController, currentName: String) {
        self.collections = collections
        self.currentName = currentName
        _nameText = StateObject(wrappedValue: ValueBox(currentName))
    }

    var body: some View {
        let trimmed = nameText.value.trimmingCharacters(in: .whitespacesAndNewlines)

        LuttySheet(
            title: "Rename Page Style",
            subtitle: "Renames “\(currentName)” in your saved page styles. Collections that already use it won’t change.",
            primaryTitle: "Rename",
            primaryDisabled: trimmed.isEmpty,
            primaryDisabledReason: "Type a name first.",
            width: 370,
            onCancel: { collections.pageStyleSheet = nil },
            onPrimary: { submit() }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                LuttyFormRow("Name", field: true) {
                    TextField("Page style name", text: $nameText.value)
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
                        .accessibilityLabel("New page style name")
                        .accessibilityIdentifier("lutty.collections.pageStyleSheet.renameName")
                }

                if let error = errorText.value {
                    LuttyBanner(
                        severity: .warning,
                        message: error,
                        dismissal: .dismiss { errorText.value = nil }
                    )
                    .accessibilityIdentifier("lutty.collections.pageStyleSheet.renameError")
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
        .accessibilityLabel("Rename Page Style")
        .accessibilityIdentifier("lutty.collections.pageStyleSheet.rename")
    }

    private func submit() {
        errorText.value = nil
        do {
            _ = try collections.renamePageStyle(currentName, to: nameText.value)
            collections.pageStyleSheet = nil
        } catch {
            errorText.value = FailureText.plainReason(for: error)
        }
    }
}

// MARK: - Remove Page Style

@MainActor
private struct RemoveCollectionPageStyleSheet: View {
    @ObservedObject var collections: CollectionsController
    let saved: SavedCollectionPageStyle
    @StateObject private var errorText = ValueBox<String?>(nil)

    var body: some View {
        LuttySheet(
            title: "Remove “\(saved.name)”?",
            subtitle: "This removes “\(saved.name)” (\(saved.style.summary)) from your saved page styles. Collections that already use it won’t change.",
            primaryTitle: "Remove Page Style",
            width: 380,
            onCancel: { collections.pageStyleSheet = nil },
            onPrimary: { confirmRemove() }
        ) {
            if let error = errorText.value {
                LuttyBanner(
                    severity: .warning,
                    message: error,
                    dismissal: .dismiss { errorText.value = nil }
                )
                .accessibilityIdentifier("lutty.collections.pageStyleSheet.removeError")
            } else {
                Text("This can’t be undone.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Remove Page Style")
        .accessibilityIdentifier("lutty.collections.pageStyleSheet.remove")
    }

    private func confirmRemove() {
        errorText.value = nil
        do {
            try collections.removePageStyle(named: saved.name)
            collections.pageStyleSheet = nil
        } catch {
            errorText.value = FailureText.plainReason(for: error)
        }
    }
}

// MARK: - Missing Font Replacement

@MainActor
private struct ReplaceMissingFontsPageStyleSheet: View {
    private static let fontChoices = FrameCredit.fontFamilies.map { LuttyChoice($0, $0) }
    private static let fallbackFont = FrameCredit.fontFamilies.contains(FrameCredit.defaultFont)
        ? FrameCredit.defaultFont
        : (FrameCredit.fontFamilies.first ?? FrameCredit.defaultFont)

    @ObservedObject var collections: CollectionsController
    let saved: SavedCollectionPageStyle
    let missingCreditFont: String?
    let missingSubtitleFont: String?

    @StateObject private var creditReplacement: ValueBox<String>
    @StateObject private var subtitleReplacement: ValueBox<String>

    init(
        collections: CollectionsController,
        saved: SavedCollectionPageStyle,
        missingCreditFont: String?,
        missingSubtitleFont: String?
    ) {
        self.collections = collections
        self.saved = saved
        self.missingCreditFont = missingCreditFont
        self.missingSubtitleFont = missingSubtitleFont
        _creditReplacement = StateObject(wrappedValue: ValueBox(Self.fallbackFont))
        _subtitleReplacement = StateObject(wrappedValue: ValueBox(Self.fallbackFont))
    }

    private var sameMissingFont: Bool {
        if let credit = missingCreditFont, let subtitle = missingSubtitleFont {
            return credit == subtitle
        }
        return false
    }

    private var title: String {
        let distinctCount = Set([missingCreditFont, missingSubtitleFont].compactMap { $0 }).count
        return distinctCount > 1
            ? "Missing Fonts in “\(saved.name)”"
            : "Missing Font in “\(saved.name)”"
    }

    private var subtitle: String {
        if let credit = missingCreditFont, let subtitle = missingSubtitleFont {
            if credit == subtitle {
                return "“\(credit)” isn’t installed on this Mac. Choose a replacement before applying “\(saved.name)”."
            }
            return "“\(credit)” (title) and “\(subtitle)” (subtitles) aren’t installed on this Mac. Choose replacements before applying “\(saved.name)”."
        }
        if let credit = missingCreditFont {
            return "“\(credit)” (title font) isn’t installed on this Mac. Choose a replacement before applying “\(saved.name)”."
        }
        if let subtitle = missingSubtitleFont {
            return "“\(subtitle)” (subtitle font) isn’t installed on this Mac. Choose a replacement before applying “\(saved.name)”."
        }
        return "Choose a replacement font before applying “\(saved.name)”."
    }

    var body: some View {
        LuttySheet(
            title: title,
            subtitle: subtitle,
            primaryTitle: "Apply Page Style",
            width: 410,
            onCancel: { collections.pageStyleSheet = nil },
            onPrimary: { applyWithReplacement() }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                if sameMissingFont, let missing = missingCreditFont {
                    LuttyPicker(
                        "Replacement font",
                        selection: $creditReplacement.value,
                        choices: Self.fontChoices,
                        accessibilityTitle: "Replacement font for \(missing)"
                    )
                    .optionTooltip(
                        "Replacement Font",
                        detail: "Used in place of “\(missing)” when applying this page style."
                    )
                    .accessibilityIdentifier("lutty.collections.pageStyleSheet.replaceFont")
                } else {
                    if let missing = missingCreditFont {
                        LuttyPicker(
                            "Title font",
                            selection: $creditReplacement.value,
                            choices: Self.fontChoices,
                            accessibilityTitle: "Replacement title font for \(missing)"
                        )
                        .optionTooltip(
                            "Title Font",
                            detail: "Used in place of “\(missing)” for film titles in this collection."
                        )
                        .accessibilityIdentifier("lutty.collections.pageStyleSheet.replaceCreditFont")
                    }

                    if let missing = missingSubtitleFont {
                        LuttyPicker(
                            "Subtitle font",
                            selection: $subtitleReplacement.value,
                            choices: Self.fontChoices,
                            accessibilityTitle: "Replacement subtitle font for \(missing)"
                        )
                        .optionTooltip(
                            "Subtitle Font",
                            detail: "Used in place of “\(missing)” for subtitles in this collection."
                        )
                        .accessibilityIdentifier("lutty.collections.pageStyleSheet.replaceSubtitleFont")
                    }
                }

                Text("Your saved page style “\(saved.name)” won’t be changed.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Replace Missing Font")
        .accessibilityIdentifier("lutty.collections.pageStyleSheet.replaceFonts")
    }

    private func applyWithReplacement() {
        let creditOverride = missingCreditFont != nil ? creditReplacement.value : nil
        let subtitleOverride: String? = if sameMissingFont {
            creditReplacement.value
        } else if missingSubtitleFont != nil {
            subtitleReplacement.value
        } else {
            nil
        }
        collections.pageStyleSheet = nil
        collections.applyPageStyle(
            saved,
            creditFontOverride: creditOverride,
            subtitleFontOverride: subtitleOverride
        )
    }
}
