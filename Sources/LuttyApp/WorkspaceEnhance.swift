import Foundation
import LuttyCore
import SwiftUI

// One-press Enhance, stage 1 (Plans/90-one-press-enhance.md): the Enhance control's run, its per-file receipts and the
// chip toggles. Enhance only sets existing Grade fields through ordinary edits, so preview, export, recipes,
// Undo and Automation read the result like any other edit. Receipts are session-only and never saved. Per-step
// opt-outs are saved per file in the library (`EnhanceRecord`), outside the edit and its history.

extension EnhanceStep {
    /// The chip and menu name. Prefixed so it cannot collide with members LuttyCore may add.
    var barTitle: String { displayName }

    var changesFraming: Bool { self == .level || self == .perspective }

    /// The tab and control that own the setting, opened by the chip's arrow.
    var barPage: Page {
        switch self {
        case .tone, .whiteBalance, .vibrance, .denoise, .clarity: .looks
        case .level, .perspective: .picture
        case .stabilise: .videoEffects
        case .audio, .audioClean: .audio
        }
    }

    var barOwner: String {
        switch self {
        case .tone: "Light in Styles"
        case .whiteBalance: "Colour in Styles"
        case .vibrance: "Colour in Styles"
        case .denoise, .clarity: "Detail in Styles"
        case .perspective: "Perspective in Styles › Frame"
        case .level: "Crop & Framing in Styles › Frame"
        case .audio: "Loudness in Video › Audio"
        case .audioClean: "Cleanup in Video › Audio"
        case .stabilise: "Stabilisation in Video › Effects"
        }
    }

    var editScope: EditScope {
        switch self {
        case .tone, .whiteBalance, .vibrance, .denoise, .clarity: .styles
        case .level, .perspective: .picture
        case .stabilise: .timeline
        case .audio, .audioClean: .audio
        }
    }

    /// Steps offered for a kind of media. Video-only steps never apply to a still.
    static func offered(video: Bool) -> [EnhanceStep] {
        EnhanceStep.offered(forVideo: video)
    }
}

/// The steps Enhance runs, chosen in Settings › Editing › Enhance separately for stills and video. A preference,
/// never part of an edit.
/// The stored keys live here alone; views pass `stillKey` and `videoKey` to `@AppStorage` rather than spelling them,
/// and the strings never change, so saved choices keep working.
enum EnhancePreferences {
    static let stillKey = "LuttyEnhanceStepsStill"
    static let videoKey = "LuttyEnhanceStepsVideo"
    static func key(video: Bool) -> String { video ? videoKey : stillKey }

    /// Until the user chooses, the core defaults: opt-in steps stay off until ticked.
    static func steps(video: Bool, stored: String? = nil) -> [EnhanceStep] {
        let offered = EnhanceStep.offered(video: video)
        if let raw = stored {
            let chosen = Set(raw.split(separator: ",").flatMap { EnhanceStep.expandToken(String($0)) ?? [] })
            return offered.filter(chosen.contains)
        }
        let registryKey = video ? "editing.enhance.videoSteps" : "editing.enhance.stillSteps"
        let chosen = Set(SettingsStore.shared.stringList(for: registryKey).flatMap { EnhanceStep.expandToken($0) ?? [] })
        return offered.filter(chosen.contains)
    }

    /// Clears the saved choices, so both kinds of media run the defaults again.
    @MainActor
    static func reset(_ defaults: UserDefaults = .standard) {
        if defaults === UserDefaults.standard {
            LuttySettings.shared.resetEnhanceSteps()
        } else {
            for video in [false, true] { defaults.removeObject(forKey: key(video: video)) }
        }
    }

    static func encode(_ steps: Set<EnhanceStep>) -> String {
        EnhanceStep.allCases.filter(steps.contains).map(\.rawValue).joined(separator: ",")
    }
}

/// One Grade field a step may change. Copying only the fields a run actually changed keeps unrelated edits made
/// before or after the run when a chip is switched off or on.
@MainActor
struct EnhanceField {
    let name: String
    let differs: (Grade, Grade) -> Bool
    let copy: (inout Grade, Grade) -> Void

