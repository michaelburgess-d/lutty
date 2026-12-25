import Foundation
import LuttyCore

extension Notification.Name {
    static let luttyAutoBiasStoreDidChange = Notification.Name("LuttyAutoBiasStoreDidChange")
}

/// The Adjustments values a remembered-tweaks nudge is measured from.
struct PersonalAutoBaseline: Equatable {
    let picture: PictureAdjustments
    /// True when this session turned Normalise Source on, ran Auto Adjust, or ran Enhance on the file.
    /// False when Normalise Source was already on when the file was shown, or the user restarted the
    /// measurement: earlier settings from before it are then unknown.
    let fromEnabling: Bool
    /// Remembered-tweaks offset applied directly into the Adjustments sliders by Auto Adjust or Enhance
    /// while Normalise Source is off. Cleared when switched off for this file.
    var appliedSliderBias: AutoBias? = nil
    /// Slider values right after Auto Adjust or Enhance applied `appliedSliderBias`, so switching it off
    /// subtracts only the offset and keeps any later manual nudge.
    var appliedSliderPicture: PictureAdjustments? = nil
}

/// The selected item's resolved preference. It drives the Styles controls only, never rendering.
struct PersonalAutoPreference: Equatable {
    let source: URL
    let input: InputProfile
    let kind: AutoBiasKey.Kind
    /// `Workspace.mediaInfoRevision` when this lookup ran, so a file reload invalidates it.
    let infoRevision: Int
    /// The item's normalized capture-metadata camera identity, or nil when absent.
    let camera: AutoBiasCameraIdentity?
    /// The file revision when capture metadata was read cleanly. Nil if metadata could not be read or the file was
    /// unavailable, so a later explicit action re-checks instead of caching a transient miss.
    let cameraRevision: UnifyFileFingerprint?
    /// The saved setting that applies, if any.
    let key: AutoBiasKey?
    /// The offset an item would copy, with strength applied.
    let offset: AutoBias?

    /// Default save key for this item: camera + kind when identified, otherwise input profile + kind.
    var saveKey: AutoBiasKey {
        AutoBiasKey.preferred(camera: camera, profile: input, kind: kind)
    }

    fileprivate func matches(_ context: PersonalAutoContext) -> Bool {
        source == context.source && input == context.input && kind == context.kind && infoRevision == context.infoRevision
    }
}

/// What Remember My Tweaks would save, captured when the sheet opened.
struct PersonalAutoReview: Identifiable {
    let id = UUID()
    let source: URL
    let input: InputProfile
    let kind: AutoBiasKey.Kind
    let infoRevision: Int
    /// The item's normalized capture-metadata camera identity, or nil when absent.
    let camera: AutoBiasCameraIdentity?
    /// The file revision when the review opened; Save's `applyHere` requires the file revision to stay unchanged.
    let revision: UnifyFileFingerprint?
    let baseline: PersonalAutoBaseline
    /// The item's sliders and stored offset when the sheet opened; Save applies only if they are unchanged.
    let picture: PictureAdjustments
    let itemBias: AutoBias?
    /// The full offset from plain normalisation: the baseline to the current look, including any stored offset.
    let offset: AutoBias

    /// Primary key Remember My Tweaks saves: camera + kind when capture metadata identifies a camera,
    /// otherwise Input Profile + kind.
    var saveKey: AutoBiasKey {
        AutoBiasKey.preferred(camera: camera, profile: input, kind: kind)
    }
}

fileprivate struct PersonalAutoContext: Equatable, Sendable {
    let source: URL
    let input: InputProfile
    let kind: AutoBiasKey.Kind
    let infoRevision: Int
}

fileprivate struct PersonalAutoBatchTarget: Sendable {
    let url: URL
    let input: InputProfile
    let kind: AutoBiasKey.Kind
    let startBias: AutoBias?
    let revision: UnifyFileFingerprint
}

fileprivate struct CachedPersonalAutoCamera: Sendable {
    let camera: AutoBiasCameraIdentity?
    let revision: UnifyFileFingerprint
}

fileprivate struct PersonalAutoCameraRead: Sendable {
    let camera: AutoBiasCameraIdentity?
    let revision: UnifyFileFingerprint?
    /// True when Plan 53 metadata was read cleanly for `revision` (including untagged media with no camera tags).
    let verified: Bool
    /// False when the file changed on disk while metadata was being read or the task was cancelled.
    let stable: Bool

    func isCurrent(for source: URL) -> Bool {
        stable && UnifyFileFingerprint.resolved(source) == revision
    }
}

fileprivate struct ResolvedPersonalAuto: Sendable {
    let key: AutoBiasKey
    let offset: AutoBias?
}

fileprivate struct PersonalAutoLookup: Sendable {
    let cameraRead: PersonalAutoCameraRead
    let resolved: Result<ResolvedPersonalAuto?, Error>

    var camera: AutoBiasCameraIdentity? { cameraRead.camera }
    var cameraRevision: UnifyFileFingerprint? { cameraRead.verified ? cameraRead.revision : nil }

    func isCurrent(for source: URL) -> Bool {
        cameraRead.isCurrent(for: source)
    }
}

