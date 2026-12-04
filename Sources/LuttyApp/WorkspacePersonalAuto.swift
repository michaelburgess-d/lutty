import Foundation
import LuttyCore

/// The Picture values a Personal Auto nudge is measured from.
struct PersonalAutoBaseline: Equatable {
    let picture: PictureAdjustments
    /// True when this session turned Auto on for the item. False when Auto was already on when the item was
    /// shown, or the user restarted the measurement: earlier settings from before Auto are then unknown.
    let fromEnabling: Bool
}

/// The selected item's resolved preference. It drives the Styles controls only, never rendering.
struct PersonalAutoPreference: Equatable {
    let source: URL
    let input: InputProfile
    let kind: AutoBiasKey.Kind
    /// The saved setting that applies, if any.
    let key: AutoBiasKey?
    /// The offset an item would copy, with strength applied.
    let offset: AutoBias?
}

/// What Make This My Auto would save, captured when the sheet opened.
struct PersonalAutoReview: Identifiable {
    let id = UUID()
    let source: URL
    let input: InputProfile
    let kind: AutoBiasKey.Kind
    let baseline: PersonalAutoBaseline
    /// The item's sliders and stored offset when the sheet opened; Save applies only if they are unchanged.
    let picture: PictureAdjustments
    let itemBias: AutoBias?
    /// The full offset from plain Auto: the baseline to the current look, including any stored offset.
    let offset: AutoBias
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
        let profile = key.profile?.title ?? (key.kind == nil ? "All media" : "All inputs")
        return key.kind == nil ? profile : profile + " · " + kind(key.kind)
    }
}

extension Workspace {
    private var personalAutoContext: (source: URL, input: InputProfile, kind: AutoBiasKey.Kind)? {
        guard let selection else { return nil }
        return (selection, grade.input.supported(for: selection), AutoBiasKey.Kind(source: selection))
    }

    /// Whether Source Auto is on for the selected item, so a stored offset takes effect.
    var personalAutoIsOn: Bool {
        guard let context = personalAutoContext else { return false }
        return grade.autoMode.resolved(for: context.source, input: context.input) != .off
    }

    var personalAutoBaseline: PersonalAutoBaseline? { selection.flatMap { personalAutoBaselines[$0] } }

    /// The current preference when it differs from the item's stored copy and Auto is on.
    var personalAutoUpdateAvailable: Bool {
        guard personalAutoIsOn, let context = personalAutoContext, let preference = personalAutoPreference,
              preference.source == context.source, preference.input == context.input,
              let offset = preference.offset else { return false }
        return offset != grade.autoBias
    }

