import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RecordMonitorPolicyTests {
    private static func activeCaptureInput(
        appActive: Bool = true,
        windowVisible: Bool = true,
        previewPaused: Bool = false,
        stageVisible: Bool = true,
        section: RecordMonitorSection = .capture,
        phase: RecordMonitorPhase = .idle,
        hasCamera: Bool = true,
        cameraAuthorized: Bool = true,
        hasMicrophone: Bool = true,
        microphoneAuthorized: Bool = true,
        hasScreen: Bool = true,
        screenAuthorizedOrPicker: Bool = true
    ) -> RecordMonitorInput {
        RecordMonitorInput(
            stageVisible: stageVisible,
            section: section,
            phase: phase,
            appActive: appActive,
            windowVisible: windowVisible,
            previewPaused: previewPaused,
            hasCamera: hasCamera,
            cameraAuthorized: cameraAuthorized,
            hasMicrophone: hasMicrophone,
            microphoneAuthorized: microphoneAuthorized,
            hasScreen: hasScreen,
            screenAuthorizedOrPicker: screenAuthorizedOrPicker
        )
    }

    @Test("Cmd-Tab away (appActive == false) keeps all monitors running while window is visible")
    func cmdTabKeepsMonitorsAliveWhenWindowVisible() {
        let activeDecision = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(appActive: true, windowVisible: true))
        let backgroundDecision = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(appActive: false, windowVisible: true))

        #expect(activeDecision.monitorsAllowed == true)
        #expect(backgroundDecision.monitorsAllowed == true)
        #expect(backgroundDecision.camera == .run)
        #expect(backgroundDecision.microphone == .run)
        #expect(backgroundDecision.screen == .run)
        #expect(backgroundDecision.suspensionReason == nil)
        #expect(backgroundDecision == activeDecision)
    }

    @Test("Window occlusion or miniaturization pauses all monitors cleanly")
    func windowOcclusionPausesMonitors() {
        for appActive in [true, false] {
            let decision = RecordMonitorPolicy.evaluate(
                Self.activeCaptureInput(appActive: appActive, windowVisible: false)
            )
            #expect(decision.monitorsAllowed == false)
            #expect(decision.camera == .stop)
            #expect(decision.microphone == .stop)
            #expect(decision.screen == .stop)
            #expect(decision.suspensionReason == .windowOccluded)
        }
    }

    @Test("Explicit Pause Preview stops all monitors with pausedByUser reason")
    func explicitPauseStopsMonitors() {
        let decision = RecordMonitorPolicy.evaluate(
            Self.activeCaptureInput(appActive: true, windowVisible: true, previewPaused: true)
        )
        #expect(decision.monitorsAllowed == false)
        #expect(decision.camera == .stop)
        #expect(decision.microphone == .stop)
        #expect(decision.screen == .stop)
        #expect(decision.suspensionReason == .pausedByUser)

        // Pause takes precedence over occlusion when both are set so user intent stays clear.
        let pausedAndOccluded = RecordMonitorPolicy.evaluate(
            Self.activeCaptureInput(appActive: false, windowVisible: false, previewPaused: true)
        )
        #expect(pausedAndOccluded.suspensionReason == .pausedByUser)
    }

    @Test("Leaving Capture section or hiding stage stops all monitors")
    func leavingCaptureOrHidingStageStopsMonitors() {
        let hiddenStage = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(stageVisible: false))
        #expect(hiddenStage.monitorsAllowed == false)
        #expect(hiddenStage.camera == .stop)
        #expect(hiddenStage.microphone == .stop)
        #expect(hiddenStage.screen == .stop)
        #expect(hiddenStage.suspensionReason == .inactiveStage)

        for section in [RecordMonitorSection.composite, .stream] {
            let decision = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(section: section))
            #expect(decision.monitorsAllowed == false)
            #expect(decision.camera == .stop)
            #expect(decision.microphone == .stop)
            #expect(decision.screen == .stop)
            #expect(decision.suspensionReason == .inactiveStage)
        }
    }

    @Test("Recording transitions hold for releaseMonitors during preparing and starting")
    func recordingTransitionsHoldForCleanRelease() {
        for phase in [RecordMonitorPhase.preparing, .starting] {
            let decision = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(phase: phase))
            #expect(decision.monitorsAllowed == false)
            #expect(decision.camera == .holdForRelease)
            #expect(decision.microphone == .holdForRelease)
            #expect(decision.screen == .holdForRelease)
            #expect(decision.suspensionReason == .recordingTransition)
        }

        let countdown = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(phase: .countdown))
        #expect(countdown.monitorsAllowed == false)
        #expect(countdown.camera == .stop)
        #expect(countdown.microphone == .stop)
        #expect(countdown.screen == .stop)
        #expect(countdown.suspensionReason == .recordingTransition)

        let recording = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(phase: .recording))
        #expect(recording.monitorsAllowed == false)
        #expect(recording.camera == .stop)
        #expect(recording.microphone == .holdForRecording)
        #expect(recording.screen == .stop)
        #expect(recording.suspensionReason == .recordingTransition)

        let finalising = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(phase: .finalising))
        #expect(finalising.monitorsAllowed == false)
        #expect(finalising.camera == .stop)
        #expect(finalising.microphone == .stop)
        #expect(finalising.screen == .stop)
        #expect(finalising.suspensionReason == .recordingTransition)

        let review = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(phase: .review))
        #expect(review.monitorsAllowed == false)
        #expect(review.camera == .stop)
        #expect(review.microphone == .stop)
        #expect(review.screen == .stop)
        #expect(review.suspensionReason == .inactiveStage)
    }

    @Test("Per-source selection and authorization gate each monitor independently")
    func perSourceSelectionAndAuthorizationGateIndependently() {
        let onlyScreen = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(
            appActive: false,
            windowVisible: true,
            hasCamera: true,
            cameraAuthorized: false,
            hasMicrophone: false,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true
        ))
        #expect(onlyScreen.monitorsAllowed == true)
        #expect(onlyScreen.camera == .stop)
        #expect(onlyScreen.microphone == .stop)
        #expect(onlyScreen.screen == .run)
        #expect(onlyScreen.suspensionReason == nil)

        let unauthorizedScreen = RecordMonitorPolicy.evaluate(Self.activeCaptureInput(
            hasCamera: true,
            cameraAuthorized: true,
            hasMicrophone: true,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: false
        ))
        #expect(unauthorizedScreen.monitorsAllowed == true)
        #expect(unauthorizedScreen.camera == .run)
        #expect(unauthorizedScreen.microphone == .run)
        #expect(unauthorizedScreen.screen == .stop)
    }

    @Test("Audio meter ballistics holds peak for 1.5s, decays smoothly, and latches clip timestamp (UX-291)")
    func audioMeterBallisticsAndClipLatch() {
        var meter = RecordAudioMeterBallistics()
        let t0: Int64 = 1_000_000_000

        // Fast attack on strong stereo signal
        meter.ingest(
            RecordAudioMeterReading(
                peakLinear: 0.8,
                rmsLinear: 0.5,
                peakDBFS: -2.0,
                rmsDBFS: -6.0,
                hostNanoseconds: t0,
                leftPeakDBFS: -2.0,
                leftRMSDBFS: -6.0,
                rightPeakDBFS: -12.0,
                rightRMSDBFS: -18.0,
                channelCount: 2
            ),
            elapsedSeconds: 10
        )
        let initialRMS = meter.primary.displayRMSFraction
        let initialPeak = meter.primary.peakHoldFraction
        #expect(initialRMS > 0.85)
        #expect(initialPeak > 0.95)
        #expect(meter.left.displayRMSFraction > meter.right.displayRMSFraction)
        #expect(meter.isClipped == false)

        // After 300ms of silence: RMS releases smoothly (not instant 0), peak-hold stays latched (< 1.5s)
        meter.ingest(
            RecordAudioMeterReading(
                peakLinear: 0,
                rmsLinear: 0,
                peakDBFS: -96,
                rmsDBFS: -96,
                hostNanoseconds: t0 + 300_000_000
            ),
            elapsedSeconds: 10.3
        )
        #expect(meter.primary.displayRMSFraction < initialRMS)
        #expect(meter.primary.displayRMSFraction > 0.1)
        #expect(meter.primary.peakHoldFraction == initialPeak)

        // After 2.0s total silence (> 1.5s hold): peak-hold begins releasing
        for step in 1...4 {
            meter.ingest(
                RecordAudioMeterReading(
                    peakLinear: 0,
                    rmsLinear: 0,
                    peakDBFS: -96,
                    rmsDBFS: -96,
                    hostNanoseconds: t0 + Int64(300 + step * 450) * 1_000_000
                ),
                elapsedSeconds: 10.3 + Double(step) * 0.45
            )
        }
        #expect(meter.primary.peakHoldFraction < initialPeak)

        // Clipping at 0:42 latches red clip indicator with formatted tooltip until cleared
        meter.ingest(
            RecordAudioMeterReading(
                peakLinear: 1.0,
                rmsLinear: 0.8,
                peakDBFS: 0.0,
                rmsDBFS: -2.0,
                hostNanoseconds: t0 + 3_000_000_000
            ),
            elapsedSeconds: 42.0
        )
        #expect(meter.isClipped == true)
        #expect(meter.clipTooltipText == "Clipped at 0:42 — lower the input level.")

        meter.clearClip()
        #expect(meter.isClipped == false)
        #expect(meter.clippedAtElapsedSeconds == nil)
    }
}