    static func of<Value: Equatable>(_ name: String, _ path: WritableKeyPath<Grade, Value>) -> EnhanceField {
        EnhanceField(name: name, differs: { $0[keyPath: path] != $1[keyPath: path] },
                     copy: { $0[keyPath: path] = $1[keyPath: path] })
    }

    /// The fields each step owns. The sets are strictly disjoint, so a step's toggle never touches another step's result.
    static func candidates(for step: EnhanceStep) -> [EnhanceField] {
        switch step {
        case .tone:
            [
                .of("picture.exposure", \.picture.exposure),
                .of("picture.brilliance", \.picture.brilliance),
                .of("picture.contrast", \.picture.contrast),
                .of("picture.highlights", \.picture.highlights),
                .of("picture.shadows", \.picture.shadows),
                .of("picture.blackPoint", \.picture.blackPoint),
            ]
        case .whiteBalance:
            [
                .of("picture.warmth", \.picture.warmth),
                .of("picture.tint", \.picture.tint),
            ]
        case .vibrance:
            [
                .of("picture.vibrance", \.picture.vibrance),
            ]
        case .denoise:
            [.of("picture.noiseReduction", \.picture.noiseReduction)]
        case .clarity:
            [
                .of("picture.definition", \.picture.definition),
                .of("picture.sharpness", \.picture.sharpness),
            ]
        case .perspective:
            [
                .of("geometry.vertical", \.geometry.vertical),
                .of("geometry.focalLength35", \.geometry.focalLength35),
            ]
        case .level:
            [
                .of("geometry.straighten", \.geometry.straighten),
                .of("cropRectangle", \.cropRectangle),
            ]
        case .audio:
            [
                .of("audio.normalizeLoudness", \.audio.normalizeLoudness),
            ]
        case .audioClean:
            [
                .of("audio.noiseReduction", \.audio.noiseReduction),
                .of("audio.highPassHz", \.audio.highPassHz),
            ]
        case .stabilise:
            [
                .of("stabilisation.enabled", \.stabilisation.enabled),
                .of("stabilisation.mode", \.stabilisation.mode),
                .of("stabilisation.strength", \.stabilisation.strength),
            ]
        }
    }

    static func framingChanges(from before: Grade, to after: Grade) -> [EnhanceField] {
        changed(for: .level, from: before, to: after) + changed(for: .perspective, from: before, to: after)
    }

    static func changed(for step: EnhanceStep, from before: Grade, to after: Grade) -> [EnhanceField] {
        candidates(for: step).filter { $0.differs(before, after) }
    }
}

/// What a chip shows. `edited` means its fields were changed by hand since, so a toggle would overwrite that work.
enum EnhanceChipState: Equatable {
    case applied, ok, off, edited, kept
}

struct EnhanceChip: Identifiable {
    let step: EnhanceStep
    var state: EnhanceChipState
    var summary: String
    var id: EnhanceStep { step }
}

/// The last Enhance result for one file, kept for this session so its chips can switch steps off and on.
struct EnhanceReceipt {
    let asset: URL
    var fingerprint: UnifyFileFingerprint?
    /// The run's outcome per step, in canonical `EnhanceStep.allCases` order. Unavailable steps are left out.
    var chips: [EnhanceChip]
    /// Values from before and after the run (or the latest toggle), read only through `fields`.
    var before: [EnhanceStep: Grade] = [:]
    var after: [EnhanceStep: Grade] = [:]
    var fields: [EnhanceStep: [String]] = [:]
}

@MainActor
extension Workspace {
    /// The editing tabs, where the preview shows one file and the controls above it offer Enhance.
    static let enhanceTabs: Set<Page> = [.media, .looks, .touchUp, .picture, .video, .videoEffects, .audio, .text, .export]

