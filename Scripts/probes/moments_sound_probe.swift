import Darwin
import Foundation
import SoundAnalysis

private struct Window: Encodable {
    let start: Double
    let duration: Double
    let labels: [String: Double]
}

private final class WindowCollector: NSObject, SNResultsObserving {
    private let labels: Set<String>
    private(set) var windows: [Window] = []
    private(set) var failure: (any Error)?
    private(set) var completed = false

    init(labels: Set<String>) {
        self.labels = labels
    }

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let classification = result as? SNClassificationResult else { return }
        let scores = classification.classifications
            .filter { labels.contains($0.identifier) }
            .map { ($0.identifier, $0.confidence) }
        windows.append(Window(
            start: classification.timeRange.start.seconds,
            duration: classification.timeRange.duration.seconds,
            labels: Dictionary(uniqueKeysWithValues: scores)
        ))
    }

    func request(_ request: any SNRequest, didFailWithError error: any Error) {
        failure = error
    }

    func requestDidComplete(_ request: any SNRequest) {
        completed = true
    }
}

private func collect() throws {
    let arguments = CommandLine.arguments.dropFirst()
    let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
    let knownLabels = request.knownClassifications
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]

    // No arguments queries the runtime label vocabulary. Otherwise read WAV [LABEL ...].
    guard let wav = arguments.first else {
        FileHandle.standardOutput.write(try encoder.encode(knownLabels.sorted()))
        return
    }

    request.windowDuration = CMTime(seconds: 1, preferredTimescale: 1000)
    request.overlapFactor = 0.5
    let collector = WindowCollector(labels: Set(knownLabels).intersection(arguments.dropFirst()))
    let analyzer = try SNAudioFileAnalyzer(url: URL(fileURLWithPath: wav))
    try analyzer.add(request, withObserver: collector)
    analyzer.analyze()

    if let failure = collector.failure { throw failure }
    guard collector.completed else { throw CocoaError(.fileReadUnknown) }
    FileHandle.standardOutput.write(try encoder.encode(collector.windows))
}

do {
    try collect()
} catch {
    // Framework errors can carry local paths. Keep diagnostics safe for the caller to log.
    FileHandle.standardError.write(Data("SoundAnalysis collection failed.\n".utf8))
    exit(EXIT_FAILURE)
}