    /// The Source Auto picker. Turning Auto on for an item that had it off records the Picture sliders as the
    /// baseline for Make This My Auto. When the item has no stored offset, it also copies the current My Auto,
    /// in the same edit as the mode change. Every other change sets the mode exactly as the picker did before.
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
        Task { [weak self] in
            let result = await Self.readPersonalAuto(input: context.input, kind: context.kind)
            // Drop the read if the selection, input or Auto choice changed, or another request followed.
            guard let self, self.personalAutoRequest == request, self.selection == context.source,
                  self.grade.input.supported(for: context.source) == context.input,
                  self.grade.autoMode == startMode, self.grade.autoBias == nil else { return }
            var next = self.grade
            next.autoMode = mode
            if case .success(let resolved) = result { next.autoBias = resolved?.offset }
            // The sliders as they are just before Auto applies, which is what the user nudges from.
            self.personalAutoBaselines[context.source] = PersonalAutoBaseline(picture: next.picture, fromEnabling: true)
            self.grade = next
            self.applyPersonalAutoPreference(result, context: context)
        }
    }

    /// Called when the Source Auto controls are shown, and when the item, its input or Auto changes while they
    /// are. An item whose Auto is already on, inherited or loaded, is measured from its Picture values now:
    /// Lutty does not know what they were before Auto.
    func presentPersonalAuto() {
        guard let context = personalAutoContext else {
            personalAutoPreference = nil
            return
        }
        if personalAutoIsOn, personalAutoBaselines[context.source] == nil {
            personalAutoBaselines[context.source] = PersonalAutoBaseline(picture: grade.picture, fromEnabling: false)
        }
        if personalAutoPreference.map({ $0.source != context.source || $0.input != context.input }) ?? false {
            personalAutoPreference = nil
        }
        refreshPersonalAutoPreference()
    }

    /// Restarts the measurement from the current Picture values, for an item whose earlier baseline is wrong.
    func restartPersonalAutoBaseline() {
        guard let context = personalAutoContext, personalAutoIsOn else { return }
        personalAutoBaselines[context.source] = PersonalAutoBaseline(picture: grade.picture, fromEnabling: false)
        personalAutoNotice = "Make This My Auto now measures changes from the current Picture values."
    }

    func refreshPersonalAutoPreference() {
        guard let context = personalAutoContext else { return }
        personalAutoPreferenceRequest += 1
        let request = personalAutoPreferenceRequest
        Task { [weak self] in
            let result = await Self.readPersonalAuto(input: context.input, kind: context.kind)
            guard let self, self.personalAutoPreferenceRequest == request else { return }
            self.applyPersonalAutoPreference(result, context: context)
        }
    }

    private func applyPersonalAutoPreference(_ result: Result<(key: AutoBiasKey, offset: AutoBias?)?, Error>,
                                             context: (source: URL, input: InputProfile, kind: AutoBiasKey.Kind)) {
        guard selection == context.source, grade.input.supported(for: context.source) == context.input else { return }
        switch result {
        case .success(let resolved):
            personalAutoPreference = PersonalAutoPreference(source: context.source, input: context.input,
                                                            kind: context.kind, key: resolved?.key,
                                                            offset: resolved?.offset)
        case .failure(let error):
            personalAutoPreference = nil
            personalAutoNotice = "My Auto could not be read, so it was not used: " + error.localizedDescription
        }
    }

    /// Opens the Make This My Auto review for the nudge since the baseline.
    func reviewPersonalAuto() {
        guard let context = personalAutoContext, personalAutoIsOn else {
            personalAutoNotice = "Turn on Source Auto, then adjust Picture, to make it your Auto."
            return
        }
        guard let baseline = personalAutoBaselines[context.source] else {
            presentPersonalAuto()
            personalAutoNotice = "Adjust Picture, then choose Make This My Auto."
            return
        }
        // The look the user sees is Auto plus the stored offset plus the sliders. The saved offset is that look's
        // difference from the baseline, so it replaces any stored offset rather than stacking on it.
        let adjusted = grade.autoBias?.applying(to: grade.picture) ?? grade.picture
        let offset: AutoBias
        do {
            offset = try AutoBias.difference(from: baseline.picture, to: adjusted)
        } catch {
            personalAutoNotice = error.localizedDescription
            return
        }
        guard !offset.isEmpty else {
            personalAutoNotice = "Adjust a Picture control after Auto, then choose Make This My Auto."
            return
        }
        personalAutoNotice = nil
        personalAutoReview = PersonalAutoReview(source: context.source, input: context.input, kind: context.kind,
                                                baseline: baseline, picture: grade.picture,
                                                itemBias: grade.autoBias, offset: offset)
    }

    /// Saves the reviewed offset for the item's input profile and kind, and optionally as the fallback for every
    /// input of that kind. With `applyHere`, the item then stores the saved copy and its taught sliders return to
    /// the baseline in one edit, so the picture does not change and unrelated Picture edits stay.
    func savePersonalAuto(_ review: PersonalAutoReview, includeFallback: Bool, applyHere: Bool) {
        personalAutoReview = nil
        personalAutoRequest += 1
        let request = personalAutoRequest
        var keys = [AutoBiasKey(profile: review.input, kind: review.kind)]
        if includeFallback { keys.append(AutoBiasKey(kind: review.kind)) }
        let entries = keys.map { AutoBiasStore.Entry(key: $0, offset: review.offset) }
        let title = PersonalAutoText.key(keys[0])
        Task { [weak self] in
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try AutoBiasStore.shared.set(entries)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            guard let self else { return }
            if let failure {
                self.personalAutoNotice = "My Auto could not be saved. " + failure
                self.refreshPersonalAutoPreference()
                return
            }
            self.personalAutoNotice = "Saved My Auto for \(title)."
                + (includeFallback ? " Also used for other \(PersonalAutoText.kind(review.kind, plural: true))." : "")
            self.refreshPersonalAutoPreference()
            guard applyHere else { return }
            guard self.personalAutoRequest == request, self.selection == review.source, self.personalAutoIsOn,
                  self.grade.input.supported(for: review.source) == review.input,
                  self.grade.picture == review.picture, self.grade.autoBias == review.itemBias else {
                self.personalAutoNotice = "Saved My Auto for \(title). This item changed while saving, so its "
                    + "edit was left as it was."
                return
            }
            var next = self.grade
            next.picture = Self.carryingNudge(out: next.picture, baseline: review.baseline.picture)
            next.autoBias = review.offset
            self.edit("Make This My Auto", scope: .styles, grade: next)
        }
    }

    /// Switches the stored offset off for the selected item, as one undoable edit.
    func clearItemPersonalAuto() {
        guard grade.autoBias != nil else { return }
        personalAutoRequest += 1
        var next = grade
        next.autoBias = nil
        edit("Turn Off My Auto for This Item", scope: .styles, grade: next)
    }

    /// Copies the current My Auto to the selected item, as one undoable edit. The preference is read again so
    /// a change made in Settings or the CLI since the controls appeared is the one copied.
    func updateItemPersonalAuto() {
        guard let context = personalAutoContext, personalAutoIsOn else { return }
        personalAutoRequest += 1
        let request = personalAutoRequest
        let startBias = grade.autoBias
        Task { [weak self] in
            let result = await Self.readPersonalAuto(input: context.input, kind: context.kind)
            guard let self, self.personalAutoRequest == request, self.selection == context.source,
                  self.grade.input.supported(for: context.source) == context.input, self.personalAutoIsOn,
                  self.grade.autoBias == startBias else { return }
            self.applyPersonalAutoPreference(result, context: context)
            guard case .success(let resolved) = result, let offset = resolved?.offset else {
                if case .success = result { self.personalAutoNotice = "There is no My Auto for this media now." }
                return
            }
            guard offset != startBias else { return }
            var next = self.grade
            next.autoBias = offset
            self.edit("Update to Current My Auto", scope: .styles, grade: next)
        }
    }

    /// The saved setting that applies to an input and kind, read off the main thread.
    private static func readPersonalAuto(input: InputProfile, kind: AutoBiasKey.Kind) async
        -> Result<(key: AutoBiasKey, offset: AutoBias?)?, Error> {
        await Task.detached(priority: .userInitiated) { () -> Result<(key: AutoBiasKey, offset: AutoBias?)?, Error> in
            Result {
                let entries = try AutoBiasStore.shared.entries()
                guard let entry = AutoBiasStore.resolve(entries, profile: input, kind: kind) else { return nil }
                let offset = try entry.resolvedOffset()
                return (key: entry.key, offset: offset)
            }
        }.value
    }

    /// Returns every taught control to its baseline value. With the full offset stored on the item, Auto then
    /// renders exactly what the user saw, and Picture fields Personal Auto does not carry are untouched.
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