    /// Why Enhance cannot run now, shared by the preview's Enhance control, the `E` shortcut and the palette. Nil
    /// means it can.
    var enhanceUnavailableReason: String? {
        guard Self.enhanceTabs.contains(page) else {
            return "Enhance works on the Media, Styles, Video, Audio, Text and Export tabs."
        }
        guard let selection else { return "Select a photo or video to enhance." }
        if previewLoadFailed { return "This file couldn’t be opened, so there is nothing to enhance." }
        if EnhancePreferences.steps(video: GradeEngine.isVideo(selection)).isEmpty {
            return "Choose at least one correction in Settings › Editing › Enhance."
        }
        return nil
    }

    /// Steps the user switched off for this file. Saved, and read with no disk access.
    func enhanceDeclined(for asset: URL) -> Set<EnhanceStep> {
        _ = enhancePreferenceRevision
        return enhanceRecord(for: asset)?.declined ?? []
    }

    /// The bar's chips for the selected file, read against the current edit so Undo and hand edits show truthfully.
    /// A saved opt-out shows even without a receipt, such as after a restart, with its genuine state.
    var enhanceChips: [EnhanceChip] {
        guard let selection else { return [] }
        let declined = enhanceDeclined(for: selection)
        var chips: [EnhanceChip] = []
        if let receipt = enhanceReceipts[selection] {
            chips = receipt.chips.map { liveChip($0, in: receipt, asset: selection, declined: declined) }
        }
        let missing = declined.filter { step in !chips.contains { $0.step == step } }
        if !missing.isEmpty {
            chips += Self.enhanceStatusChips(missing, grade: grade, asset: selection, declined: declined)
            chips = EnhanceStep.allCases.compactMap { step in chips.first { $0.step == step } }
        }
        return chips
    }

    /// Whether the selected file's Normalise Loudness is currently on because an Enhance run in this session
    /// enabled it and its Loudness step still matches what Enhance applied (`UX-028`). Session-only provenance:
    /// Undo, toggling the Loudness chip off, hand-editing Normalise off, or relaunching clears it.
    var enhanceEnabledLoudness: Bool {
        grade.audio.normalizeLoudness && enhanceChips.contains { $0.step == .audio && $0.state == .applied }
    }

    /// Chips core Enhance can decide from the edit alone. Existing hand edits take precedence over an
    /// opt-out and read OK, so a toggle opens the owner instead of changing values set by hand.
    private static func enhanceStatusChips(_ steps: Set<EnhanceStep>, grade: Grade, asset: URL,
                                           declined: Set<EnhanceStep>) -> [EnhanceChip] {
        let options = Enhance.Options(steps: Array(steps), declined: declined)
        return Enhance.status(for: grade, source: asset, options: options).compactMap { outcome -> EnhanceChip? in
            switch outcome.state {
            case .ok: EnhanceChip(step: outcome.step, state: .ok, summary: outcome.summary)
            case .off: EnhanceChip(step: outcome.step, state: .off, summary: outcome.summary)
            default: nil
            }
        }
    }

    /// Whether the edit already has this step's correction on, by core Enhance's own precedence rule.
    static func enhanceEngaged(_ step: EnhanceStep, in grade: Grade, asset: URL) -> Bool {
        Enhance.status(for: grade, source: asset, options: .init(steps: [step])).first?.state == .ok
    }

    /// A direct, recorded edit that turns a neutral step's controls on clears that step's saved opt-out. Called
    /// from the grade's commit path, which Undo, Redo and replay bypass, so they leave the preference alone.
    func enhanceDirectEditCommitted(from old: Grade, to new: Grade, asset: URL) {
        let declined = enhanceDeclined(for: asset)
        guard !declined.isEmpty else { return }
        let allowed = declined.filter { step in
            let touched = !EnhanceField.changed(for: step, from: old, to: new).isEmpty
                || (step.changesFraming && (old.geometry != new.geometry || old.cropRectangle != new.cropRectangle))
                || (step == .vibrance && old.picture.saturation != new.picture.saturation)
                || (step == .audio && old.audio != new.audio)
            return touched && !Self.enhanceEngaged(step, in: old, asset: asset) &&
                Self.enhanceEngaged(step, in: new, asset: asset)
        }
        if !allowed.isEmpty { saveEnhanceDeclined(allowed, to: false, for: asset) }
    }

