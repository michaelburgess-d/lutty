import Foundation
import LuttyCore

extension Notification.Name {
    static let luttyAutoBiasStoreDidChange = Notification.Name("LuttyAutoBiasStoreDidChange")
}

/// The Adjustments values a remembered-tweaks nudge is measured from.
struct PersonalAutoBaseline: Equatable {
    let picture: PictureAdjustments
    /// True when this session turned Normalise Source on for the file. False when it was already on when the
    /// file was shown, or the user restarted the measurement: earlier settings from before it are then unknown.
    let fromEnabling: Bool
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

    /// The current preference when it differs from the item's stored copy and Auto is on.
    var personalAutoUpdateAvailable: Bool {
        guard personalAutoIsOn, let context = personalAutoContext, let preference = personalAutoPreference,
              preference.matches(context),
              let offset = preference.offset else { return false }
        return offset != grade.autoBias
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
            return
        }
        if personalAutoIsOn, personalAutoBaselines[context.source] == nil {
            personalAutoBaselines[context.source] = PersonalAutoBaseline(picture: grade.picture, fromEnabling: false)
        }
        if personalAutoPreference.map({ !$0.matches(context) }) ?? false {
            personalAutoPreference = nil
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
        case .failure(let error):
            personalAutoPreference = nil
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

    /// Switches the stored offset off for the selected file, as one undoable edit.
    func clearItemPersonalAuto() {
        guard grade.autoBias != nil else { return }
        personalAutoRequest += 1
        var next = grade
        next.autoBias = nil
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
            self.applyPersonalAutoLookup(lookup, context: context)
            guard case .success(let resolved) = lookup.resolved, let offset = resolved?.offset else {
                if case .success = lookup.resolved { self.personalAutoNotice = "There are no remembered tweaks for this file now." }
                return
            }
            guard offset != startBias else { return }
            var next = self.grade
            next.autoBias = offset
            self.edit("Update Remembered Tweaks", scope: .styles, grade: next)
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
