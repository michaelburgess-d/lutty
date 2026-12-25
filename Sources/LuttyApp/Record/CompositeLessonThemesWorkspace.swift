import Foundation
import LuttyComposite
import LuttyCore
import LuttyDesignSystem
import LuttyWorkflow

/// Reusable lesson theme management (save, apply, rename, remove, and missing-font replacement)
/// for `CompositeWorkspace`.
@MainActor
extension CompositeWorkspace {
    enum LessonThemeSheet: Identifiable {
        case save(initialName: String)
        case rename(currentName: String)
        case remove(SavedCompositeLessonTheme)
        case replaceMissingFonts(saved: SavedCompositeLessonTheme, missingFonts: [String])

        var id: String {
            switch self {
            case .save(let initialName):
                "save-\(initialName)"
            case .rename(let currentName):
                "rename-\(currentName)"
            case .remove(let saved):
                "remove-\(saved.name)"
            case .replaceMissingFonts(let saved, let missing):
                "fonts-\(saved.name)-\(missing.joined(separator: ","))"
            }
        }
    }

    func refreshSavedLessonThemes() {
        let store = CompositeLessonThemeStore.shared
        lessonThemesLoadError = store.loadError
        savedLessonThemes = store.allThemes()
    }

    /// Plain-English summary of what saving a theme from the current lesson will capture, without writing files.
    func lessonThemeSummaryForSaving() -> String {
        var layoutIDs: Set<String> = []
        var imageCount = 0

        func absorb(_ layout: CompositeLayout) {
            guard layoutIDs.insert(layout.id).inserted else { return }
            imageCount += (layout.customParts ?? []).count { $0.isImage }
        }

        for layout in project.customLayouts {
            absorb(layout)
        }
        for scene in project.scenes.sorted(by: { $0.startSeconds < $1.startSeconds }) {
            guard let custom = scene.customLayout else { continue }
            if let builtIn = CompositeLayout.builtIn(id: custom.id), custom == builtIn {
                continue
            }
            absorb(custom)
        }

        var parts: [String] = []
        if !layoutIDs.isEmpty {
            parts.append(layoutIDs.count == 1 ? "1 layout" : "\(layoutIDs.count) layouts")
        }
        if imageCount > 0 {
            parts.append(imageCount == 1 ? "1 image" : "\(imageCount) images")
        }
        if project.scenes.contains(where: { $0.titleCard != nil }) {
            parts.append("title card")
        }
        if project.sources.contains(where: { $0.role == .background && $0.isStillImage }) {
            parts.append("background")
        }
        return parts.isEmpty ? "default look" : parts.joined(separator: " · ")
    }

    func promptSaveLessonTheme() {
        refreshSavedLessonThemes()
        guard lessonThemesLoadError == nil else { return }
        let trimmedProject = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggested = (trimmedProject.isEmpty || trimmedProject == "Untitled Composite")
            ? "Lesson Theme"
            : "\(trimmedProject) Theme"
        lessonThemeSheet = .save(initialName: suggested)
    }

    func promptRenameLessonTheme(_ saved: SavedCompositeLessonTheme) {
        refreshSavedLessonThemes()
        guard lessonThemesLoadError == nil else { return }
        lessonThemeSheet = .rename(currentName: saved.name)
    }

    func promptRemoveLessonTheme(_ saved: SavedCompositeLessonTheme) {
        refreshSavedLessonThemes()
        guard lessonThemesLoadError == nil else { return }
        lessonThemeSheet = .remove(saved)
    }

    @discardableResult
    func saveCurrentLessonTheme(named rawName: String, replace: Bool) throws -> SavedCompositeLessonTheme {
        let saved = try CompositeLessonThemeStore.shared.save(
            from: project,
            baseDirectory: baseDirectory,
            named: rawName,
            replace: replace
        )
        refreshSavedLessonThemes()
        setNotice("Saved theme “\(saved.name)”.")
        luttyAnnounce("Saved theme \(saved.name)")
        return saved
    }

    @discardableResult
    func renameLessonTheme(_ currentName: String, to newName: String) throws -> SavedCompositeLessonTheme {
        let renamed = try CompositeLessonThemeStore.shared.rename(currentName, to: newName)
        refreshSavedLessonThemes()
        luttyAnnounce("Renamed theme to \(renamed.name)")
        return renamed
    }

    func removeLessonTheme(named name: String) throws {
        let removed = try CompositeLessonThemeStore.shared.remove(named: name)
        refreshSavedLessonThemes()
        luttyAnnounce("Removed theme \(removed.name)")
    }

    func requestApplyLessonTheme(_ saved: SavedCompositeLessonTheme) {
        refreshSavedLessonThemes()
        guard lessonThemesLoadError == nil else { return }
        let missing = CompositeLessonThemeStore.shared.missingFonts(for: saved)
        if !missing.isEmpty {
            lessonThemeSheet = .replaceMissingFonts(saved: saved, missingFonts: missing)
            return
        }
        applyLessonTheme(saved)
    }

    func applyLessonTheme(
        _ saved: SavedCompositeLessonTheme,
        fontReplacements: [String: String] = [:]
    ) {
        if isPlaying { pause() }
        do {
            let result = try CompositeLessonThemeStore.shared.apply(
                saved,
                to: project,
                fontReplacements: fontReplacements
            )
            try result.project.validate()
            let before = project
            commit("Apply Theme \(saved.name)") { $0 = result.project }
            if project != before {
                emitAutomationStep(
                    "Apply Theme \(saved.name)",
                    change: .lessonTheme(result.resolvedTheme, fontReplacements: result.replacedFonts)
                )
                if result.updatedBackground {
                    probeAllSources()
                }
            }
            if !result.preservedCustomSceneIDs.isEmpty {
                let count = result.preservedCustomSceneIDs.count
                let sceneWord = count == 1 ? "scene" : "scenes"
                setNotice("Applied theme “\(saved.name)”. Kept hand-edited layouts on \(count) \(sceneWord).")
            } else {
                setNotice("Applied theme “\(saved.name)”.")
            }
            luttyAnnounce("Applied theme \(saved.name)")
        } catch {
            let reason = FailureText.plainReason(for: error)
            setNotice("Couldn’t apply theme “\(saved.name)”: \(reason) Your lesson is unchanged.")
            luttyAnnounce("Couldn’t apply theme \(saved.name)")
        }
    }
}