    private func liveChip(_ chip: EnhanceChip, in receipt: EnhanceReceipt, asset: URL,
                          declined: Set<EnhanceStep>) -> EnhanceChip {
        var chip = chip
        let stored = receipt.fields[chip.step] ?? []
        if stored.isEmpty, chip.state == .off || chip.state == .ok,
           let status = Self.enhanceStatusChips([chip.step], grade: grade, asset: asset, declined: declined).first {
            // Nothing to toggle back: the edit and the saved opt-out decide, as they do without a receipt.
            return status
        }
        chip.state = liveState(of: chip, in: receipt)
        return chip
    }

    /// A failure or "nothing to do" note for the selected file.
    var enhanceNoticeText: String? {
        guard let notice = enhanceNotice, notice.asset == selection else { return nil }
        return notice.text
    }

    var enhanceRunningHere: Bool { enhancingAsset != nil && enhancingAsset == selection }

    private func liveState(of chip: EnhanceChip, in receipt: EnhanceReceipt) -> EnhanceChipState {
        guard let names = receipt.fields[chip.step], !names.isEmpty,
              let before = receipt.before[chip.step], let after = receipt.after[chip.step] else {
            return chip.state == .applied ? .edited : chip.state
        }
        if chip.step == .perspective, grade.geometry != after.geometry && grade.geometry != before.geometry {
            return .edited
        }
        if chip.step == .perspective, grade.crop != before.crop || grade.cropRectangle != before.cropRectangle {
            return .edited
        }
        let fields = EnhanceField.candidates(for: chip.step).filter { names.contains($0.name) }
        if !fields.contains(where: { $0.differs(grade, after) }) { return .applied }
        if !fields.contains(where: { $0.differs(grade, before) }) { return .off }
        return .edited
    }

    /// A crop draft with changes, a held handle or slider, or an Auto Frame suggestion still being looked for.
    var pictureDraftInProgress: Bool {
        guard cropEditing else { return false }
        return cropDraftChanged || autoFraming || autoFrameUndo != nil || cropDragStart != nil ||
            cropRegion.pinchStart != nil || geometryDragging
    }

    // MARK: Running

    /// Runs the ticked steps on the selected file and commits every change as one "Enhance" edit.
    func enhanceCurrent() {
        if let reason = enhanceUnavailableReason {
            reportEnhance(reason, notice: false)
            return
        }
        guard let asset = selection else { return }
        let isVideoAsset = GradeEngine.isVideo(asset)
        EnhanceFrontDoorStore.markSeen(video: isVideoAsset)
        let steps = EnhancePreferences.steps(video: isVideoAsset)
        runEnhance(on: asset, steps: steps, label: "Enhance", scope: .media, single: false)
    }

    /// Enhances the open file and waits for it. True once it has finished, so an export can follow it.
    func enhanceCurrentAndWait() async -> Bool {
        let finished = enhanceRunsFinished
        enhanceCurrent()
        await enhanceTask?.value
        return enhanceRunsFinished > finished
    }

