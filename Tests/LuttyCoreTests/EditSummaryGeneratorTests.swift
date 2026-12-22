import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditSummaryGeneratorTests {
    // MARK: - Default edit sections stay blank / nil

    @Test func defaultEditSectionsReturnNilAndEmptyEditsLine() {
        let input = EditSummaryInput()

        for section in EditSummarySection.allCases {
            #expect(EditSummaryGenerator.sectionSummary(for: section, in: input) == nil, "section \(section)")
            #expect(EditSummaryGenerator.formattedSectionSummary(for: section, in: input) == nil, "formatted \(section)")
        }

        #expect(EditSummaryGenerator.activeSectionSummaries(in: input).isEmpty)
        #expect(EditSummaryGenerator.editedScopes(for: input).isEmpty)
        #expect(!EditSummaryGenerator.isEdited(input))

        let line = EditSummaryGenerator.editsLine(for: input)
        #expect(line.isEmpty)
        #expect(line.segments.isEmpty)
        #expect(line.visibleSegments.isEmpty)
        #expect(line.overflowCount == 0)
        #expect(line.text.isEmpty)
        #expect(line.fullText.isEmpty)
    }

    @Test func neutralNoOpValuesStayBlank() {
        var grade = Grade()
        grade.look = Cube(stock: .natural)
        grade.audio.normalizeLoudness = false
        grade.audio.loudnessTarget = .social // ignored while normalizeLoudness is false
        grade.cropRectangle = CropGeometry.full
        grade.stabilisation.enabled = false
        grade.stabilisation.strength = 0.8
        grade.styleLayers = [StyleLayerDecision(name: "Hidden", styleKey: "stock:warm", enabled: false)]

        var moments = ClipMoments()
        if let dismissed = try? Moment(
            sourceTime: CMTime(seconds: 1, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 0.5, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 2, preferredTimescale: 600),
            origin: .auto,
            score: 0.8,
            reasons: [.motion],
            state: .dismissed
        ) {
            try? moments.upsert(dismissed)
        }

        let input = EditSummaryInput(grade: grade, moments: moments, sourceSize: CGSize(width: 1280, height: 720))
        #expect(EditSummaryGenerator.activeSectionSummaries(in: input).isEmpty)
        #expect(!EditSummaryGenerator.isEdited(input))
    }

    // MARK: - Exact collapsed-header strings for modified edit sections

    @Test func cropAndFramingFormatsRatioAndDimensions() {
        var grade = Grade()
        grade.crop = .vertical

        let withSize = EditSummaryInput(grade: grade, sourceSize: CGSize(width: 1280, height: 720))
        #expect(EditSummaryGenerator.sectionSummary(for: .cropAndFraming, in: withSize) == "9:16 · 405 × 720")

        let withoutSize = EditSummaryInput(grade: grade)
        #expect(EditSummaryGenerator.sectionSummary(for: .cropAndFraming, in: withoutSize) == "9:16")
    }

    @Test func retouchFormatsSpotCounts() throws {
        var grade = Grade()
        for i in 0..<4 {
            let spot = try RetouchSpot(
                center: CGPoint(x: 0.2 + Double(i) * 0.1, y: 0.5),
                radius: 0.02,
                sourceOffset: CGPoint(x: 0.05, y: 0.0)
            )
            grade.retouch.append(spot)
        }

        let fourSpots = EditSummaryInput(grade: grade)
        #expect(EditSummaryGenerator.sectionSummary(for: .retouch, in: fourSpots) == "4 spots")

        grade.retouch = Array(grade.retouch.prefix(1))
        let oneSpot = EditSummaryInput(grade: grade)
        #expect(EditSummaryGenerator.sectionSummary(for: .retouch, in: oneSpot) == "1 spot")
    }

    @Test func textLayersFormatsCountAndEditsSegment() {
        var singleGrade = Grade()
        singleGrade.textOverlays = [TextOverlay(kind: .title)]
        #expect(EditSummaryGenerator.sectionSummary(for: .textLayers, in: EditSummaryInput(grade: singleGrade)) == "1 layer")

        var grade = Grade()
        grade.textOverlays = [TextOverlay(kind: .title), TextOverlay(kind: .watermark)]

        let input = EditSummaryInput(grade: grade)
        #expect(EditSummaryGenerator.sectionSummary(for: .textLayers, in: input) == "2 layers")

        let line = EditSummaryGenerator.editsLine(for: input)
        #expect(line.segments.count == 1)
        #expect(line.segments[0].title == "2 text")
        #expect(line.segments[0].sectionID == "text.layers")
        #expect(line.segments[0].scope == .text)
    }

    @Test func audioSectionsProduceExactEnGBStrings() {
        var grade = Grade()
        grade.audio.normalizeLoudness = true
        grade.audio.loudnessTarget = .social
        AudioEQPreset.voice.apply(to: &grade.audio, channel: .both)
        grade.audio.voiceMode = .isolate
        grade.audio.noiseReduction = 0.4

        let exactPresetInput = EditSummaryInput(grade: grade, selectedEQPreset: .voice)
        #expect(EditSummaryGenerator.sectionSummary(for: .loudness, in: exactPresetInput) == "Normalised · Social −14 LUFS")
        #expect(EditSummaryGenerator.sectionSummary(for: .equaliser, in: exactPresetInput) == "Speech Boost")
        #expect(EditSummaryGenerator.sectionSummary(for: .audioCleanup, in: exactPresetInput) == "Isolate Voice · Denoise 40%")
        #expect(EditSummaryGenerator.sectionSummary(for: .audioTrack, in: exactPresetInput) == nil)

        // Modifying a band after selecting a preset yields "<Preset> · Modified" via audio.eqPresetID provenance
        grade.audio.bassDB += 5
        let modifiedPresetInput = EditSummaryInput(grade: grade)
        #expect(EditSummaryGenerator.sectionSummary(for: .equaliser, in: modifiedPresetInput) == "Speech Boost · Modified")

        // Automatic loudness target uses en-GB "Normalised" (and "Trim" when gain is also set)
        var autoLoudnessGrade = Grade()
        autoLoudnessGrade.audio.normalizeLoudness = true
        autoLoudnessGrade.audio.loudnessTarget = nil
        #expect(
            EditSummaryGenerator.sectionSummary(for: .loudness, in: EditSummaryInput(grade: autoLoudnessGrade))
                == "Normalised"
        )
        autoLoudnessGrade.audio.gainDB = 1.5
        #expect(
            EditSummaryGenerator.sectionSummary(for: .loudness, in: EditSummaryInput(grade: autoLoudnessGrade))
                == "Normalised · Trim +1.5 dB"
        )

        // Standalone gain without normalisation reads "Gain … dB"
        var gainOnlyGrade = Grade()
        gainOnlyGrade.audio.gainDB = 2.0
        #expect(
            EditSummaryGenerator.sectionSummary(for: .loudness, in: EditSummaryInput(grade: gainOnlyGrade))
                == "Gain +2.0 dB"
        )

        // Track muted / removed
        var mutedGrade = Grade()
        mutedGrade.audio.muted = true
        #expect(EditSummaryGenerator.sectionSummary(for: .audioTrack, in: EditSummaryInput(grade: mutedGrade)) == "Muted")
    }

    @Test func stylesAndAdjustmentsProduceExactEnGBStrings() {
        var grade = Grade()
        grade.styleLayers = [
            StyleLayerDecision(name: "Teal & Amber", styleKey: "stock:teal-amber", mask: .whole),
            StyleLayerDecision.adjustmentBrush(name: "Warm Brush"),
            StyleLayerDecision.adjustmentBrush(name: "Cool Brush"),
        ]
        grade.picture.exposure = 0.5
        grade.picture.contrast = 0.2
        grade.autoMode = .color

        let input = EditSummaryInput(grade: grade)
        #expect(EditSummaryGenerator.sectionSummary(for: .styleLibrary, in: input) == "Teal & Amber")
        #expect(EditSummaryGenerator.sectionSummary(for: .styleLayers, in: input) == "Teal & Amber · 2 brushes")
        #expect(EditSummaryGenerator.sectionSummary(for: .adjustments, in: input) == "+0.5 EV · Contrast +20")
        #expect(EditSummaryGenerator.sectionSummary(for: .sourceAndRecipes, in: input) == "Colour Only")

        // Normalise Source en-GB titles
        #expect(EditSummaryGenerator.normaliseSourceTitle(for: .folderDefault) == "Folder Default")
        #expect(EditSummaryGenerator.normaliseSourceTitle(for: .auto) == "Exposure & White Balance")
        #expect(EditSummaryGenerator.normaliseSourceTitle(for: .color) == "Colour Only")
        #expect(EditSummaryGenerator.normaliseSourceTitle(for: .tone) == "Tone Only")
        #expect(EditSummaryGenerator.normaliseSourceTitle(for: .off) == "Off")
    }

    @Test func pictureGeometryDepthAndStabilisationSummaries() {
        var grade = Grade()
        grade.geometry.quarterTurns = 1
        grade.geometry.flipHorizontal = true
        grade.geometry.straighten = 2.5
        grade.picture.depth = DepthAdjustments(
            blur: LensBlurSettings(amount: 0.6),
            haze: AtmosphericHazeSettings(amount: 0.35)
        )
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.5)

        let input = EditSummaryInput(grade: grade)
        // Turns, mirroring and straightening belong to the section that holds their controls and reset.
        #expect(EditSummaryGenerator.sectionSummary(for: .cropAndFraming, in: input) == "90° · Flipped H · +2.5°")
        #expect(EditSummaryGenerator.sectionSummary(for: .perspectiveAndLens, in: input) == nil)
        #expect(EditSummaryGenerator.sectionSummary(for: .depthEffects, in: input) == "Blur 60% · Haze 35%")
        #expect(EditSummaryGenerator.sectionSummary(for: .stabilisation, in: input) == "Smooth · 50%")
    }

    @Test func timelineCutsFreezeSpeedAndMomentsSummaries() throws {
        var grade = Grade()
        let duration = 10.0
        let durationTime = CMTime(seconds: duration, preferredTimescale: 600)
        _ = grade.timeline.split(at: 4.0, sourceDuration: duration)
        _ = grade.timeline.insertFreezeFrame(
            at: CMTime(seconds: 4.0, preferredTimescale: 600),
            duration: CMTime(seconds: 2.0, preferredTimescale: 600),
            sourceDuration: durationTime
        )

        var moments = ClipMoments()
        let kept = try Moment(
            sourceTime: CMTime(seconds: 3.0, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 2.0, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 5.0, preferredTimescale: 600),
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept
        )
        try moments.upsert(kept)

        let withDuration = EditSummaryInput(grade: grade, moments: moments, sourceDuration: duration)
        #expect(EditSummaryGenerator.sectionSummary(for: .timeline, in: withDuration) == "Cuts + freeze")
        #expect(EditSummaryGenerator.sectionSummary(for: .moments, in: withDuration) == "1 moment")

        let withoutDuration = EditSummaryInput(grade: grade, moments: moments, sourceDuration: nil)
        #expect(EditSummaryGenerator.sectionSummary(for: .timeline, in: withoutDuration) == "Cuts + retime")

        // Speed change on a clip segment
        var speedGrade = Grade()
        let firstID = try #require(speedGrade.timeline.segments(sourceDuration: duration).first?.id)
        let rate = try #require(RationalRate(numerator: 2, denominator: 1))
        let didSetSpeed = speedGrade.timeline.setSpeed(segmentID: firstID, rate: rate, sourceDuration: durationTime)
        #expect(didSetSpeed)
        #expect(
            EditSummaryGenerator.sectionSummary(
                for: .timeline,
                in: EditSummaryInput(grade: speedGrade, sourceDuration: duration)
            ) == "Speed"
        )
    }

    @Test func timelineTrimmedAndRetimedWithoutSourceDurationReadsCutsPlusRetime() throws {
        var grade = Grade()
        let duration = 10.0
        let durationTime = CMTime(seconds: duration, preferredTimescale: 600)

        let splitID = grade.timeline.split(at: 4.0, sourceDuration: duration)
        #expect(splitID != nil)

        let clipSegments = grade.timeline.segments(sourceDuration: duration)
        let keptID = try #require(clipSegments.first?.id)
        let trimmedID = try #require(clipSegments.dropFirst().first?.id)

        // Trim the tail away, leaving one kept section, then retime what remains.
        let didTrim = grade.timeline.delete(segmentID: trimmedID, sourceDuration: duration)
        let rate = try #require(RationalRate(numerator: 2, denominator: 1))
        let didRetime = grade.timeline.setSpeed(segmentID: keptID, rate: rate, sourceDuration: durationTime)
        #expect(didTrim)
        #expect(didRetime)

        // With no source duration the single kept span must still report its cut, not only its retime.
        let withoutDuration = EditSummaryInput(grade: grade, sourceDuration: nil)
        #expect(EditSummaryGenerator.sectionSummary(for: .timeline, in: withoutDuration) == "Cuts + retime")

        let line = EditSummaryGenerator.editsLine(for: withoutDuration)
        #expect(line.segments.map(\.title) == ["Cuts + retime"])
        #expect(line.segments.map(\.sectionID) == ["timeline"])
    }

    // MARK: - Edits-line segments, section IDs, and complex edited state

    @Test func complexEditedVideoProducesMatchingSegmentsAndScopes() throws {
        var grade = Grade()
        grade.styleLayers = [
            StyleLayerDecision(name: "Teal & Amber", styleKey: "stock:teal-amber", mask: .whole),
            StyleLayerDecision(name: "Warm Glow", styleKey: "stock:warm", mask: .whole),
            StyleLayerDecision.adjustmentBrush(name: "Subject Pop"),
        ]
        grade.crop = .vertical
        grade.textOverlays = [TextOverlay(kind: .title), TextOverlay(kind: .text)]
        let duration = 8.0
        let durationTime = CMTime(seconds: duration, preferredTimescale: 600)
        _ = grade.timeline.split(at: 3.0, sourceDuration: duration)
        _ = grade.timeline.insertFreezeFrame(
            at: CMTime(seconds: 3.0, preferredTimescale: 600),
            duration: CMTime(seconds: 2.0, preferredTimescale: 600),
            sourceDuration: durationTime
        )

        var moments = ClipMoments()
        try moments.upsert(
            Moment(
                sourceTime: CMTime(seconds: 2.0, preferredTimescale: 600),
                sourceStart: CMTime(seconds: 1.0, preferredTimescale: 600),
                sourceEnd: CMTime(seconds: 3.0, preferredTimescale: 600),
                origin: .auto,
                score: 0.9,
                reasons: [.speech],
                state: .kept
            )
        )

        let input = EditSummaryInput(
            grade: grade,
            moments: moments,
            sourceSize: CGSize(width: 1280, height: 720),
            sourceDuration: duration
        )
        let line = EditSummaryGenerator.editsLine(for: input)

        #expect(line.segments.map(\.title) == ["3 style layers", "Crop 9:16", "2 text", "Cuts + freeze", "1 moment"])
        #expect(line.segments.map(\.sectionID) == ["styles.layers", "picture.crop", "text.layers", "timeline", "media.moments"])
        #expect(line.fullText == "3 style layers · Crop 9:16 · 2 text · Cuts + freeze · 1 moment")
        #expect(line.text.count <= EditSummaryGenerator.defaultMaxLength)
        #expect(line.overflowCount > 0)
        #expect(line.text.hasSuffix("+\(line.overflowCount)"))
        #expect(line.editedScopes == [.styles, .picture, .text, .timeline])
        #expect(EditSummaryGenerator.editedScopes(for: input) == [.styles, .picture, .text, .timeline])
    }

    // MARK: - Configuration sections always return a non-empty value

    @Test func configurationSectionsAlwaysShowCurrentValue() {
        #expect(EditSummaryGenerator.configurationSummary(for: .selection(selected: 3, total: 6)) == "3 of 6")
        #expect(EditSummaryGenerator.configurationSummary(for: .selection(selected: 0, total: 6)) == "0 of 6")
        #expect(EditSummaryGenerator.configurationSummary(for: .selection(selected: 0, total: 0)) == "0")

        #expect(EditSummaryGenerator.configurationSummary(for: .library(shown: 6, total: 6, isFiltered: false)) == "6 files")
        #expect(EditSummaryGenerator.configurationSummary(for: .library(shown: 12, total: 240, isFiltered: true)) == "12 of 240 shown")
        #expect(EditSummaryGenerator.configurationSummary(for: .library(shown: 0, total: 0, isFiltered: false)) == "Empty")

        #expect(EditSummaryGenerator.configurationSummary(for: .searchAndFilter(activeFilterLabels: [], shown: 6, total: 6)) == "All files")
        #expect(
            EditSummaryGenerator.configurationSummary(
                for: .searchAndFilter(activeFilterLabels: ["Picked"], shown: 12, total: 240)
            ) == "Picked · 12 of 240"
        )

        #expect(EditSummaryGenerator.configurationSummary(for: .exportPreset(title: "Instagram Feed 4:5")) == "Instagram Feed 4:5")
        #expect(
            EditSummaryGenerator.configurationSummary(
                for: .exportSettings(scopeLabel: FileScopeLabel.currentFile, framingLabel: "Fill Frame (crop)")
            ) == "Current file · Fill Frame (crop)"
        )
        #expect(EditSummaryGenerator.configurationSummary(for: .recordSources(activeSourceNames: ["FaceTime Camera", "Mic"])) == "FaceTime Camera · Mic")
        #expect(EditSummaryGenerator.configurationSummary(for: .recordSources(activeSourceNames: [])) == "No sources")
        #expect(EditSummaryGenerator.configurationSummary(for: .unifyTemplate(title: "Travel Reel")) == "Travel Reel")
        #expect(EditSummaryGenerator.configurationSummary(for: .unifyFormat(aspectLabel: "9:16", dimensionsLabel: "1080 × 1920")) == "9:16 · 1080 × 1920")
        #expect(EditSummaryGenerator.configurationSummary(for: .appearance(title: "Near Black")) == "Near Black")
        #expect(EditSummaryGenerator.configurationSummary(for: .tutorials(total: 9)) == "9 guides")
        #expect(EditSummaryGenerator.configurationSummary(for: .tutorials(completed: 3, total: 9)) == "3 of 9 done")
        #expect(EditSummaryGenerator.configurationSummary(for: .custom(values: ["  ", ""], fallback: "Original")) == "Original")
    }

    // MARK: - Overflow ("+N") and middle truncation ("…") within 40-char cap

    @Test func formattingCapsAtFortyCharsWithPlusNOverflowAndMiddleTruncation() throws {
        // Fits comfortably within 40 chars: no overflow
        let fits = try #require(EditSummaryGenerator.formatValues(["Teal & Amber", "2 brushes", "Crop 9:16"]))
        #expect(fits.text == "Teal & Amber · 2 brushes · Crop 9:16")
        #expect(fits.text.count <= 40)
        #expect(fits.overflowCount == 0)
        #expect(!fits.isTruncated)

        // Exceeds 40 chars across multiple items: folds trailing values into "+N"
        let overflows = try #require(
            EditSummaryGenerator.formatValues(["Teal & Amber", "2 brushes", "Crop 9:16", "3 spots", "2 text"])
        )
        #expect(overflows.text == "Teal & Amber · 2 brushes · +3")
        #expect(overflows.text.count <= 40)
        #expect(overflows.overflowCount == 3)
        #expect(overflows.isTruncated)
        #expect(overflows.fullText == "Teal & Amber · 2 brushes · Crop 9:16 · 3 spots · 2 text")

        // Single value longer than 40 chars: middle-truncated with Unicode ellipsis "…"
        let longTitle = "Very Long Custom Lutty Export Preset Name For Broadcast Delivery"
        let truncated = try #require(EditSummaryGenerator.formatValues([longTitle]))
        #expect(truncated.text.count <= 40)
        #expect(truncated.text.contains("…"))
        #expect(truncated.overflowCount == 0)
        #expect(truncated.isTruncated)
        #expect(truncated.fullText == longTitle)

        // First value alone + " · +N" exceeds 40 chars: middle-truncates first value while keeping "+N"
        let longPlusMore = try #require(EditSummaryGenerator.formatValues([longTitle, "Second", "Third"]))
        #expect(longPlusMore.text.count <= 40)
        #expect(longPlusMore.text.hasSuffix(" · +2"))
        #expect(longPlusMore.text.contains("…"))
        #expect(longPlusMore.overflowCount == 2)
    }

    // MARK: - Pure derivation updates immediately on undo / redo

    @Test func summariesReflectUndoAndRedoImmediately() throws {
        let mediaURL = URL(fileURLWithPath: "/tmp/sample.mp4")
        let initial = Grade()
        var edited = initial
        edited.crop = .vertical
        edited.stabilisation.enabled = true

        var history = EditHistory()
        let recorded = history.record(
            [EditHistoryChange(media: mediaURL, before: initial, after: edited)],
            label: "Edit Picture",
            scope: .picture
        )
        #expect(recorded)

        var current = edited
        #expect(EditSummaryGenerator.sectionSummary(for: .cropAndFraming, in: EditSummaryInput(grade: current)) == "9:16")
        #expect(EditSummaryGenerator.sectionSummary(for: .stabilisation, in: EditSummaryInput(grade: current)) == "Smooth · 50%")

        let undoResult = history.perform(.undo, current: { _ in current }, currentMark: { _ in .unmarked })
        let undone = try #require(undoResult)
        current = try #require(undone.grades[mediaURL])
        #expect(EditSummaryGenerator.sectionSummary(for: .cropAndFraming, in: EditSummaryInput(grade: current)) == nil)
        #expect(EditSummaryGenerator.sectionSummary(for: .stabilisation, in: EditSummaryInput(grade: current)) == nil)
        #expect(!EditSummaryGenerator.isEdited(EditSummaryInput(grade: current)))

        let redoResult = history.perform(.redo, current: { _ in current }, currentMark: { _ in .unmarked })
        let redone = try #require(redoResult)
        current = try #require(redone.grades[mediaURL])
        #expect(EditSummaryGenerator.sectionSummary(for: .cropAndFraming, in: EditSummaryInput(grade: current)) == "9:16")
        #expect(EditSummaryGenerator.sectionSummary(for: .stabilisation, in: EditSummaryInput(grade: current)) == "Smooth · 50%")
    }

    // MARK: - British English (en-GB) spelling invariant

    @Test func generatedStringsUseBritishEnglishSpelling() {
        var grade = Grade()
        grade.autoMode = .color
        grade.stabilisation.enabled = true
        grade.audio.normalizeLoudness = true
        grade.audio.loudnessTarget = nil
        grade.audio.bassDB = 3

        let input = EditSummaryInput(grade: grade)
        let outputs: [String] = [
            EditSummaryGenerator.sectionSummary(for: .sourceAndRecipes, in: input),
            EditSummaryGenerator.sectionSummary(for: .stabilisation, in: input),
            EditSummaryGenerator.sectionSummary(for: .loudness, in: input),
            EditSummaryGenerator.sectionSummary(for: .equaliser, in: input),
            EditSummaryGenerator.editsLine(for: input).fullText,
        ].compactMap { $0 } + AutoMode.allCases.map(EditSummaryGenerator.normaliseSourceTitle(for:))

        let combined = outputs.joined(separator: " | ")
        #expect(combined.contains("Colour"))
        #expect(combined.contains("Normalised"))
        #expect(combined.contains("Equaliser"))
        #expect(combined.contains("Stabilised"))

        let forbiddenUSSpellings = ["Color", "Normalize", "Normalized", "Equalizer", "Stabilized", "Stabilization", "Center"]
        for usWord in forbiddenUSSpellings {
            #expect(!combined.contains(usWord), "Found forbidden US spelling '\(usWord)' in: \(combined)")
        }
    }
}
