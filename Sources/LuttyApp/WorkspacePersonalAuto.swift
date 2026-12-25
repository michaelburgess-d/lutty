import Foundation
import LuttyCore

extension Notification.Name {
    static let luttyAutoBiasStoreDidChange = Notification.Name("LuttyAutoBiasStoreDidChange")
}

/// The Adjustments values a remembered-tweaks nudge is measured from.
struct PersonalAutoBaseline: Equatable {
    var picture: PictureAdjustments
    /// True when this session turned Normalise Source on, ran Auto Adjust, or ran Enhance on the file.
    /// False when Normalise Source was already on when the file was shown, or the user restarted the
    /// measurement: earlier settings from before it are then unknown.
    var fromEnabling: Bool
    /// True while direct manual nudges from this baseline count toward Stage 2 suggestions.
    /// Cleared by Undo, resets, Batch Enhance, Enhance on Open, or already-on Normalise Source.
    var countsForSuggestions: Bool
    /// The sliders just after Auto ran, so undoing that run can be told from undoing a later tweak.
    var applied: PictureAdjustments?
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
}

fileprivate struct PersonalAutoBatchUpdate: Sendable {
    let target: PersonalAutoBatchTarget
    let bias: AutoBias?
}

fileprivate struct PersonalAutoBatchOutput: Sendable {
    let updates: [PersonalAutoBatchUpdate]
    let skippedUnread: Int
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
    /// `grade.autoBias` (when Normalise Source is on) or the controls still holding what Auto Adjust / Enhance left.
    var personalAutoActiveItemBias: AutoBias? {
        if personalAutoIsOn {
            if let itemBias = grade.autoBias, !itemBias.isEmpty { return itemBias }
        }
        return grade.picture.autoTweaks.activeBias(in: grade.picture)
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
        if grade.autoBias != nil {
            personalAutoBaselines[context.source] = PersonalAutoBaseline(
                picture: grade.picture.withoutAutoTweaks,
                fromEnabling: true,
                countsForSuggestions: true
            )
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
            self.personalAutoBaselines[context.source] = PersonalAutoBaseline(
                picture: next.picture.withoutAutoTweaks,
                fromEnabling: true,
                countsForSuggestions: true
            )
            self.edit("Change Auto", scope: .styles, grade: next)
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
            personalAutoBaselines[context.source] = PersonalAutoBaseline(
                picture: grade.picture.withoutAutoTweaks,
                fromEnabling: false,
                countsForSuggestions: false
            )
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
        personalAutoBaselines[context.source] = PersonalAutoBaseline(
            picture: grade.picture.withoutAutoTweaks,
            fromEnabling: false,
            countsForSuggestions: false
        )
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
                doing: "read your remembered tweaks", unaffected: "Your files are unchanged.", error: error).text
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
        let work = enqueueSuggestionStep(priority: .userInitiated) { () async -> String? in
            do {
                try AutoBiasStore.shared.set(entries)
                return nil
            } catch {
                return FailureText(doing: "save your remembered tweaks", unaffected: "This file’s edit is unchanged.",
                                   error: error).text
            }
        }
        Task { [weak self] in
            let failure = await work.value
            guard let self else { return }
            if let failure {
                self.personalAutoNotice = failure
                self.refreshPersonalAutoPreference()
                return
            }
            self.personalAutoNotice = "Saved remembered tweaks for \(title)."
                + (includeFallback ? " Also used for other \(PersonalAutoText.kind(review.kind, plural: true))." : "")
            NotificationCenter.default.post(name: .luttyAutoBiasStoreDidChange, object: nil)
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
            next.picture = AutoBias.resetControls(in: next.picture, to: review.baseline.picture)
            next.autoBias = review.offset
            self.edit("Remember My Tweaks", scope: .styles, grade: next)
        }
    }

    /// Switches the active remembered-tweaks offset off for the selected file, as one undoable edit.
    /// Works both when Normalise Source stores `grade.autoBias` and when Auto Adjust or Enhance applied the
    /// offset directly into the Adjustments sliders. Controls the person moved since Auto ran stay untouched.
    func clearItemPersonalAuto() {
        guard personalAutoActiveItemBias != nil else { return }
        personalAutoRequest += 1
        var next = grade
        if personalAutoIsOn { next.autoBias = nil }
        next.picture = grade.picture.turningOffAutoTweaks()
        edit("Turn Off Remembered Tweaks for This File", scope: .styles, grade: next)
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
            guard lookup.cameraRead.verified else {
                self.personalAutoNotice = "Couldn’t read metadata for this file, so its remembered tweaks were left unchanged."
                return
            }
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
            next.picture = next.picture.replacingAutoTweaks(with: offset)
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
        let startMountID = projectSession.mountID
        personalAutoBatchUpdating = true
        personalAutoBatchSummary = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadLibrarySlice(forFiles: ordered)
            guard self.personalAutoBatchRequest == request, self.projectSession.mountID == startMountID else { return }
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
            guard self.personalAutoBatchRequest == request, self.projectSession.mountID == startMountID else { return }

            let mediaSet = Set(self.media)
            var snapshots: [PersonalAutoBatchTarget] = []
            for url in ordered where mediaSet.contains(url) {
                let current = self.resolvedGrade(for: url)
                let input = current.input.supported(for: url)
                guard current.autoMode.resolved(for: url, input: input) != .off else { continue }
                snapshots.append(PersonalAutoBatchTarget(
                    url: url,
                    input: input,
                    kind: AutoBiasKey.Kind(source: url),
                    startBias: current.autoBias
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
            let resolvedResult = await Task.detached(priority: .userInitiated) { () -> Result<PersonalAutoBatchOutput, Error> in
                do {
                    let entries = try AutoBiasStore.shared.entries()
                    let cameraReads = await PersonalAutoReader.cameras(for: targetsToResolve.map(\.url))
                    var updates: [PersonalAutoBatchUpdate] = []
                    var skippedUnread = 0
                    for snap in targetsToResolve {
                        guard let read = cameraReads[snap.url], read.stable, read.verified else {
                            skippedUnread += 1
                            continue
                        }
                        let entry = AutoBiasStore.resolve(
                            entries, camera: read.camera, profile: snap.input, kind: snap.kind
                        )
                        let bias = try entry?.resolvedOffset()
                        updates.append(PersonalAutoBatchUpdate(target: snap, bias: bias))
                    }
                    return .success(PersonalAutoBatchOutput(updates: updates, skippedUnread: skippedUnread))
                } catch {
                    return .failure(error)
                }
            }.value

            guard self.personalAutoBatchRequest == request, self.projectSession.mountID == startMountID else { return }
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
            case .success(let output):
                let currentMedia = Set(self.media)
                var changes: [EditHistoryChange] = []
                var grades: [URL: Grade] = [:]
                for item in output.updates {
                    let snap = item.target
                    guard currentMedia.contains(snap.url) else { continue }
                    let current = self.resolvedGrade(for: snap.url)
                    let input = current.input.supported(for: snap.url)
                    guard input == snap.input,
                          current.autoMode.resolved(for: snap.url, input: input) != .off,
                          current.autoBias == snap.startBias,
                          current.autoBias != item.bias else { continue }
                    var next = current
                    next.autoBias = item.bias
                    next.picture = next.picture.replacingAutoTweaks(with: item.bias)
                    changes.append(EditHistoryChange(media: snap.url, before: current, after: next))
                    grades[snap.url] = next
                }
                let skipped = output.skippedUnread
                let skipSuffix = skipped > 0
                    ? " Skipped \(skipped) \(skipped == 1 ? "file" : "files") whose metadata couldn’t be read."
                    : ""
                guard !changes.isEmpty else {
                    let message: String
                    if skipped > 0 && skipped == targetsToResolve.count {
                        message = "Couldn’t read metadata for \(skipped) \(skipped == 1 ? "file" : "files"), so nothing was changed."
                    } else {
                        message = "Target files already use your latest remembered tweaks." + skipSuffix
                    }
                    self.personalAutoBatchSummary = message
                    self.personalAutoNotice = message
                    self.status = message
                    luttyAnnounce(message)
                    self.refreshPersonalAutoPreference()
                    return
                }
                // What later tweaks are measured from has no tweaks in it, so this doesn't change it.
                let baselines = self.personalAutoBaselines
                self.applyGradeChanges(changes, grades: grades, label: "Update Remembered Tweaks", scope: scope)
                self.personalAutoBaselines = baselines
                let count = changes.count
                let noun = count == 1 ? "file" : "files"
                let message = "Updated remembered tweaks on \(count) \(noun). Undo restores them all." + skipSuffix
                self.personalAutoBatchSummary = message
                self.personalAutoNotice = message
                self.status = message
                luttyAnnounce(message)
                self.refreshPersonalAutoPreference()
            }
        }
    }

    /// Remembers what plain Auto set for `controls`, which later tweaks are measured from. A partial run keeps the
    /// earlier values of other controls only while they still count; after Undo or a reset it starts again.
    func recordAutoAdjustPersonalAuto(
        asset: URL,
        controls: Set<StyleAutoControl>,
        rawPicture: PictureAdjustments,
        appliedPicture: PictureAdjustments,
        countsForSuggestions: Bool
    ) {
        guard !controls.isEmpty else { return }
        var plain = rawPicture.withoutAutoTweaks
        for control in controls { plain[keyPath: control.keyPath] = rawPicture[keyPath: control.keyPath] }
        if let earlier = personalAutoBaselines[asset], earlier.countsForSuggestions {
            for control in StyleAutoControl.allCases where !controls.contains(control) {
                plain[keyPath: control.keyPath] = earlier.picture[keyPath: control.keyPath]
            }
            plain.saturation = earlier.picture.saturation
        }
        personalAutoBaselines[asset] = PersonalAutoBaseline(
            picture: plain,
            fromEnabling: countsForSuggestions,
            countsForSuggestions: countsForSuggestions,
            applied: appliedPicture
        )
    }

    /// As `recordAutoAdjustPersonalAuto`, for the steps of an Enhance, Batch Enhance or Enhance on Open run that were kept.
    func recordEnhancePersonalAutoBaseline(
        result: EnhanceResult,
        acceptedOutcomes: [EnhanceOutcome],
        nextGrade: Grade,
        asset: URL,
        countsForSuggestions: Bool
    ) {
        guard let raw = result.unbiasedPicture else { return }
        let acceptedSteps = acceptedOutcomes
            .filter { ($0.state == .applied || $0.state == .ok) && result.estimatedSteps.contains($0.step) }
            .map(\.step)
        let controls = Enhance.styleControls(for: acceptedSteps).intersection(result.estimatedControls)
        var plain = nextGrade.picture
        for control in controls { plain[keyPath: control.keyPath] = raw[keyPath: control.keyPath] }
        recordAutoAdjustPersonalAuto(
            asset: asset,
            controls: controls,
            rawPicture: plain,
            appliedPicture: nextGrade.picture,
            countsForSuggestions: countsForSuggestions
        )
    }

    /// Switching an Enhance step off or on isn't the person's tweak, so it moves what later tweaks are measured from.
    func personalAutoEnhanceStepSwitched(_ step: EnhanceStep, asset: URL, picture: PictureAdjustments) {
        let plain = picture.withoutAutoTweaks
        for control in Enhance.styleControls(for: [step]) {
            personalAutoBaselines[asset]?.picture[keyPath: control.keyPath] = plain[keyPath: control.keyPath]
        }
        personalAutoBaselines[asset]?.applied = picture
    }

    // MARK: - Stage 2 Suggestions

    private func cancelPersonalAutoSuggestionDebounce() {
        personalAutoSuggestionDebounceTask?.cancel()
        personalAutoSuggestionDebounceTask = nil
    }

    /// Runs Stage 2 suggestion operations strictly one at a time in submission order so a later Undo, Dismiss,
    /// Accept or Save can never be overwritten by an earlier observation task.
    private func enqueueSuggestionStep<T: Sendable>(
        priority: TaskPriority = .userInitiated,
        _ operation: @escaping @Sendable () async -> T
    ) -> Task<T, Never> {
        let previous = personalAutoSuggestionQueue
        let task = Task.detached(priority: priority) {
            await previous?.value
            return await operation()
        }
        personalAutoSuggestionQueue = Task {
            _ = await task.value
        }
        return task
    }

    /// Cancels delayed suggestion recording when the selected file changes.
    func personalAutoSelectionChanged() {
        cancelPersonalAutoSuggestionDebounce()
        personalAutoPendingSuggestionAsset = nil
    }

    /// Holds a delayed suggestion recording until the drag ends, so mid-drag values are never written.
    func personalAutoSliderEditingBegan() {
        if personalAutoSuggestionDebounceTask != nil { personalAutoPendingSuggestionAsset = selection }
        cancelPersonalAutoSuggestionDebounce()
    }

    /// Forgets what Auto set on `asset`, after a reset or an edit from elsewhere replaced it. Nothing is then measured
    /// from it until Auto runs again. With Normalise Source on, the selected file is measured from its sliders now.
    func personalAutoStopSuggestions(for asset: URL?) {
        guard let asset else { return }
        personalAutoBaselines[asset] = asset == selection && personalAutoIsOn
            ? PersonalAutoBaseline(picture: grade.picture.withoutAutoTweaks, fromEnabling: false, countsForSuggestions: false)
            : nil
        if personalAutoPendingSuggestionAsset == asset {
            personalAutoPendingSuggestionAsset = nil
        }
        if selection == asset {
            cancelPersonalAutoSuggestionDebounce()
        }
    }

    /// Cancels in-flight Personal Auto requests and clears session-only state on project close or switch.
    func resetPersonalAutoForProjectSwitch() {
        personalAutoRequest += 1
        personalAutoPreferenceRequest += 1
        personalAutoBatchRequest += 1
        personalAutoSuggestionRequest += 1
        cancelPersonalAutoSuggestionDebounce()
        personalAutoObservationTask?.cancel()
        personalAutoObservationTask = nil
        personalAutoPendingSuggestionAsset = nil
        personalAutoBaselines = [:]
        personalAutoPreference = nil
        personalAutoReview = nil
        personalAutoNotice = nil
        personalAutoSuggestion = nil
        personalAutoBatchUpdating = false
        personalAutoBatchSummary = nil
    }

    /// Observes direct manual Picture tweaks after Auto in this session. Programmatic edits (Auto Adjust, Enhance,
    /// resets, recipes, paste, Automation, Undo, linked looks) and controls outside Personal Auto do not count.
    func personalAutoGradeCommitted(from old: Grade, to new: Grade, asset: URL) {
        guard editIntent == nil, !applyingEditHistory, !switchingMedia,
              recordedStyleAuto == nil, recordedEnhance == nil else { return }
        guard AutoBias.controlsChanged(from: old.picture, to: new.picture) else { return }
        guard let baseline = personalAutoBaselines[asset], baseline.countsForSuggestions else { return }
        if sliderGesture != nil {
            cancelPersonalAutoSuggestionDebounce()
            personalAutoPendingSuggestionAsset = asset
            return
        }
        cancelPersonalAutoSuggestionDebounce()
        personalAutoSuggestionDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.personalAutoSuggestionDebounceTask = nil
            self.recordPersonalAutoObservation(for: asset)
        }
    }

    /// Flushes a dragged slider's post-Auto tweak once the drag ends.
    func personalAutoSliderEditingEnded() {
        guard let asset = personalAutoPendingSuggestionAsset else { return }
        personalAutoPendingSuggestionAsset = nil
        recordPersonalAutoObservation(for: asset)
    }

    /// Removes evidence for any file whose edit was undone and stops its current Auto result from counting
    /// toward suggestions until Auto runs again.
    func personalAutoDidUndo(undone: [URL: PictureAdjustments]) {
        let affected = Set(undone.keys)
        guard !affected.isEmpty else { return }
        for url in affected {
            personalAutoBaselines[url]?.countsForSuggestions = false
        }
        // Undoing Auto itself leaves nothing to measure from. Undoing a later tweak keeps Auto's values.
        // Undoing Normalise Source leaves nothing either.
        for (url, undonePicture) in undone {
            guard let baseline = personalAutoBaselines[url] else { continue }
            if let applied = baseline.applied {
                if !AutoBias.controlsChanged(from: applied, to: undonePicture) { personalAutoStopSuggestions(for: url) }
            } else {
                let current = resolvedGrade(for: url)
                if current.autoMode.resolved(for: url, input: current.input.supported(for: url)) == .off {
                    personalAutoStopSuggestions(for: url)
                }
            }
        }
        if let pending = personalAutoPendingSuggestionAsset, affected.contains(pending) {
            personalAutoPendingSuggestionAsset = nil
        }
        if let selection, affected.contains(selection) { cancelPersonalAutoSuggestionDebounce() }
        if let observed = personalAutoObservationAsset, affected.contains(observed) {
            personalAutoObservationTask?.cancel()
            personalAutoObservationTask = nil
        }
        let fileIDs = Set(affected.map(AutoBiasSuggestionEvidence.fileIdentifier(for:)))
        let currentSelection = selection
        personalAutoSuggestionRequest += 1
        let work = enqueueSuggestionStep(priority: .userInitiated) {
            try? AutoBiasStore.shared.removeObservedFiles(fileIDs)
        }
        Task { @MainActor [weak self] in
            await work.value
            guard let self, self.selection == currentSelection else { return }
            self.refreshPersonalAutoSuggestion()
        }
    }

    /// Stops counting files whose covered Picture sliders were overwritten externally (paste, recipe, Automation,
    /// linked looks, Batch Enhance), so those changes never count as manual post-Auto tweaks.
    func personalAutoExternalGradesApplied(_ changes: [EditHistoryChange]) {
        for change in changes where change.before.autoMode != change.after.autoMode
            || AutoBias.controlsChanged(from: change.before.picture, to: change.after.picture) {
            personalAutoStopSuggestions(for: change.media)
        }
    }

    private func recordPersonalAutoObservation(for asset: URL) {
        guard selection == asset,
              let context = personalAutoContext,
              let baseline = personalAutoBaselines[asset],
              baseline.countsForSuggestions else { return }
        let adjusted = personalAutoIsOn
            ? (grade.autoBias?.applying(to: grade.picture) ?? grade.picture)
            : grade.picture
        guard let offset = try? AutoBias.difference(from: baseline.picture, to: adjusted) else { return }
        let fileID = AutoBiasSuggestionEvidence.fileIdentifier(for: asset)
        let kind = context.kind
        let cachedCamera = cachedPersonalAutoCamera(for: context)
        personalAutoSuggestionRequest += 1
        let request = personalAutoSuggestionRequest
        if personalAutoObservationAsset == asset { personalAutoObservationTask?.cancel() }
        personalAutoObservationAsset = asset
        let work = enqueueSuggestionStep(priority: .utility) { () async -> AutoBiasSuggestion? in
            guard !Task.isCancelled else { return nil }
            let read = await PersonalAutoReader.camera(for: asset, cached: cachedCamera)
            guard !Task.isCancelled, read.stable, let camera = read.camera else { return nil }
            let key = AutoBiasSuggestionKey(camera: camera, kind: kind)
            return try? AutoBiasStore.shared.recordObservation(
                fileID: fileID,
                key: key,
                offset: offset.isEmpty ? nil : offset
            )
        }
        personalAutoObservationTask = Task { @MainActor [weak self] in
            let suggestion = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, !Task.isCancelled,
                  self.personalAutoSuggestionRequest == request,
                  self.selection == asset else { return }
            if let suggestion, self.personalAutoDismissedSuggestionKeys.contains(suggestion.key) {
                self.personalAutoSuggestion = nil
            } else {
                self.personalAutoSuggestion = suggestion
            }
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
        guard !personalAutoDismissedSuggestionKeys.contains(key) else {
            personalAutoSuggestion = nil
            return
        }
        personalAutoSuggestionRequest += 1
        let request = personalAutoSuggestionRequest
        let work = enqueueSuggestionStep(priority: .utility) { () async -> AutoBiasSuggestion? in
            try? AutoBiasStore.shared.suggestion(for: key)
        }
        Task { @MainActor [weak self] in
            let suggestion = await work.value
            guard let self, self.personalAutoSuggestionRequest == request, self.selection == asset else { return }
            if let suggestion, self.personalAutoDismissedSuggestionKeys.contains(suggestion.key) {
                self.personalAutoSuggestion = nil
            } else {
                self.personalAutoSuggestion = suggestion
            }
        }
    }

    /// Accepts the active Stage 2 suggestion, saving the averaged offset for that camera and kind.
    /// Existing edits on files are left untouched.
    func acceptPersonalAutoSuggestion() {
        guard let suggestion = personalAutoSuggestion else { return }
        personalAutoSuggestion = nil
        personalAutoSuggestionRequest += 1
        let title = PersonalAutoText.key(suggestion.key.autoBiasKey)
        let summary = PersonalAutoText.summary(suggestion.offset)
        let work = enqueueSuggestionStep(priority: .userInitiated) { () async -> String? in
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
        }
        Task { @MainActor [weak self] in
            let failure = await work.value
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
        }
    }

    /// Permanently dismisses the active Stage 2 suggestion for its camera and kind.
    func dismissPersonalAutoSuggestion() {
        guard let suggestion = personalAutoSuggestion else { return }
        personalAutoSuggestion = nil
        let key = suggestion.key
        personalAutoDismissedSuggestionKeys.insert(key)
        personalAutoSuggestionRequest += 1
        let work = enqueueSuggestionStep(priority: .userInitiated) { () async -> String? in
            do {
                try AutoBiasStore.shared.dismissSuggestion(for: key)
                return nil
            } catch {
                return FailureText(
                    doing: "remember that you dismissed the suggestion",
                    unaffected: "Your files are unchanged.",
                    error: error
                ).text
            }
        }
        Task { @MainActor [weak self] in
            guard let failure = await work.value, let self else { return }
            self.personalAutoNotice = failure
            self.status = failure
            luttyAnnounce(failure)
        }
    }
}