    /// `single` re-runs one step from its chip: the result joins the file's other chips instead of replacing them.
    /// Saved opt-outs are declined; a chip switching a step on clears its opt-out first.
    private func runEnhance(on asset: URL, steps: [EnhanceStep], label: String, scope: EditScope, single: Bool) {
        cancelEnhance()
        guard let fingerprint = UnifyFileFingerprint.resolved(asset) else {
            reportEnhance("The file is missing or unreadable.", asset: asset)
            return
        }
        let savedDeclines = enhanceDeclined(for: asset)
        var declined = savedDeclines
        // An open crop draft with changes is the user's work in progress; Enhance leaves framing alone.
        let keptDraft = steps.contains(where: \.changesFraming) && pictureDraftInProgress
        if keptDraft { declined.formUnion([.level, .perspective]) }
        let start = grade
        let target = previewLoudnessTarget
        let styleMethod = LuttySettings.shared.styleAutoMethod
        let supportedInput = start.input.supported(for: asset)
        let engine = previewEngine
        enhanceRequest += 1
        let request = enhanceRequest
        enhancingAsset = asset
        enhanceNotice = nil
        enhanceSpinnerTask = BackgroundJobs.scheduleDelayed(after: .milliseconds(500)) { [weak self] in
            guard let self, self.enhanceRequest == request, self.enhancingAsset == asset else { return }
            self.enhanceSpinner = true
            self.status = "Enhancing \(asset.itemName)…"
        }
        enhanceTask = Task { [weak self] in
            // The analysis runs off the main actor; cancelling this task cancels it, as Auto Frame's does.
            let outcome: Result<EnhanceResult, Error>
            do {
                let autoBias = await Workspace.resolveAutoBias(for: asset, input: supportedInput)
                outcome = .success(try await EnhanceAnalysis.run(start, source: asset, steps: steps, declined: declined,
                                                                 loudnessTarget: target, styleAutoMethod: styleMethod,
                                                                 autoBias: autoBias, engine: engine))
            } catch {
                outcome = .failure(error)
            }
            // A newer request, a selection change or a cancel already cleaned up; this result belongs to nobody.
            guard let self, self.enhanceRequest == request, !Task.isCancelled else { return }
            self.endEnhanceProgress()
            switch outcome {
            case .failure(let error):
                self.report(error, doing: "finish Enhance", unaffected: "The picture is unchanged.")
            case .success(let result):
                self.succeeded(doing: "finish Enhance")
                self.commitEnhance(result, asset: asset, fingerprint: fingerprint, target: target,
                                   savedDeclines: savedDeclines, keptDraft: keptDraft, label: label,
                                   scope: scope, steps: steps, single: single)
            }
        }
    }

