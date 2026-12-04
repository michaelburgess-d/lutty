import LuttyCore
import Testing

@Test(.fastTest, .timeLimit(.minutes(1))) func previewSpeedStepsBetweenForwardPresets() {
    #expect(PlaybackRates.forwardStep(from: 1, by: 1) == 1.5)
    #expect(PlaybackRates.forwardStep(from: 1, by: -1) == 0.33)
    #expect(PlaybackRates.forwardStep(from: 0.1, by: -20) == 0.1)
    #expect(PlaybackRates.forwardStep(from: 2, by: 20) == 3)
    #expect(PlaybackRates.forwardStep(from: -2, by: 0) == -2)
}