/// Off-main-actor reader for Personal Auto preferences and Plan 53 capture metadata.
fileprivate enum PersonalAutoReader {
    static func camera(for source: URL, cached: CachedPersonalAutoCamera?) async -> PersonalAutoCameraRead {
        guard let startRevision = UnifyFileFingerprint.resolved(source) else {
            return PersonalAutoCameraRead(camera: nil, revision: nil, verified: false, stable: true)
        }
        if let cached, cached.revision == startRevision {
            return PersonalAutoCameraRead(camera: cached.camera, revision: startRevision, verified: true, stable: true)
        }
        let metadata: MediaMetadata?
        let verified: Bool
        do {
            let catalog = try await MediaMetadataReader.readCatalog([source])
            metadata = catalog[source]
            verified = metadata != nil
        } catch {
            metadata = nil
            verified = false
        }
        guard !Task.isCancelled else {
            return PersonalAutoCameraRead(camera: nil, revision: startRevision, verified: false, stable: false)
        }
        guard UnifyFileFingerprint.resolved(source) == startRevision else {
            return PersonalAutoCameraRead(camera: nil, revision: startRevision, verified: false, stable: false)
        }
        return PersonalAutoCameraRead(
            camera: AutoBiasCameraIdentity(metadata: metadata),
            revision: startRevision,
            verified: verified,
            stable: true
        )
    }

    static func lookup(
        source: URL, input: InputProfile, kind: AutoBiasKey.Kind,
        cachedCamera: CachedPersonalAutoCamera?
    ) async -> PersonalAutoLookup {
        await Task.detached(priority: .userInitiated) {
            let cameraRead = await Self.camera(for: source, cached: cachedCamera)
            guard cameraRead.stable, !Task.isCancelled else {
                return PersonalAutoLookup(cameraRead: cameraRead, resolved: .success(nil))
            }
            let resolved: Result<ResolvedPersonalAuto?, Error> = Result {
                let entries = try AutoBiasStore.shared.entries()
                guard let entry = AutoBiasStore.resolve(
                    entries, camera: cameraRead.camera, profile: input, kind: kind
                ) else { return nil }
                let offset = try entry.resolvedOffset()
                return ResolvedPersonalAuto(key: entry.key, offset: offset)
            }
            return PersonalAutoLookup(cameraRead: cameraRead, resolved: resolved)
        }.value
    }

    static func cameraDetached(for source: URL, cached: CachedPersonalAutoCamera?) async -> PersonalAutoCameraRead {
        await Task.detached(priority: .userInitiated) {
            await Self.camera(for: source, cached: cached)
        }.value
    }

    static func cameras(for sources: [URL]) async -> [URL: PersonalAutoCameraRead] {
        var startRevisions: [URL: UnifyFileFingerprint] = [:]
        var present: [URL] = []
        for source in sources where startRevisions[source] == nil {
            if let revision = UnifyFileFingerprint.resolved(source) {
                startRevisions[source] = revision
                present.append(source)
            }
        }
        guard !present.isEmpty else { return [:] }
        let catalog: [URL: MediaMetadata]
        do {
            catalog = try await MediaMetadataReader.readCatalog(present)
        } catch {
            var fallback: [URL: MediaMetadata] = [:]
            for source in present {
                guard !Task.isCancelled else { return [:] }
                if let metadata = try? await MediaMetadataReader.read(source) {
                    fallback[source] = metadata
                }
            }
            catalog = fallback
        }
        guard !Task.isCancelled else { return [:] }
        var reads: [URL: PersonalAutoCameraRead] = [:]
        for source in present {
            let startRevision = startRevisions[source]
            let unchanged = UnifyFileFingerprint.resolved(source) == startRevision
            let metadata = catalog[source]
            reads[source] = PersonalAutoCameraRead(
                camera: unchanged ? AutoBiasCameraIdentity(metadata: metadata) : nil,
                revision: startRevision,
                verified: unchanged && metadata != nil,
                stable: unchanged
            )
        }
        return reads
    }
}

extension AutoBias.Control {
    var personalAutoTitle: String {
        switch self {
        case .exposure: "Exposure"
        case .contrast: "Contrast"
        case .brilliance: "Brilliance"
        case .blackPoint: "Black Point"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .saturation: "Saturation"
        case .vibrance: "Vibrance"
        case .warmth: "Warmth"
        case .tint: "Tint"
        }
    }

    fileprivate var personalAutoKeyPath: WritableKeyPath<PictureAdjustments, Double> {
        switch self {
        case .exposure: \.exposure
        case .contrast: \.contrast
        case .brilliance: \.brilliance
        case .blackPoint: \.blackPoint
        case .highlights: \.highlights
        case .shadows: \.shadows
        case .saturation: \.saturation
        case .vibrance: \.vibrance
        case .warmth: \.warmth
        case .tint: \.tint
        }
    }

    /// Matches the ranges `AutoBias` clamps to.
    fileprivate var personalAutoRange: ClosedRange<Double> { self == .exposure ? -4...4 : -1...1 }
}

enum PersonalAutoText {
    static func value(_ control: AutoBias.Control, _ offset: Double) -> String {
        let number = offset.formatted(.number.sign(strategy: .always()).precision(.fractionLength(2)))
        return control == .exposure ? number + " EV" : number
    }

    struct Row: Identifiable {
        let control: AutoBias.Control
        let offset: Double
        var id: AutoBias.Control { control }
    }

