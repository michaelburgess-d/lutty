import CoreMedia
import CryptoKit
import Foundation
import os

/// Suggests a moment at every Shot Mark made on a Sony camera. The suggestion goes away only when the user keeps or
/// dismisses it, and its ID depends only on the mark, so reading the clip again never brings a second one.
public enum ShotMarkMoments {
    private struct Marks: Sendable {
        var marks: [SonyShotMark] = []
        var duration = CMTime.zero
    }

    private static let known = OSAllocatedUnfairLock<[SourceFingerprint: Marks]>(initialState: [:])

    /// Reads a few kilobytes of the clip the first time. Empty for a clip without marks.
    public static func suggestions(for url: URL, timeline: TimelineEdits = TimelineEdits()) -> [Moment] {
        guard GradeEngine.isVideo(url), let fingerprint = SourceFingerprint(url) else { return [] }
        let found: Marks
        if let marks = known.withLock({ $0[fingerprint] }) { found = marks } else {
            guard let marks = try? read(url) else { return [] }
            known.withLock {
                if $0.count >= 2048 { $0.removeAll() }
                $0[fingerprint] = marks
            }
            found = marks
        }
        return found.marks.compactMap { mark in
            guard let moment = try? moment(for: mark, duration: found.duration) else { return nil }
            // A mark in footage that was cut away has nothing to show.
            return timeline.hasEdits ? try? moment.clippedToVisibleFootage(timeline: timeline, sourceDuration: found.duration) : moment
        }
    }

    private static func read(_ url: URL) throws -> Marks {
        guard let source = try SonyByteSource.open(url, limit: SonyClipInfo.readLimit), let movie = try SonyMP4(source),
              let xml = try movie.xml().flatMap(SonyClipXML.init) ?? SonySidecar.find(for: url)?.read(matching: movie),
              let frames = xml.frames, let rate = xml.formatRate else { return Marks() }
        let info = SonyClipInfo(xml: xml, frame: nil, xmlSource: .embeddedXML)
        return Marks(marks: info.shotMarks, duration: TimelineEdits.roundedTime(Double(frames) / rate))
    }

    /// The same two seconds before and three after as a moment the user adds by hand.
    static func moment(for mark: SonyShotMark, duration: CMTime) throws -> Moment {
        let time = TimelineEdits.roundedTime(mark.time)
        return try Moment(id: id(of: mark), sourceTime: time, sourceStart: max(.zero, time - CMTime(value: 2, timescale: 1)),
                          sourceEnd: min(duration, time + CMTime(value: 3, timescale: 1)),
                          origin: .user, score: 1, reasons: [.manual], state: .suggested, label: "Shot Mark \(mark.number)")
    }

    private static func id(of mark: SonyShotMark) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("sony.shotmark.\(mark.number).\(mark.frame)".utf8)).prefix(16))
        // Version 8, an ID made from content.
        bytes[6] = bytes[6] & 0x0F | 0x80
        bytes[8] = bytes[8] & 0x3F | 0x80
        return NSUUID(uuidBytes: bytes) as UUID
    }

    /// Adds the marks to what the detector found.
    static func adding(to result: MomentAnalyzer.Result, for url: URL, committed: ClipMoments, timeline: TimelineEdits) -> MomentAnalyzer.Result {
        let marks = suggestions(for: url, timeline: timeline)
        guard !marks.isEmpty else { return result }
        let suggested = result.suggested + marks
        let resolved = ClipMoments.resolve(committed: committed, suggested: suggested)
        return MomentAnalyzer.Result(signals: result.signals, suggested: suggested,
                                     interest: ClipInterest.summarize(moments: resolved, heatBins: result.interest.heatBins),
                                     usedAudioCache: result.usedAudioCache, usedVisualCache: result.usedVisualCache)
    }
}
