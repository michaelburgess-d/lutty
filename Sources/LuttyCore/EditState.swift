import Foundation

/// The one definition of "edited" and of what each section's reset restores.
///
/// Edited marks, Revert Edits, section resets and the edit summary all read these rules, so a file can't be
/// marked as edited while its reset is disabled, or the other way round.
public enum EditState {
    /// The input settings a file starts with before anyone touches it: its camera tag or folder's input, and the
    /// folder's Normalise Source choice.
    public struct SourceDefault: Equatable, Sendable {
        public var input: InputProfile
        public var rendering: LogRendering
        public var autoMode: AutoMode
        /// The file itself. Folder Default means something different for RAW and log files than for the rest.
        public var source: URL?

        public init(
            input: InputProfile = .display,
            rendering: LogRendering = .standard,
            autoMode: AutoMode = .folderDefault,
            source: URL? = nil
        ) {
            self.input = input
            self.rendering = rendering
            self.autoMode = autoMode
            self.source = source
        }

        /// Reads the defaults from the grade a file has before any edit.
        public init(untouched grade: Grade, source: URL?) {
            self.init(input: grade.input, rendering: grade.rendering, autoMode: grade.autoMode, source: source)
        }

        /// True when `mode` changes nothing compared with this default. An ordinary photo or clip treats Folder
        /// Default as Off, so an explicit Off, as older versions of Revert Edits wrote, is not a change there.
        public func matches(_ mode: AutoMode, input: InputProfile) -> Bool {
            if mode == autoMode { return true }
            guard let source else { return false }
            return mode.resolved(for: source, input: input) == autoMode.resolved(for: source, input: input)
        }
    }

    // MARK: - Input Profile

    /// True when the input, base contrast, technical style or Normalise Source differ from the file's default.
    /// An automatic correction the default itself measured is not an edit.
    public static func hasSourceEdits(_ grade: Grade, default untouched: SourceDefault) -> Bool {
        grade.input != untouched.input
            || grade.rendering != untouched.rendering
            || grade.technicalLook != nil
            || grade.unresolvedTechnicalStyle != nil
            || !untouched.matches(grade.autoMode, input: grade.input)
    }

    /// Puts the input settings back to the file's default and leaves every other edit alone.
    public static func resettingSource(_ grade: Grade, to untouched: SourceDefault) -> Grade {
        var next = grade
        next.input = untouched.input
        next.rendering = untouched.rendering
        next.technicalLook = nil
        next.unresolvedTechnicalStyle = nil
        next.autoMode = untouched.autoMode
        // Measured again for the restored input. Keeping the old result would leave the previous correction on.
        next.autoAdjustment = nil
        return next
    }

    // MARK: - Adjustments

    /// True when the Adjustments section has edits: whole-picture values, a shot match, or values for one shot.
    /// Depth effects and Motion & Noise have sections of their own, and Normalise belongs to Input Profile.
    public static func hasAdjustmentsEdits(_ grade: Grade) -> Bool {
        bypassingAdjustments(grade).picture != grade.picture
            || grade.shotMatch != nil
            || !grade.shotGrades.isEmpty
    }

    /// The same edit without the Adjustments section, for its Before/After.
    public static func bypassingAdjustments(_ grade: Grade) -> Grade {
        var next = grade
        next.picture = PictureAdjustments()
        next.picture.depth = grade.picture.depth
        next.picture.motionBlur = grade.picture.motionBlur
        next.picture.temporalNoiseReduction = grade.picture.temporalNoiseReduction
        next.shotMatch = nil
        next.shotGrades.resetAll()
        return next
    }

    // MARK: - Crop & Framing


    /// True when the picture is cropped, turned, mirrored or straightened. Perspective and lens corrections belong
    /// to their own section, and guides over the preview are not edits.
    public static func hasCropOrFramingEdits(_ grade: Grade) -> Bool {
        let geometry = grade.geometry.normalized
        return grade.crop != .original
            || grade.customCropRatio != nil
            || grade.cropRectangle != nil
            || geometry.quarterTurns != 0
            || geometry.flipHorizontal
            || geometry.flipVertical
            || geometry.straighten != 0
    }

    /// Removes the crop, turns, mirroring and straightening. Saved crops and the Perspective & Lens values stay.
    public static func resettingCropAndFraming(_ grade: Grade) -> Grade {
        var next = grade
        next.crop = .original
        next.customCropRatio = nil
        next.cropRectangle = nil
        // Undo the mirroring and turns through the geometry's own operations. They carry the perspective values
        // with them, so a correction made on the turned picture still corrects the same edges.
        var geometry = next.geometry.normalized
        if geometry.flipHorizontal { geometry.flip(horizontal: true) }
        if geometry.flipVertical { geometry.flip(horizontal: false) }
        while geometry.quarterTurns != 0 { geometry.turn(clockwise: false) }
        geometry.straighten = 0
        next.geometry = geometry.normalized
        return next
    }

    // MARK: - Whole file

    /// True when anything a person did to the file changes its picture, sound, text or timing.
    public static func isEdited(_ grade: Grade, default untouched: SourceDefault) -> Bool {
        hasContentEdits(grade) || hasSourceEdits(grade, default: untouched)
    }

    /// `isEdited` without the input settings, for callers that look up the file's default only when they need it.
    public static func hasContentEdits(_ grade: Grade) -> Bool {
        grade.look != nil
            || grade.unresolvedCreativeStyle != nil
            || grade.shotMatch != nil
            || grade.styleLayers.contains(where: { $0.enabled && $0.hasActiveContent })
            || grade.crop != .original
            || grade.cropRectangle != nil
            || grade.customCropRatio != nil
            || !grade.cropVariants.isEmpty
            || !grade.geometry.isIdentity
            || grade.stabilisation.enabled
            || grade.picture != PictureAdjustments()
            || !grade.shotGrades.isEmpty
            || !grade.retouch.isEmpty
            || !grade.retouchOperations.isEmpty
            || !grade.clipMotion.isNeutral
            || grade.videoFX.contains(where: \.enabled)
            || !grade.textOverlays.isEmpty
            || grade.timeline.hasEdits || !grade.timeline.covers.isEmpty
            || !grade.audio.isNeutral
            || !grade.pictureReplacements.isEmpty
            || grade.reelCover != nil
    }
}