    /// The offsets in a fixed control order, for lists and accessibility labels.
    static func rows(_ bias: AutoBias) -> [Row] {
        AutoBias.Control.allCases.compactMap { control in bias.offsets[control].map { Row(control: control, offset: $0) } }
    }

    static func summary(_ bias: AutoBias) -> String {
        rows(bias).map { "\($0.control.personalAutoTitle) \(value($0.control, $0.offset))" }.joined(separator: ", ")
    }

    static func kind(_ kind: AutoBiasKey.Kind?, plural: Bool = false) -> String {
        switch kind {
        case .still: plural ? "stills" : "still"
        case .video: "video"
        case nil: "stills and video"
        }
    }

    static func key(_ key: AutoBiasKey) -> String {
        var parts: [String] = []
        if let camera = key.camera { parts.append(camera.displayName) }
        if let profile = key.profile { parts.append(profile.title) }
        if let kind = key.kind { parts.append(self.kind(kind)) }
        if parts.isEmpty { return "All files" }
        if key.camera == nil, key.profile == nil {
            return "All Input Profiles · " + parts[0]
        }
        return parts.joined(separator: " · ")
    }
}

extension Workspace {
    private var personalAutoContext: PersonalAutoContext? {
        guard let selection else { return nil }
        return PersonalAutoContext(
            source: selection,
            input: grade.input.supported(for: selection),
            kind: AutoBiasKey.Kind(source: selection),
            infoRevision: mediaInfoRevision
        )
    }

    private func cachedPersonalAutoCamera(for context: PersonalAutoContext) -> CachedPersonalAutoCamera? {
        guard let preference = personalAutoPreference,
              preference.matches(context),
              let revision = preference.cameraRevision else { return nil }
        return CachedPersonalAutoCamera(camera: preference.camera, revision: revision)
    }

    /// Resolves the active camera/profile `AutoBias` from `AutoBiasStore.shared` off the main actor
    /// for Auto Adjust, single-file Enhance, and Batch Enhance (Plan 115 §2.4).
    nonisolated static func resolveAutoBias(
        for source: URL,
        input: InputProfile,
        preloadedEntries: [AutoBiasStore.Entry]? = nil
    ) async -> AutoBias? {
        let entries: [AutoBiasStore.Entry]
        if let preloadedEntries {
            entries = preloadedEntries
        } else {
            guard let loaded = try? AutoBiasStore.shared.entries() else { return nil }
            entries = loaded
        }
        guard !entries.isEmpty else { return nil }
        let cameraRead = await PersonalAutoReader.camera(for: source, cached: nil)
        guard cameraRead.stable, !Task.isCancelled else { return nil }
        guard let entry = AutoBiasStore.resolve(
            entries,
            camera: cameraRead.camera,
            profile: input,
            kind: AutoBiasKey.Kind(source: source)
        ) else { return nil }
        return try? entry.resolvedOffset()
    }

    /// Whether Normalise Source is on for the selected file, so a stored offset takes effect.
    var personalAutoIsOn: Bool {
        guard let context = personalAutoContext else { return false }
        return grade.autoMode.resolved(for: context.source, input: context.input) != .off
    }

    /// Single-predicate availability for Remember My Tweaks (`UX-053`, `UXP-9`, Plan 115 §2.4).
    var personalAutoRememberAvailability: ActionAvailability {
        guard selection != nil else {
            return .disabled(item: "Remember My Tweaks", requirement: "open or select a file first")
        }
        guard personalAutoIsOn || personalAutoBaseline != nil else {
            return .disabled(item: "Remember My Tweaks", requirement: "run Auto Adjust or turn on Normalise Source, then move a slider")
        }
        return .enabled
    }

    var personalAutoBaseline: PersonalAutoBaseline? { selection.flatMap { personalAutoBaselines[$0] } }

    /// The remembered-tweaks offset genuinely active on the selected file right now — either its stored
    /// `grade.autoBias` (when Normalise Source is on) or the offset Auto Adjust / Enhance applied to its sliders.
    var personalAutoActiveItemBias: AutoBias? {
        if personalAutoIsOn {
            guard let itemBias = grade.autoBias, !itemBias.isEmpty else { return nil }
            return itemBias
        }
        guard let applied = personalAutoBaseline?.appliedSliderBias, !applied.isEmpty else { return nil }
        return applied
    }

    /// A saved preference that will apply next time Auto Adjust or Enhance runs on this file, shown quietly only
    /// when no offset is currently active on the file and Normalise Source is off.
    var personalAutoSavedPreviewBias: AutoBias? {
        guard personalAutoActiveItemBias == nil, !personalAutoIsOn else { return nil }
        guard let offset = personalAutoPreference?.offset, !offset.isEmpty else { return nil }
        return offset
    }

    /// The current preference when it differs from the item's stored copy and Normalise Source is on
    /// (including when the preference was removed or muted to zero while the item still keeps an older copy).
    var personalAutoUpdateAvailable: Bool {
        guard personalAutoIsOn, let context = personalAutoContext, let preference = personalAutoPreference,
              preference.matches(context) else { return false }
        return preference.offset != grade.autoBias
    }

