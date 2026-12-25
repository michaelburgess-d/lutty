import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RecordMonitorPolicyTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let input: RecordMonitorInput
        let expected: RecordMonitorDecision

        /// Starts from Capture in the front window with every source chosen and allowed.
        init(
            _ name: String,
            camera: RecordMonitorAction,
            microphone: RecordMonitorAction,
            screen: RecordMonitorAction,
            reason: RecordPreviewSuspensionReason? = nil,
            stageVisible: Bool = true,
            section: RecordMonitorSection = .capture,
            phase: RecordMonitorPhase = .idle,
            appActive: Bool = true,
            windowVisible: Bool = true,
            previewPaused: Bool = false,
            cameraAuthorized: Bool = true,
            hasMicrophone: Bool = true,
            screenAuthorizedOrPicker: Bool = true,
            streamPreviewActive: Bool = false,
            streamOnAir: Bool = false,
            recordedCameraEnded: Bool = false,
            recordedScreenEnded: Bool = false
        ) {
            testDescription = name
            input = RecordMonitorInput(
                stageVisible: stageVisible, section: section, phase: phase, appActive: appActive,
                windowVisible: windowVisible, previewPaused: previewPaused,
                hasCamera: true, cameraAuthorized: cameraAuthorized,
                hasMicrophone: hasMicrophone, microphoneAuthorized: true,
                hasScreen: true, screenAuthorizedOrPicker: screenAuthorizedOrPicker,
                streamPreviewActive: streamPreviewActive, streamOnAir: streamOnAir,
                recordedCameraEnded: recordedCameraEnded, recordedScreenEnded: recordedScreenEnded
            )
            expected = RecordMonitorDecision(
                monitorsAllowed: reason == nil, camera: camera, microphone: microphone, screen: screen,
                suspensionReason: reason
            )
        }

        static func stopped(
            _ name: String,
            _ reason: RecordPreviewSuspensionReason,
            stageVisible: Bool = true,
            section: RecordMonitorSection = .capture,
            phase: RecordMonitorPhase = .idle,
            appActive: Bool = true,
            windowVisible: Bool = true,
            previewPaused: Bool = false,
            streamPreviewActive: Bool = false
        ) -> Case {
            Case(name, camera: .stop, microphone: .stop, screen: .stop, reason: reason,
                 stageVisible: stageVisible, section: section, phase: phase, appActive: appActive,
                 windowVisible: windowVisible, previewPaused: previewPaused,
                 streamPreviewActive: streamPreviewActive)
        }
    }

    @Test("The camera, microphone and screen are open only while something shows them", arguments: [
        .init("Capture in front", camera: .run, microphone: .run, screen: .run),
        .init("another app in front, window still visible", camera: .run, microphone: .run, screen: .run,
              appActive: false),
        .stopped("window hidden", .windowOccluded, windowVisible: false),
        .stopped("window hidden behind another app", .windowOccluded, appActive: false, windowVisible: false),
        .stopped("paused by the user", .pausedByUser, previewPaused: true),
        // The user's own pause is the reason shown, even when the window is hidden too.
        .stopped("paused and hidden", .pausedByUser, appActive: false, windowVisible: false, previewPaused: true),
        .stopped("stage hidden", .inactiveStage, stageVisible: false),
        .stopped("Composite section", .inactiveStage, section: .composite),
        .stopped("Stream section without a preview", .inactiveStage, section: .stream),

        .init("preparing a take", camera: .holdForRelease, microphone: .holdForRelease, screen: .holdForRelease,
              reason: .recordingTransition, phase: .preparing),
        .init("starting a take", camera: .holdForRelease, microphone: .holdForRelease, screen: .holdForRelease,
              reason: .recordingTransition, phase: .starting),
        .stopped("countdown", .recordingTransition, phase: .countdown),
        .init("recording", camera: .stop, microphone: .holdForRecording, screen: .stop,
              reason: .recordingTransition, phase: .recording),
        .stopped("finalising", .recordingTransition, phase: .finalising),
        .stopped("reviewing a take", .inactiveStage, phase: .review),

        .init("camera refused, no microphone chosen", camera: .stop, microphone: .stop, screen: .run,
              appActive: false, cameraAuthorized: false, hasMicrophone: false),
        .init("screen refused", camera: .run, microphone: .run, screen: .stop, screenAuthorizedOrPicker: false),

        .init("on air while reviewing a take", camera: .run, microphone: .stop, screen: .run,
              stageVisible: false, phase: .review, appActive: false, windowVisible: false, previewPaused: true,
              streamOnAir: true),
        .init("Stream preview while reviewing a take", camera: .run, microphone: .stop, screen: .run,
              section: .stream, phase: .review, streamPreviewActive: true),
        .stopped("hidden Stream preview while reviewing", .inactiveStage, stageVisible: false, section: .stream,
                 phase: .review, streamPreviewActive: true),
        .stopped("Stream preview in a hidden window", .windowOccluded, section: .stream, appActive: false,
                 windowVisible: false, streamPreviewActive: true),
    ] as [Case])
    func leavingCaptureOrHidingStageStopsMonitors(row: Case) {
        #expect(RecordMonitorPolicy.evaluate(row.input) == row.expected)
    }

    @Test("A broadcast keeps its camera and screen until a take needs them", arguments: [
        .init("another tab, hidden and paused", camera: .run, microphone: .stop, screen: .run,
              stageVisible: false, section: .composite, appActive: false, windowVisible: false,
              previewPaused: true, streamOnAir: true),
        .init("paused preview, off air", camera: .stop, microphone: .stop, screen: .stop,
              reason: .pausedByUser, section: .stream, previewPaused: true, streamPreviewActive: true),
        .init("take preparing", camera: .holdForRelease, microphone: .holdForRelease, screen: .holdForRelease,
              reason: .recordingTransition, section: .stream, phase: .preparing, appActive: false,
              windowVisible: false, streamPreviewActive: true, streamOnAir: true),
        .init("take starting", camera: .holdForRelease, microphone: .holdForRelease, screen: .holdForRelease,
              reason: .recordingTransition, section: .stream, phase: .starting, appActive: false,
              windowVisible: false, streamPreviewActive: true, streamOnAir: true),
        .init("take recording", camera: .stop, microphone: .holdForRecording, screen: .stop,
              reason: .recordingTransition, section: .stream, phase: .recording, appActive: false,
              windowVisible: false, streamPreviewActive: true, streamOnAir: true),
        // The take no longer feeds the broadcast, so the broadcast opens the screen itself.
        .init("the take being recorded lost its screen", camera: .stop, microphone: .holdForRecording, screen: .run,
              reason: .recordingTransition, section: .stream, phase: .recording, appActive: false,
              windowVisible: false, streamPreviewActive: true, streamOnAir: true, recordedScreenEnded: true),
        .init("the take lost its screen, off air", camera: .stop, microphone: .holdForRecording, screen: .stop,
              reason: .recordingTransition, section: .stream, phase: .recording, streamPreviewActive: true,
              recordedScreenEnded: true),
        // The take lost its camera, so a returning or newly chosen camera feeds the broadcast while recording goes on.
        .init("the take being recorded lost its camera", camera: .run, microphone: .holdForRecording, screen: .stop,
              reason: .recordingTransition, section: .stream, phase: .recording, appActive: false,
              windowVisible: false, streamPreviewActive: true, streamOnAir: true, recordedCameraEnded: true),
        .init("the take lost its camera, off air", camera: .stop, microphone: .holdForRecording, screen: .stop,
              reason: .recordingTransition, section: .stream, phase: .recording, streamPreviewActive: true,
              recordedCameraEnded: true),
    ] as [Case])
    func monitorPolicyStreamOnAirContinuity(row: Case) {
        #expect(RecordMonitorPolicy.evaluate(row.input) == row.expected)
    }
}
