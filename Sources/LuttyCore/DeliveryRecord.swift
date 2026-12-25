import Foundation

/// What an exported file was meant to be and what the check found, kept with the export so a later scan knows both.
public struct DeliveryRecord: Codable, Equatable, Sendable {
    public var expectation: DeliveryExpectation
    public var report: DeliveryReport

    public init(expectation: DeliveryExpectation, report: DeliveryReport) {
        self.expectation = expectation
        self.report = report
    }

    /// Checks a file that is finished but not delivered yet. A file with a fault throws, so it never takes the place of
    /// an earlier one.
    package static func beforeDelivery(of file: URL, expecting expectation: DeliveryExpectation,
                                       onProgress: (@Sendable () -> Void)? = nil) async throws -> DeliveryRecord {
        let report = try await DeliveryInspector.quick(file, expecting: expectation,
                                                       timeout: DeliveryInspector.defaultQuickTimeout,
                                                       onProgress: onProgress)
        try Task.checkCancellation()
        if report.outcome == .failed {
            let fault = report.findings.first { $0.severity == .failure }
            // The file isn't kept, so there is nothing to play or inspect.
            let action = fault.map(\.action).flatMap { $0.hasPrefix("Play") || $0.hasPrefix("Inspect") ? nil : $0 }
            throw DeliveryFault(title: fault?.title ?? "The exported file has a fault", action: action ?? "Export it again.")
        }
        return DeliveryRecord(expectation: expectation, report: report)
    }

    /// The same record for the file as it was just published. Some disks can't rename into place, so what is there is a
    /// new copy of the one that was checked.
    package func published(at destination: URL) -> DeliveryRecord {
        guard !report.applies(to: destination), let copy = DeliveryReport.observeRevision(at: destination),
              copy.size == report.bytes else { return self }
        return DeliveryRecord(expectation: expectation, report: DeliveryReport(
            mode: report.mode, outcome: report.outcome, findings: report.findings, coverage: report.coverage,
            integratedLoudness: report.integratedLoudness, truePeak: report.truePeak, bytes: report.bytes,
            revision: copy.revision, inspectedAt: report.inspectedAt))
    }
}

/// An export stopped before delivery because its file can't be right.
public struct DeliveryFault: LocalizedError, Equatable, Sendable {
    public let title: String
    public let action: String

    public var errorDescription: String? { "\(title). Nothing was saved or replaced. \(action)" }
}