    private func commitEnhance(_ result: EnhanceResult, asset: URL, fingerprint: UnifyFileFingerprint,
                               target: AudioEdits.LoudnessTarget, savedDeclines: Set<EnhanceStep>,
                               keptDraft: Bool, label: String,
                               scope: EditScope, steps: [EnhanceStep], single: Bool) {
        guard selection == asset else { return }
        guard UnifyFileFingerprint.resolved(asset) == fingerprint else {
            reportEnhance("The file changed on disk while Enhance ran. \(ShortcutAction.enhance.pressed("try again"))", asset: asset)
            return
        }
        let current = grade
        var excluded = savedDeclines.symmetricDifference(enhanceDeclined(for: asset))
        if target != previewLoudnessTarget { excluded.insert(.audio) }
        let applying = result.applying(to: current, excluding: excluded)
        var next = applying.grade
        let outcomes = applying.outcomes
        let skippedNewerInputs = outcomes.count < result.outcomes.count
        // A crop draft changed while the analysis ran is kept, and the framing result is declined.
        let framingFields = EnhanceField.framingChanges(from: current, to: next)
        let keepDraft = keptDraft || (!framingFields.isEmpty && pictureDraftInProgress)
        if keepDraft { for field in framingFields { field.copy(&next, current) } }
        if next.input == current.input, next.autoMode == current.autoMode,
           next.technicalLook?.id == current.technicalLook?.id {
            next.autoAdjustment = current.autoAdjustment
        } else {
            next.autoAdjustment = nil
        }

        let previous = enhanceReceipts[asset].flatMap { $0.fingerprint == fingerprint ? $0 : nil }
        var receipt = EnhanceReceipt(asset: asset, fingerprint: fingerprint, chips: [])
        // A single-step run keeps the other steps' chips and stored values, so their toggles still work.
        if single, let previous {
            for chip in previous.chips where !steps.contains(chip.step) {
                receipt.chips.append(chip)
                receipt.before[chip.step] = previous.before[chip.step]
                receipt.after[chip.step] = previous.after[chip.step]
                receipt.fields[chip.step] = previous.fields[chip.step]
            }
        }
        var applied: [EnhanceChip] = []
        for outcome in outcomes {
            let changed = EnhanceField.changed(for: outcome.step, from: current, to: next)
            var state: EnhanceChipState
            switch outcome.state {
            case .applied: state = changed.isEmpty ? .ok : .applied
            case .ok: state = .ok
            case .off: state = .off
            default: continue // Unavailable steps are hidden.
            }
            var summary = outcome.summary
            if outcome.step.changesFraming, keepDraft {
                state = .kept
                summary = "Kept your crop draft"
            }
            let chip = EnhanceChip(step: outcome.step, state: state, summary: summary)
            if !changed.isEmpty {
                receipt.before[outcome.step] = current
                receipt.after[outcome.step] = next
                receipt.fields[outcome.step] = changed.map(\.name)
                applied.append(chip)
            } else if let previous, state != .kept,
                      let priorChip = previous.chips.first(where: { $0.step == outcome.step }),
                      let names = previous.fields[outcome.step], !names.isEmpty {
                // A repeat run can report that the correction is already on. Keep its original toggle values.
                receipt.before[outcome.step] = previous.before[outcome.step]
                receipt.after[outcome.step] = previous.after[outcome.step]
                receipt.fields[outcome.step] = names
                receipt.chips.append(priorChip)
                continue
            }
            receipt.chips.append(chip)
        }
        receipt.chips = EnhanceStep.allCases.compactMap { step in receipt.chips.first { $0.step == step } }
        storeEnhanceReceipt(receipt)
        enhanceRunsFinished += 1

        guard !applied.isEmpty || next.autoBias != current.autoBias else {
            if skippedNewerInputs {
                reportEnhance("Kept your newer settings. \(ShortcutAction.enhance.pressed("enhance again"))", asset: asset)
            } else if !receipt.chips.contains(where: { steps.contains($0.step) }) {
                reportEnhance(outcomes.first?.summary ?? "Enhance has nothing that applies to this file.", asset: asset)
            } else if receipt.chips.contains(where: { $0.state == .kept }) {
                reportEnhance("Kept your crop draft. Apply or cancel it, then run Enhance again.", asset: asset)
            } else {
                reportEnhance("Enhance left the current settings in place.", asset: asset)
            }
            return
        }
        let recorded = outcomes.filter { outcome in
            (outcome.state == .applied || outcome.state == .ok) && (!outcome.step.changesFraming || !keepDraft)
        }.map(\.step)
        let recording: EnhanceRecording = if single, let step = applied.first?.step ?? steps.first {
            .toggle(step, enabled: true)
        } else {
            .run(recorded, target)
        }
        commitEnhanceEdit(label, scope: scope, grade: next, touchesFrame: !keepDraft && !framingFields.isEmpty,
                          recording: recording)
        recordEnhancePersonalAutoBaseline(
            result: result,
            acceptedOutcomes: outcomes,
            nextGrade: next,
            asset: asset,
            countsForSuggestions: true
        )
        EnhanceFrontDoorStore.markSeen(video: GradeEngine.isVideo(asset))
        if asset == tutorials.run?.source { tutorials.perform(single ? .enhanceResult : .enhance) }
        if let postRun = EnhancePresentation.formatPostRunNotice(chips: applied) {
            lastCommandNotice = postRun
            ComparePulseNotifier.shared.pulse()
        }
        let names = applied.isEmpty ? "remembered tweaks" : applied.map { $0.step.barTitle }.joined(separator: ", ")
        let detail = skippedNewerInputs ? " Kept newer settings in the other steps." : ""
        reportEnhance("Applied \(names). Undo restores the previous settings." + detail, notice: skippedNewerInputs)
    }

    /// Commits the preview's resolved fields to history and records the request for per-target Automation.
    private func commitEnhanceEdit(_ label: String, scope: EditScope, grade next: Grade, touchesFrame: Bool,
                                   recording: EnhanceRecording) {
        // An unchanged crop draft is reopened from the new framing, as Undo does.
        let reopenCrop = touchesFrame && cropEditing
        if reopenCrop { cancelCrop() }
        recordedEnhance = recording
        edit(label, scope: scope, grade: next)
        recordedEnhance = nil
        if reopenCrop, page == .picture { beginCrop() }
    }

