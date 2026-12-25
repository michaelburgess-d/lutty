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
    package static func beforeDelivery(of file: URL, expecting expectation: DeliveryExpectation) async throws -> DeliveryRecord {
        let report = try await DeliveryInspector.quick(file, expecting: expectation)
        try Task.checkCancellation()
        if report.outcome == .failed {
            let fault = report.findings.first { $0.severity == .failure }
            throw DeliveryFault(title: fault?.title ?? "The exported file has a fault", action: fault?.action ?? "Export it again.")
        }
        return DeliveryRecord(expectation: expectation, report: report)
    }
}

/// An export stopped before delivery because its file can't be right.
public struct DeliveryFault: LocalizedError, Equatable, Sendable {
    public let title: String
    public let action: String

    public var errorDescription: String? { "\(title). Nothing was saved, so an earlier file is unchanged. \(action)" }
}