    /// The Normalise Source picker. Turning it on for a file that had it off records the Adjustments sliders as
    /// the baseline for Remember My Tweaks. When the file has no stored offset, it also copies the current
    /// remembered tweaks, in the same edit as the mode change. Every other change sets the mode as before.
    func setSourceAutoMode(_ mode: AutoMode) {
        personalAutoRequest += 1
        guard let context = personalAutoContext else {
            grade.autoMode = mode
            return
        }
        let before = grade.autoMode.resolved(for: context.source, input: context.input)
        let after = mode.resolved(for: context.source, input: context.input)
        guard before == .off, after != .off else {
            grade.autoMode = mode
            presentPersonalAuto()
            return
        }
        guard grade.autoBias == nil else {
            personalAutoBaselines[context.source] = PersonalAutoBaseline(picture: grade.picture, fromEnabling: true)
            grade.autoMode = mode
            return
        }
        let request = personalAutoRequest
        let startMode = grade.autoMode
        let cachedCamera = cachedPersonalAutoCamera(for: context)
        Task { [weak self] in
            let lookup = await PersonalAutoReader.lookup(
                source: context.source, input: context.input, kind: context.kind,
                cachedCamera: cachedCamera
            )
            // Drop the read if the selection, file revision, Input Profile or Normalise Source choice changed, or another request followed.
            guard let self, self.personalAutoRequest == request, self.personalAutoContext == context,
                  self.grade.autoMode == startMode, self.grade.autoBias == nil,
                  lookup.isCurrent(for: context.source) else { return }
            var next = self.grade
            next.autoMode = mode
            if case .success(let resolved) = lookup.resolved { next.autoBias = resolved?.offset }
            // The sliders as they are just before normalisation applies, which is what the user nudges from.
            self.personalAutoBaselines[context.source] = PersonalAutoBaseline(picture: next.picture, fromEnabling: true)
            self.grade = next
            self.applyPersonalAutoLookup(lookup, context: context)
        }
    }

    /// Called when the Normalise Source controls are shown, and when the file, its revision, its Input Profile
    /// or Normalise Source changes while they are. A file whose normalisation is already on, inherited or
    /// loaded, is measured from its Adjustments values now: Lutty does not know what they were before.
    func presentPersonalAuto() {
        guard let context = personalAutoContext else {
            personalAutoPreference = nil
            personalAutoSuggestion = nil
            return
        }
        if personalAutoIsOn, personalAutoBaselines[context.source] == nil {
            personalAutoBaselines[context.source] = PersonalAutoBaseline(picture: grade.picture, fromEnabling: false)
        }
        if personalAutoPreference.map({ !$0.matches(context) }) ?? false {
            personalAutoPreference = nil
            personalAutoSuggestion = nil
        }
        refreshPersonalAutoPreference()
    }

    /// Restarts the measurement from the current Adjustments values, for a file whose earlier baseline is wrong.
    func restartPersonalAutoBaseline() {
        guard let context = personalAutoContext, personalAutoIsOn else { return }
        personalAutoBaselines[context.source] = PersonalAutoBaseline(picture: grade.picture, fromEnabling: false)
        personalAutoNotice = "Remember My Tweaks now measures changes from the current Adjustments values."
    }

    func refreshPersonalAutoPreference() {
        guard let context = personalAutoContext else { return }
        personalAutoPreferenceRequest += 1
        let request = personalAutoPreferenceRequest
        let cachedCamera = cachedPersonalAutoCamera(for: context)
        Task { [weak self] in
            let lookup = await PersonalAutoReader.lookup(
                source: context.source, input: context.input, kind: context.kind,
                cachedCamera: cachedCamera
            )
            guard let self, self.personalAutoPreferenceRequest == request,
                  lookup.isCurrent(for: context.source) else { return }
            self.applyPersonalAutoLookup(lookup, context: context)
        }
    }

    private func applyPersonalAutoLookup(_ lookup: PersonalAutoLookup, context: PersonalAutoContext) {
        guard personalAutoContext == context else { return }
        switch lookup.resolved {
        case .success(let resolved):
            personalAutoPreference = PersonalAutoPreference(
                source: context.source,
                input: context.input,
                kind: context.kind,
                infoRevision: context.infoRevision,
                camera: lookup.camera,
                cameraRevision: lookup.cameraRevision,
                key: resolved?.key,
                offset: resolved?.offset
            )
            refreshPersonalAutoSuggestion()
        case .failure(let error):
            personalAutoPreference = nil
            personalAutoSuggestion = nil
            personalAutoNotice = FailureText(
                doing: "read your remembered tweaks", unaffected: "Auto Adjust was used without them.", error: error).text
        }
    }