    private func storeEnhanceReceipt(_ receipt: EnhanceReceipt) {
        if enhanceReceipts[receipt.asset] == nil, enhanceReceipts.count >= 64,
           let stale = enhanceReceipts.keys.first(where: { $0 != selection }) {
            enhanceReceipts[stale] = nil
        }
        enhanceReceipts[receipt.asset] = receipt
    }

    // MARK: Chip toggles

    /// Switches one step off or back on as its own edit. Off restores the values from before Enhance and saves a
    /// per-file opt-out, which Undo leaves in place. On clears the opt-out and restores the receipt's values, or
    /// analyses that step again.
    func toggleEnhanceStep(_ step: EnhanceStep) {
        guard let asset = selection, let chip = enhanceChips.first(where: { $0.step == step }) else { return }
        if let receipt = enhanceReceipts[asset], UnifyFileFingerprint.resolved(asset) != receipt.fingerprint {
            enhanceReceipts[asset] = nil
            reportEnhance("The file changed on disk. \(ShortcutAction.enhance.pressed("enhance it again"))", asset: asset)
            return
        }
        if step.changesFraming, pictureDraftInProgress {
            reportEnhance("Apply or cancel the crop draft first.", notice: false)
            return
        }
        let receipt = enhanceReceipts[asset]
        switch chip.state {
        case .ok, .edited, .kept:
            // Nothing to switch, or the fields were changed by hand since: open the owner instead of overwriting.
            openEnhanceOwner(step)
        case .applied:
            // Applied always has stored values; a chip built without a receipt is only ever OK or Off.
            guard let receipt, let before = receipt.before[step] else { return }
            var next = grade
            for field in fields(of: step, in: receipt) { field.copy(&next, before) }
            let controls = Enhance.styleControls(for: [step])
            next.picture.autoTweaks.copy(controls, from: before.picture.autoTweaks)
            // Tweaks this step added to the file's offset go with it. Ones the file already had stay.
            let had = before.autoBias?.offsets ?? [:]
            let got = receipt.after[step]?.autoBias?.offsets ?? [:]
            let added = controls.filter { control in
                let key = AutoBias.control(for: control)
                return had[key] == nil && got[key] != nil
            }
            next.autoBias = next.autoBias?.removing(added)
            commitEnhanceEdit("Enhance \(step.barTitle) Off", scope: step.editScope, grade: next,
                              touchesFrame: step.changesFraming, recording: .toggle(step, enabled: false))
            personalAutoEnhanceStepSwitched(step, asset: asset, picture: grade.picture)
            // Saved after the edit, so the commit hook cannot read the restored values as a hand edit.
            saveEnhanceDeclined([step], to: true, for: asset)
            reportEnhance("\(step.barTitle) switched off.", notice: false)
            if asset == tutorials.run?.source { tutorials.perform(.enhanceResult) }
        case .off:
            saveEnhanceDeclined([step], to: false, for: asset)
            if let stored = receipt, let after = stored.after[step], !fields(of: step, in: stored).isEmpty {
                var next = grade
                for field in fields(of: step, in: stored) { field.copy(&next, after) }
                let controls = Enhance.styleControls(for: [step])
                next.picture.autoTweaks.copy(controls, from: after.picture.autoTweaks)
                if personalAutoIsOn, let restored = after.autoBias?.filtered(to: controls) {
                    next.autoBias = next.autoBias?.addingMissing(from: restored) ?? restored
                }
                commitEnhanceEdit("Enhance \(step.barTitle) On", scope: step.editScope, grade: next,
                                  touchesFrame: step.changesFraming, recording: .toggle(step, enabled: true))
                personalAutoEnhanceStepSwitched(step, asset: asset, picture: grade.picture)
                reportEnhance("\(step.barTitle) switched on.", notice: false)
                if asset == tutorials.run?.source { tutorials.perform(.enhanceResult) }
            } else {
                runEnhance(on: asset, steps: [step], label: "Enhance \(step.barTitle) On",
                           scope: step.editScope, single: true)
            }
        }
    }

