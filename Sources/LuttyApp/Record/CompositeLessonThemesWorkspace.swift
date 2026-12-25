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

    /// Preview of what saving a theme from the current lesson will capture, using the same capture logic as save.
    func lessonThemePreviewForSaving() -> CompositeLessonTheme {
        (try? CompositeLessonTheme.capturing(from: project) { rawPath, _ in rawPath }) ?? CompositeLessonTheme()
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
        guard let fresh = CompositeLessonThemeStore.shared.theme(named: saved.name) else {
            setNotice("Theme “\(saved.name)” is no longer in your saved themes. Your lesson is unchanged.")
            luttyAnnounce("Theme \(saved.name) is no longer saved")
            return
        }
        let missing = fresh.theme.missingFonts()
        if !missing.isEmpty {
            lessonThemeSheet = .replaceMissingFonts(saved: fresh, missingFonts: missing)
            return
        }
        applyLessonTheme(fresh)
    }

    func applyLessonTheme(
        _ saved: SavedCompositeLessonTheme,
        fontReplacements: [String: String] = [:]
    ) {
        refreshSavedLessonThemes()
        guard lessonThemesLoadError == nil else { return }
        guard let fresh = CompositeLessonThemeStore.shared.theme(named: saved.name) else {
            setNotice("Theme “\(saved.name)” is no longer in your saved themes. Your lesson is unchanged.")
            luttyAnnounce("Theme \(saved.name) is no longer saved")
            return
        }
        let unresolvedFonts = fresh.theme.missingFonts().filter { font in
            !fontReplacements.keys.contains { $0.caseInsensitiveCompare(font) == .orderedSame }
        }
        if !unresolvedFonts.isEmpty {
            lessonThemeSheet = .replaceMissingFonts(saved: fresh, missingFonts: unresolvedFonts)
            return
        }
        if isPlaying { pause() }
        do {
            let result = try CompositeLessonThemeStore.shared.apply(
                fresh.theme,
                to: project,
                fontReplacements: fontReplacements
            )
            try result.project.validate()
            let before = project
            commit("Apply Theme \(fresh.name)") { $0 = result.project }
            if project != before {
                emitAutomationStep(
                    "Apply Theme \(fresh.name)",
                    change: .lessonTheme(result.replayTheme)
                )
                if result.updatedBackground {
                    probeAllSources()
                }
            }
            if let keptNote = result.keptOwnLayoutMessage {
                setNotice("Applied theme “\(fresh.name)”. \(keptNote).")
            } else {
                setNotice("Applied theme “\(fresh.name)”.")
            }
            luttyAnnounce("Applied theme \(fresh.name)")
        } catch {
            let reason = FailureText.plainReason(for: error)
            setNotice("Couldn’t apply theme “\(fresh.name)”: \(reason) Your lesson is unchanged.")
            luttyAnnounce("Couldn’t apply theme \(fresh.name)")
        }
    }
}