    /// Opens the Remember My Tweaks review for the nudge since the baseline (either from Auto Adjust or Normalise Source).
    func reviewPersonalAuto() {
        guard let context = personalAutoContext else { return }
        let sourceAutoActive = personalAutoIsOn
        guard sourceAutoActive || personalAutoBaselines[context.source] != nil else {
            personalAutoNotice = "Run Auto Adjust or turn on Normalise Source, tweak Adjustments, then choose Remember My Tweaks."
            return
        }
        guard let baseline = personalAutoBaselines[context.source] else {
            presentPersonalAuto()
            personalAutoNotice = "Tweak Adjustments, then choose Remember My Tweaks."
            return
        }
        // When Normalise Source is active, the rendered picture is normalisation + stored autoBias + sliders.
        // When measuring from Auto Adjust, the sliders themselves already hold the full adjusted picture.
        let adjusted = sourceAutoActive
            ? (grade.autoBias?.applying(to: grade.picture) ?? grade.picture)
            : grade.picture
        let offset: AutoBias
        do {
            offset = try AutoBias.difference(from: baseline.picture, to: adjusted)
        } catch {
            personalAutoNotice = FailureText.plainReason(for: error)
            return
        }
        guard !offset.isEmpty else {
            personalAutoNotice = "Tweak an Adjustments slider, then choose Remember My Tweaks."
            return
        }
        personalAutoNotice = nil
        personalAutoRequest += 1
        let request = personalAutoRequest
        let startPicture = grade.picture
        let startBias = grade.autoBias
        if let cached = cachedPersonalAutoCamera(for: context),
           UnifyFileFingerprint.resolved(context.source) == cached.revision {
            personalAutoReview = PersonalAutoReview(
                source: context.source, input: context.input, kind: context.kind,
                infoRevision: context.infoRevision, camera: cached.camera, revision: cached.revision,
                baseline: baseline, picture: startPicture, itemBias: startBias, offset: offset
            )
            return
        }
        Task { [weak self] in
            let cameraRead = await PersonalAutoReader.cameraDetached(for: context.source, cached: nil)
            guard let self, self.personalAutoRequest == request, self.personalAutoContext == context,
                  (self.personalAutoIsOn || self.personalAutoBaselines[context.source] != nil),
                  self.personalAutoBaselines[context.source] == baseline,
                  self.grade.picture == startPicture, self.grade.autoBias == startBias,
                  cameraRead.isCurrent(for: context.source) else { return }
            self.personalAutoReview = PersonalAutoReview(
                source: context.source, input: context.input, kind: context.kind,
                infoRevision: context.infoRevision, camera: cameraRead.camera, revision: cameraRead.revision,
                baseline: baseline, picture: startPicture, itemBias: startBias, offset: offset
            )
        }
    }