    private func fields(of step: EnhanceStep, in receipt: EnhanceReceipt) -> [EnhanceField] {
        let names = receipt.fields[step] ?? []
        return EnhanceField.candidates(for: step).filter { names.contains($0.name) }
    }

    /// Opens Settings › Editing, where the Enhance section chooses the corrections.
    func openEnhanceSettings() {
        beginPaletteJump(.toolSettings, page: .settings)
    }

    /// Opens the tab and control that own a step's setting.
    func openEnhanceOwner(_ step: EnhanceStep) {
        // The section holding the owner's control opens as a choice made for the person, before its tab mounts.
        switch step {
        case .tone:
            LuttySectionRegistry.open("styles.controls")
            LuttySectionRegistry.open("styles.controls.light")
        case .whiteBalance, .vibrance:
            LuttySectionRegistry.open("styles.controls")
            LuttySectionRegistry.open("styles.controls.color")
        case .denoise, .clarity:
            LuttySectionRegistry.open("styles.controls")
            LuttySectionRegistry.open("styles.controls.detail")
        case .perspective:
            LuttySectionRegistry.open("picture.perspective")
        case .level:
            LuttySectionRegistry.open("picture.crop")
        case .audio:
            LuttySectionRegistry.open("audio.level")
        case .audioClean:
            LuttySectionRegistry.open("audio.cleanup")
        case .stabilise:
            LuttySectionRegistry.open("picture.stabilisation")
        }
        // The owner's control is in the inspector, so a hidden inspector is shown, as a palette jump does.
        showLayoutRegion(.inspector)
        page = step.barPage
        if step == .level, page == .picture, !cropEditing { beginCrop() }
    }

    // MARK: Cancellation

    /// Cancels a pending Enhance so nothing reads as still working and no late result can land.
    func cancelEnhance() {
        enhanceTask?.cancel()
        enhanceTask = nil
        enhanceRequest += 1
        endEnhanceProgress()
    }

    private func endEnhanceProgress() {
        enhanceSpinnerTask?.cancel()
        enhanceSpinnerTask = nil
        enhanceTask = nil
        enhancingAsset = nil
        if enhanceSpinner { enhanceSpinner = false }
        if status.hasPrefix("Enhancing ") { status = selection?.itemName ?? "" }
    }

    /// Called when the selected file changes: a run for the old file is dropped, and the new file's receipt is
    /// kept only while the file on disk is the one it was made from.
    func enhanceSelectionChanged() {
        cancelEnhance()
        if let notice = enhanceNotice, notice.asset != selection { enhanceNotice = nil }
        if let selection, let receipt = enhanceReceipts[selection],
           UnifyFileFingerprint.resolved(selection) != receipt.fingerprint {
            enhanceReceipts[selection] = nil
        }
    }

    func reportEnhance(_ message: String, asset: URL? = nil, notice: Bool = true) {
        if notice, let asset = asset ?? selection { enhanceNotice = (asset, message) }
        status = message
        luttyAnnounce(message)
    }
}

/// Runs Enhance off the main actor. Options and analysers are built here from Sendable values, so nothing
/// main-actor-isolated crosses into the analysis, and the result is handed back as a fresh value.
enum EnhanceAnalysis {
    static func run(_ grade: Grade, source: URL, steps: [EnhanceStep], declined: Set<EnhanceStep>,
                    loudnessTarget: AudioEdits.LoudnessTarget,
                    styleAutoMethod: StyleAutoMethod = .standard,
                    autoBias: AutoBias? = nil,
                    engine: GradeEngine) async throws -> sending EnhanceResult {
        let options = Enhance.Options(steps: steps, declined: declined,
                                      automaticLoudnessTarget: loudnessTarget,
                                      styleAutoMethod: styleAutoMethod,
                                      autoBias: autoBias)
        return try await Enhance.run(grade, source: source, options: options, analyzers: .live(engine: engine))
    }
}