    /// Saves the reviewed offset for the file's camera and kind when capture metadata identifies a camera
    /// (otherwise Input Profile and kind), and optionally as the fallback for all files of that kind.
    /// With `applyHere`, the file then stores the saved copy and its taught sliders return to the baseline
    /// in one edit, so the picture does not change and unrelated Adjustments edits stay.
    func savePersonalAuto(_ review: PersonalAutoReview, includeFallback: Bool, applyHere: Bool) {
        personalAutoReview = nil
        personalAutoRequest += 1
        let request = personalAutoRequest
        var keys = [review.saveKey]
        if includeFallback { keys.append(AutoBiasKey(kind: review.kind)) }
        let entries = keys.map { AutoBiasStore.Entry(key: $0, offset: review.offset) }
        let title = PersonalAutoText.key(keys[0])
        Task { [weak self] in
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try AutoBiasStore.shared.set(entries)
                    return nil
                } catch {
                    return FailureText(doing: "save your remembered tweaks", unaffected: "This file’s edit is unchanged.",
                                       error: error).text
                }
            }.value
            guard let self else { return }
            if let failure {
                self.personalAutoNotice = failure
                self.refreshPersonalAutoPreference()
                return
            }
            self.personalAutoNotice = "Saved remembered tweaks for \(title)."
                + (includeFallback ? " Also used for other \(PersonalAutoText.kind(review.kind, plural: true))." : "")
            NotificationCenter.default.post(name: .luttyAutoBiasStoreDidChange, object: nil)
            self.refreshPersonalAutoPreference()
            guard applyHere && self.personalAutoIsOn else { return }
            guard self.personalAutoRequest == request, self.selection == review.source,
                  self.mediaInfoRevision == review.infoRevision, self.personalAutoIsOn,
                  self.grade.input.supported(for: review.source) == review.input,
                  self.grade.picture == review.picture, self.grade.autoBias == review.itemBias,
                  UnifyFileFingerprint.resolved(review.source) == review.revision else {
                self.personalAutoNotice = "Saved remembered tweaks for \(title). This file changed while saving, so its "
                    + "edit was left as it was."
                return
            }
            var next = self.grade
            next.picture = Self.carryingNudge(out: next.picture, baseline: review.baseline.picture)
            next.autoBias = review.offset
            self.edit("Remember My Tweaks", scope: .styles, grade: next)
        }
    }

    /// Switches the active remembered-tweaks offset off for the selected file, as one undoable edit.
    /// Works both when Normalise Source stores `grade.autoBias` and when Auto Adjust or Enhance applied the
    /// offset directly into the Adjustments sliders.
    func clearItemPersonalAuto() {
        if personalAutoIsOn, grade.autoBias != nil {
            personalAutoRequest += 1
            var next = grade
            next.autoBias = nil
            edit("Turn Off Remembered Tweaks for This File", scope: .styles, grade: next)
            return
        }
        guard !personalAutoIsOn,
              let asset = selection,
              var baseline = personalAutoBaselines[asset],
              let appliedBias = baseline.appliedSliderBias,
              let appliedPicture = baseline.appliedSliderPicture else { return }
        personalAutoRequest += 1
        var next = grade
        for control in appliedBias.offsets.keys {
            let keyPath = control.personalAutoKeyPath
            let range = control.personalAutoRange
            let delta = appliedPicture[keyPath: keyPath] - baseline.picture[keyPath: keyPath]
            guard delta != 0 else { continue }
            let shifted = next.picture[keyPath: keyPath] - delta
            next.picture[keyPath: keyPath] = min(max(shifted, range.lowerBound), range.upperBound)
        }
        baseline.appliedSliderBias = nil
        baseline.appliedSliderPicture = nil
        personalAutoBaselines[asset] = baseline
        if styleAutoReport?.asset == asset {
            styleAutoReport?.appliedBias = nil
        }
        if next.picture != grade.picture {
            edit("Turn Off Remembered Tweaks for This File", scope: .styles, grade: next)
        }
    }

    /// Copies the current remembered tweaks to the selected file, as one undoable edit. The preference is read
    /// again so a change made in Settings or the CLI since the controls appeared is the one copied.
    func updateItemPersonalAuto() {
        guard let context = personalAutoContext, personalAutoIsOn else { return }
        personalAutoRequest += 1
        let request = personalAutoRequest
        let startBias = grade.autoBias
        let cachedCamera = cachedPersonalAutoCamera(for: context)
        Task { [weak self] in
            let lookup = await PersonalAutoReader.lookup(
                source: context.source, input: context.input, kind: context.kind,
                cachedCamera: cachedCamera
            )
            guard let self, self.personalAutoRequest == request, self.personalAutoContext == context,
                  self.personalAutoIsOn, self.grade.autoBias == startBias,
                  lookup.isCurrent(for: context.source) else { return }
            self.applyPersonalAutoLookup(lookup, context: context)
            guard case .success(let resolved) = lookup.resolved else { return }
            let offset = resolved?.offset
            guard offset != startBias else {
                if offset == nil {
                    self.personalAutoNotice = "There are no remembered tweaks for this file now."
                }
                return
            }
            var next = self.grade
            next.autoBias = offset
            self.edit("Update Remembered Tweaks", scope: .styles, grade: next)
        }
    }

    /// Copies the current remembered tweaks onto every target file whose Normalise Source is on, as one undoable step.
    func updatePersonalAuto(for targets: [URL], scope: EditScope = .batch) {
        let present = Set(media)
        var seen: Set<URL> = []
        let ordered = targets.filter { present.contains($0) && seen.insert($0).inserted }
        guard !ordered.isEmpty else { return }

        personalAutoBatchRequest += 1
        let request = personalAutoBatchRequest
        personalAutoBatchUpdating = true
        personalAutoBatchSummary = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadLibrarySlice(forFiles: ordered)
            guard self.personalAutoBatchRequest == request else { return }
            if self.needsSavedEdits(ordered) {
                self.personalAutoBatchUpdating = false
                let message = "Couldn’t read the saved edits for every target file, so nothing was changed."
                self.personalAutoBatchSummary = message
                self.status = message
                luttyAnnounce(message)
                return
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if self.whenCameraTagsKnown(ordered, { continuation.resume() }) { continuation.resume() }
            }
            guard self.personalAutoBatchRequest == request else { return }

            var snapshots: [PersonalAutoBatchTarget] = []
            for url in ordered where self.media.contains(url) {
                let current = self.resolvedGrade(for: url)
                let input = current.input.supported(for: url)
                guard current.autoMode.resolved(for: url, input: input) != .off,
                      let revision = UnifyFileFingerprint.resolved(url) else { continue }
                snapshots.append(PersonalAutoBatchTarget(
                    url: url,
                    input: input,
                    kind: AutoBiasKey.Kind(source: url),
                    startBias: current.autoBias,
                    revision: revision
                ))
            }
            guard !snapshots.isEmpty else {
                self.personalAutoBatchUpdating = false
                let message = "None of the target files have Normalise Source on, so nothing was changed."
                self.personalAutoBatchSummary = message
                self.personalAutoNotice = message
                self.status = message
                luttyAnnounce(message)
                return
            }

            let targetsToResolve = snapshots
            let resolvedResult = await Task.detached(priority: .userInitiated) { () -> Result<[(PersonalAutoBatchTarget, AutoBias?)], Error> in
                do {
                    let entries = try AutoBiasStore.shared.entries()
                    let cameraReads = await PersonalAutoReader.cameras(for: targetsToResolve.map(\.url))
                    var updates: [(PersonalAutoBatchTarget, AutoBias?)] = []
                    for snap in targetsToResolve {
                        guard let read = cameraReads[snap.url], read.stable, read.revision == snap.revision else { continue }
                        let entry = AutoBiasStore.resolve(
                            entries, camera: read.camera, profile: snap.input, kind: snap.kind
                        )
                        let bias = try entry?.resolvedOffset()
                        updates.append((snap, bias))
                    }
                    return .success(updates)
                } catch {
                    return .failure(error)
                }
            }.value

            guard self.personalAutoBatchRequest == request else { return }
            self.personalAutoBatchUpdating = false

            switch resolvedResult {
            case .failure(let error):
                let message = FailureText(
                    doing: "read your remembered tweaks",
                    unaffected: "Your files are unchanged.",
                    error: error
                ).text
                self.personalAutoBatchSummary = message
                self.personalAutoNotice = message
                self.status = message
                luttyAnnounce(message)
            case .success(let resolved):
                var changes: [EditHistoryChange] = []
                var grades: [URL: Grade] = [:]
                for (snap, bias) in resolved {
                    guard self.media.contains(snap.url),
                          UnifyFileFingerprint.resolved(snap.url) == snap.revision else { continue }
                    let current = self.resolvedGrade(for: snap.url)
                    let input = current.input.supported(for: snap.url)
                    guard input == snap.input,
                          current.autoMode.resolved(for: snap.url, input: input) != .off,
                          current.autoBias == snap.startBias,
                          current.autoBias != bias else { continue }
                    var next = current
                    next.autoBias = bias
                    changes.append(EditHistoryChange(media: snap.url, before: current, after: next))
                    grades[snap.url] = next
                }
                guard !changes.isEmpty else {
                    let message = "Target files already use your latest remembered tweaks."
                    self.personalAutoBatchSummary = message
                    self.personalAutoNotice = message
                    self.status = message
                    luttyAnnounce(message)
                    self.refreshPersonalAutoPreference()
                    return
                }
                self.applyGradeChanges(changes, grades: grades, label: "Update Remembered Tweaks", scope: scope)
                let count = changes.count
                let noun = count == 1 ? "file" : "files"
                let message = "Updated remembered tweaks on \(count) \(noun). Undo restores them all."
                self.personalAutoBatchSummary = message
                self.personalAutoNotice = message
                self.status = message
                luttyAnnounce(message)
                self.refreshPersonalAutoPreference()
            }
        }
    }

    /// Records the plain-Auto Picture baseline after single-file Enhance applies Tone, White Balance or Vibrance
    /// while Normalise Source is off, so Remember My Tweaks, per-file switch-off and Stage 2 suggestions work after Enhance.
    func recordEnhancePersonalAutoBaseline(
        result: EnhanceResult,
        acceptedOutcomes: [EnhanceOutcome],
        nextPicture: PictureAdjustments,
        asset: URL
    ) {
        guard selection == asset, !personalAutoIsOn, let raw = result.unbiasedPicture else { return }
        let pictureSteps: Set<EnhanceStep> = [.tone, .whiteBalance, .vibrance]
        var acceptedPictureSteps: Set<EnhanceStep> = []
        for outcome in acceptedOutcomes where outcome.state == .applied || outcome.state == .ok {
            if pictureSteps.contains(outcome.step) { acceptedPictureSteps.insert(outcome.step) }
        }
        guard !acceptedPictureSteps.isEmpty else { return }
        var baselinePicture = nextPicture
        for step in acceptedPictureSteps {
            switch step {
            case .tone:
                baselinePicture.exposure = raw.exposure
                baselinePicture.brilliance = raw.brilliance
                baselinePicture.contrast = raw.contrast
                baselinePicture.highlights = raw.highlights
                baselinePicture.shadows = raw.shadows
                baselinePicture.blackPoint = raw.blackPoint
            case .whiteBalance:
                baselinePicture.warmth = raw.warmth
                baselinePicture.tint = raw.tint
            case .vibrance:
                baselinePicture.vibrance = raw.vibrance
            default:
                break
            }
        }
        let appliedBias = (result.appliedAutoBias != nil && baselinePicture != nextPicture) ? result.appliedAutoBias : nil
        personalAutoBaselines[asset] = PersonalAutoBaseline(
            picture: baselinePicture,
            fromEnabling: true,
            appliedSliderBias: appliedBias,
            appliedSliderPicture: appliedBias != nil ? nextPicture : nil
        )
    }

    // MARK: - Stage 2 Suggestions

    /// Observes direct manual Picture tweaks after Auto in this session. Programmatic edits (Auto Adjust, Enhance,
    /// resets, recipes, paste, Automation, Undo, linked looks) do not count.
    func personalAutoGradeCommitted(from old: Grade, to new: Grade, asset: URL) {
        guard editIntent == nil, !applyingEditHistory, !switchingMedia,
              recordedStyleAuto == nil, recordedEnhance == nil else { return }
        guard old.picture != new.picture else { return }
        guard let baseline = personalAutoBaselines[asset], baseline.fromEnabling else { return }
        if sliderGesture != nil {
            personalAutoPendingSuggestionAsset = asset
            return
        }
        personalAutoSuggestionDebounceTask?.cancel()
        personalAutoSuggestionDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.recordPersonalAutoObservation(for: asset)
        }
    }

    /// Flushes a dragged slider's post-Auto tweak once the drag ends.
    func personalAutoSliderEditingEnded() {
        guard let asset = personalAutoPendingSuggestionAsset else { return }
        personalAutoPendingSuggestionAsset = nil
        recordPersonalAutoObservation(for: asset)
    }

    /// Removes evidence for any file whose edit was undone so undone changes never count toward a suggestion.
    func personalAutoDidUndo(affected: Set<URL>) {
        guard !affected.isEmpty else { return }
        if let pending = personalAutoPendingSuggestionAsset, affected.contains(pending) {
            personalAutoPendingSuggestionAsset = nil
        }
        if let selection, affected.contains(selection) {
            personalAutoSuggestionDebounceTask?.cancel()
        }
        let fileIDs = affected.map(AutoBiasSuggestionEvidence.fileIdentifier(for:))
        let currentSelection = selection
        Task { @MainActor [weak self] in
            await Task.detached(priority: .utility) {
                for fileID in fileIDs {
                    try? AutoBiasStore.shared.removeObservedFile(fileID: fileID)
                }
            }.value
            guard let self, self.selection == currentSelection else { return }
            self.refreshPersonalAutoSuggestion()
        }
    }

    /// Clears Auto baselines for files whose Picture sliders were overwritten externally (paste, recipe, Automation,
    /// linked looks, Batch Enhance) so those changes are never counted as manual post-Auto tweaks.
    func personalAutoExternalGradesApplied(_ changes: [EditHistoryChange]) {
        for change in changes where change.before.picture != change.after.picture {
            personalAutoBaselines[change.media] = nil
            if personalAutoPendingSuggestionAsset == change.media {
                personalAutoPendingSuggestionAsset = nil
            }
            if selection == change.media {
                personalAutoSuggestionDebounceTask?.cancel()
            }
        }
    }

    private func recordPersonalAutoObservation(for asset: URL) {
        guard selection == asset,
              let context = personalAutoContext,
              let baseline = personalAutoBaselines[asset],
              baseline.fromEnabling else { return }
        let adjusted = personalAutoIsOn
            ? (grade.autoBias?.applying(to: grade.picture) ?? grade.picture)
            : grade.picture
        guard let offset = try? AutoBias.difference(from: baseline.picture, to: adjusted) else { return }
        let fileID = AutoBiasSuggestionEvidence.fileIdentifier(for: asset)
        let kind = context.kind
        let cachedCamera = cachedPersonalAutoCamera(for: context)
        personalAutoSuggestionRequest += 1
        let request = personalAutoSuggestionRequest
        Task { @MainActor [weak self] in
            let suggestion = await Task.detached(priority: .utility) { () -> AutoBiasSuggestion? in
                let read = await PersonalAutoReader.camera(for: asset, cached: cachedCamera)
                guard read.stable, let camera = read.camera else { return nil }
                let key = AutoBiasSuggestionKey(camera: camera, kind: kind)
                return try? AutoBiasStore.shared.recordObservation(
                    fileID: fileID,
                    key: key,
                    offset: offset.isEmpty ? nil : offset,
                    source: .manual
                )
            }.value
            guard let self, self.personalAutoSuggestionRequest == request, self.selection == asset else { return }
            self.personalAutoSuggestion = suggestion
        }
    }

    /// Checks whether the selected file's camera and kind currently has an undismissed Stage 2 suggestion.
    func refreshPersonalAutoSuggestion() {
        guard let asset = selection,
              let preference = personalAutoPreference,
              let camera = preference.camera else {
            personalAutoSuggestion = nil
            return
        }
        let key = AutoBiasSuggestionKey(camera: camera, kind: preference.kind)
        personalAutoSuggestionRequest += 1
        let request = personalAutoSuggestionRequest
        Task { @MainActor [weak self] in
            let suggestion = await Task.detached(priority: .utility) { () -> AutoBiasSuggestion? in
                try? AutoBiasStore.shared.suggestion(for: key)
            }.value
            guard let self, self.personalAutoSuggestionRequest == request, self.selection == asset else { return }
            self.personalAutoSuggestion = suggestion
        }
    }

    /// Accepts the active Stage 2 suggestion, saving the averaged offset for that camera and kind.
    /// Existing edits on files are left untouched.
    func acceptPersonalAutoSuggestion() {
        guard let suggestion = personalAutoSuggestion else { return }
        personalAutoSuggestion = nil
        let title = PersonalAutoText.key(suggestion.key.autoBiasKey)
        let summary = PersonalAutoText.summary(suggestion.offset)
        Task { @MainActor [weak self] in
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try AutoBiasStore.shared.acceptSuggestion(suggestion)
                    return nil
                } catch {
                    return FailureText(
                        doing: "save your remembered tweaks",
                        unaffected: "Your files are unchanged.",
                        error: error
                    ).text
                }
            }.value
            guard let self else { return }
            if let failure {
                self.personalAutoNotice = failure
                self.status = failure
                luttyAnnounce(failure)
                return
            }
            let notice = "Saved remembered tweaks for \(title): \(summary)."
            self.personalAutoNotice = notice
            self.lastCommandNotice = notice
            self.status = notice
            luttyAnnounce(notice)
            NotificationCenter.default.post(name: .luttyAutoBiasStoreDidChange, object: nil)
            self.refreshPersonalAutoPreference()
        }
    }

    /// Permanently dismisses the active Stage 2 suggestion for its camera and kind.
    func dismissPersonalAutoSuggestion() {
        guard let suggestion = personalAutoSuggestion else { return }
        personalAutoSuggestion = nil
        let key = suggestion.key
        Task.detached(priority: .utility) {
            try? AutoBiasStore.shared.dismissSuggestion(for: key)
        }
    }

    /// Returns every taught control to its baseline value. With the full offset stored on the file, rendering
    /// then matches exactly what the user saw, and PictureAdjustments fields it does not carry are untouched.
    private static func carryingNudge(out picture: PictureAdjustments,
                                      baseline: PictureAdjustments) -> PictureAdjustments {
        var result = picture
        for control in AutoBias.Control.allCases {
            let keyPath = control.personalAutoKeyPath
            let range = control.personalAutoRange
            result[keyPath: keyPath] = min(max(baseline[keyPath: keyPath], range.lowerBound), range.upperBound)
        }
        return result
    }
}
