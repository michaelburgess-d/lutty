import Foundation
import LuttyFoundation

public extension FrameSearch {
    /// Parses an elapsed timestamp in seconds (`SS.mmm`), `MM:SS.mmm`, or `HH:MM:SS.mmm`.
    ///
    /// Accepts dot or comma fractional separators in colon-formatted timestamps and rejects
    /// negative, non-finite, or SMPTE/drop-frame inputs.
    static func seconds(_ text: String) throws -> Double {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LuttyError.message("Time value is empty. Use seconds, MM:SS.mmm, or HH:MM:SS.mmm.")
        }
        if trimmed.contains(";") {
            throw LuttyError.message("SMPTE drop-frame timecodes ('\(trimmed)') are not supported. Use seconds, MM:SS.mmm, or HH:MM:SS.mmm.")
        }
        if trimmed.contains(":") {
            guard let parsed = parseColonTimestamp(trimmed, allowTwoPartOverflowMinutes: true) else {
                throw LuttyError.message("Invalid timestamp '\(trimmed)'. Use seconds, MM:SS.mmm, or HH:MM:SS.mmm.")
            }
            return parsed
        }
        guard let parsed = parsePlainSeconds(trimmed) else {
            throw LuttyError.message("Invalid time '\(trimmed)'. Use seconds, MM:SS.mmm, or HH:MM:SS.mmm.")
        }
        return parsed
    }

    /// Formats elapsed `seconds` as a carry-safe, locale-independent `HH:MM:SS.mmm` timestamp.
    static func timecode(_ seconds: Double) -> String {
        let clamped: Double
        if seconds.isFinite && seconds > 0 {
            clamped = min(seconds, maxTimecodeSeconds)
        } else {
            clamped = 0
        }
        let totalMillis = Int64((clamped * 1000.0).rounded())
        let millis = totalMillis % 1000
        let totalSeconds = totalMillis / 1000
        let secs = totalSeconds % 60
        let minutes = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        return String(format: "%02lld:%02lld:%02lld.%03lld", locale: posixLocale, hours, minutes, secs, millis)
    }

    /// Parses SRT or WebVTT subtitle text into file-ordered cues and line-numbered warnings.
    ///
    /// Accepts UTF-8 with optional BOM, LF/CRLF/CR line endings, multiline text, dot or comma
    /// milliseconds, duplicate or missing cue numbers, and overlapping ranges without silent renumbering.
    static func parse(_ text: String) -> FrameSubtitles {
        var content = text
        if content.unicodeScalars.first == "\u{FEFF}" {
            content.unicodeScalars.removeFirst()
        }

        let indexedLines = splitPreservingLineNumbers(content)
        let blocks = splitIntoBlocks(indexedLines)
        guard !blocks.isEmpty else {
            return FrameSubtitles(cues: [], warnings: [])
        }

        let isWebVTT = isWebVTTHeaderLine(blocks[0][0].text)
        var startBlockIndex = 0
        if isWebVTT {
            startBlockIndex = 1
        }

        var cues: [FrameCue] = []
        var warnings: [String] = []
        var nextID = 1

        for block in blocks[startBlockIndex...] {
            if isWebVTT && isWebVTTNonCueBlock(block[0].text) {
                continue
            }

            let subBlocks = splitBlockOnEmbeddedTimings(block)
            for subBlock in subBlocks {
                guard let timingOffset = subBlock.firstIndex(where: { $0.text.contains("-->") }) else {
                    warnings.append("Line \(subBlock[0].number): expected subtitle timing range.")
                    continue
                }

                if timingOffset > 1 {
                    warnings.append("Line \(subBlock[0].number): unexpected text before subtitle timing range.")
                }

                let number: Int?
                if timingOffset >= 1 {
                    let identifier = subBlock[timingOffset - 1].text.trimmingCharacters(in: .whitespaces)
                    number = parseNonNegativeASCIIInt(identifier)
                } else {
                    number = nil
                }

                let timingLine = subBlock[timingOffset]
                switch parseTimingLine(timingLine.text) {
                case let .success((start, end)):
                    let payload = subBlock[(timingOffset + 1)...].map(\.text).joined(separator: "\n")
                    cues.append(FrameCue(id: nextID, number: number, start: start, end: end, text: payload))
                    nextID += 1
                case let .failure(reason):
                    warnings.append("Line \(timingLine.number): \(reason)")
                }
            }
        }

        return FrameSubtitles(cues: cues, warnings: warnings)
    }

    /// Searches cues for literal case-insensitive Unicode text or a regular expression.
    ///
    /// Empty queries return every cue. Each matching cue produces one target with `sourceTime == true`,
    /// full cue bounds, midpoint `time`, and original display text in `label`. When `adjacent` is true,
    /// phrases split across consecutive cues produce one combined interval carrying both cue IDs.
    static func matches(
        _ cues: [FrameCue],
        text: String,
        regex: Bool = false,
        adjacent: Bool = false
    ) throws -> [FrameTarget] {
        if text.isEmpty {
            return cues.map(singleTarget(for:))
        }

        let compiledRegex: NSRegularExpression?
        let literalQuery: String
        if regex {
            do {
                compiledRegex = try NSRegularExpression(
                    pattern: text,
                    options: [.caseInsensitive, .useUnicodeWordBoundaries]
                )
            } catch {
                throw LuttyError.message("Invalid regular expression: \(error.localizedDescription)")
            }
            literalQuery = ""
        } else {
            compiledRegex = nil
            literalQuery = collapseWhitespace(text)
            if literalQuery.isEmpty {
                return cues.map(singleTarget(for:))
            }
        }

        guard !cues.isEmpty else { return [] }

        let searchable = cues.map { searchableText(from: $0.text) }
        var targets: [FrameTarget] = []

        for index in cues.indices {
            let candidate = searchable[index]
            if matchesSingle(candidate, literal: literalQuery, regex: compiledRegex) {
                targets.append(singleTarget(for: cues[index]))
            }

            if adjacent, index + 1 < cues.count {
                let firstText = candidate
                let secondText = searchable[index + 1]
                if matchesAcrossBoundary(
                    first: firstText,
                    second: secondText,
                    literal: literalQuery,
                    regex: compiledRegex
                ) {
                    targets.append(combinedTarget(first: cues[index], second: cues[index + 1]))
                }
            }
        }

        return targets
    }
}

private extension FrameSearch {
    struct IndexedLine {
        let number: Int
        let text: String
    }

    enum TimingParseResult {
        case success((Double, Double))
        case failure(String)
    }

    static let posixLocale = Locale(identifier: "en_US_POSIX")
    static let maxTimecodeSeconds: Double = 359_999_999.0

    // Precompiled formatting-tag strippers for SRT, WebVTT, and ASS/MicroDVD inline overrides.
    static let assTagRegex = try! NSRegularExpression(pattern: #"\{\\[^}]*\}"#, options: [])
    static let microDVDTagRegex = try! NSRegularExpression(pattern: #"\{/?[biusyBIUSY](?::[biusBIUS])?\}"#, options: [])
    static let angleTagRegex = try! NSRegularExpression(
        pattern: #"<(?:/?[A-Za-z][^>]*|\d{1,2}:\d{2}(?::\d{2})?[.,]\d+)>"#,
        options: []
    )

    static func singleTarget(for cue: FrameCue) -> FrameTarget {
        let midpoint = cue.start + (cue.end - cue.start) * 0.5
        return FrameTarget(
            time: midpoint,
            start: cue.start,
            end: cue.end,
            cueIDs: [cue.id],
            label: cue.text,
            sourceTime: true
        )
    }

    static func combinedTarget(first: FrameCue, second: FrameCue) -> FrameTarget {
        let start = min(first.start, second.start)
        let end = max(first.end, second.end)
        let midpoint = start + (end - start) * 0.5
        return FrameTarget(
            time: midpoint,
            start: start,
            end: end,
            cueIDs: [first.id, second.id],
            label: first.text + "\n" + second.text,
            sourceTime: true
        )
    }

    static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    static func parseNonNegativeASCIIInt(_ string: some StringProtocol) -> Int? {
        let bytes = Array(string.utf8)
        guard !bytes.isEmpty, bytes.allSatisfy(isASCIIDigit) else { return nil }
        return Int(string)
    }

    static func parsePlainSeconds(_ string: String) -> Double? {
        let bytes = Array(string.utf8)
        guard !bytes.isEmpty else { return nil }
        var dotCount = 0
        var digitCount = 0
        var sawDigitAfterDot = false
        for byte in bytes {
            if isASCIIDigit(byte) {
                digitCount += 1
                if dotCount == 1 { sawDigitAfterDot = true }
            } else if byte == 0x2E { // '.'
                dotCount += 1
                if dotCount > 1 { return nil }
            } else {
                return nil
            }
        }
        guard digitCount > 0 else { return nil }
        if dotCount == 1 && !sawDigitAfterDot { return nil }
        guard let value = Double(string), value.isFinite, value >= 0 else { return nil }
        return value
    }

    static func parseColonTimestamp(_ raw: String, allowTwoPartOverflowMinutes: Bool) -> Double? {
        guard !raw.contains(";") else { return nil }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }

        let hours: Int
        let minutes: Int
        let secondsPart: Substring

        if parts.count == 3 {
            guard let parsedHours = parseNonNegativeASCIIInt(parts[0]),
                  parts[1].utf8.count >= 1, parts[1].utf8.count <= 2,
                  let parsedMinutes = parseNonNegativeASCIIInt(parts[1]),
                  parsedMinutes < 60 else {
                return nil
            }
            hours = parsedHours
            minutes = parsedMinutes
            secondsPart = parts[2]
        } else {
            guard let parsedMinutes = parseNonNegativeASCIIInt(parts[0]) else {
                return nil
            }
            if !allowTwoPartOverflowMinutes && parsedMinutes >= 60 {
                return nil
            }
            hours = 0
            minutes = parsedMinutes
            secondsPart = parts[1]
        }

        guard let secondsValue = parseSecondsComponent(secondsPart) else {
            return nil
        }

        let total = Double(hours) * 3600.0 + Double(minutes) * 60.0 + secondsValue
        guard total.isFinite, total >= 0 else { return nil }
        return total
    }

    static func parseSecondsComponent(_ component: Substring) -> Double? {
        let bytes = Array(component.utf8)
        guard !bytes.isEmpty else { return nil }

        var separatorIndex: Int?
        for (index, byte) in bytes.enumerated() {
            if byte == 0x2E || byte == 0x2C { // '.' or ','
                if separatorIndex != nil { return nil }
                separatorIndex = index
            } else if !isASCIIDigit(byte) {
                return nil
            }
        }

        let wholeBytes: ArraySlice<UInt8>
        let fractionBytes: ArraySlice<UInt8>?
        if let separatorIndex {
            wholeBytes = bytes[..<separatorIndex]
            fractionBytes = bytes[(separatorIndex + 1)...]
            guard !(fractionBytes?.isEmpty ?? true) else { return nil }
        } else {
            wholeBytes = bytes[...]
            fractionBytes = nil
        }

        guard wholeBytes.count >= 1, wholeBytes.count <= 2 else { return nil }
        let wholeString = String(decoding: wholeBytes, as: UTF8.self)
        guard let wholeSeconds = Int(wholeString), wholeSeconds >= 0, wholeSeconds < 60 else {
            return nil
        }

        let canonical: String
        if let fractionBytes {
            canonical = wholeString + "." + String(decoding: fractionBytes, as: UTF8.self)
        } else {
            canonical = wholeString
        }
        guard let parsed = Double(canonical), parsed.isFinite, parsed >= 0, parsed <= 60.0 else {
            return nil
        }
        return parsed
    }

    static func splitPreservingLineNumbers(_ text: String) -> [IndexedLine] {
        var lines: [IndexedLine] = []
        let scalars = text.unicodeScalars
        var lineStart = scalars.startIndex
        var cursor = lineStart
        var lineNumber = 1

        while cursor < scalars.endIndex {
            let scalar = scalars[cursor]
            if scalar == "\r" || scalar == "\n" {
                let line = String(scalars[lineStart..<cursor])
                lines.append(IndexedLine(number: lineNumber, text: line))
                lineNumber += 1
                var next = scalars.index(after: cursor)
                if scalar == "\r", next < scalars.endIndex, scalars[next] == "\n" {
                    next = scalars.index(after: next)
                }
                lineStart = next
                cursor = next
            } else {
                cursor = scalars.index(after: cursor)
            }
        }

        if lineStart < scalars.endIndex {
            lines.append(IndexedLine(number: lineNumber, text: String(scalars[lineStart..<scalars.endIndex])))
        }
        return lines
    }

    static func splitIntoBlocks(_ lines: [IndexedLine]) -> [[IndexedLine]] {
        var blocks: [[IndexedLine]] = []
        var current: [IndexedLine] = []
        for line in lines {
            if line.text.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty {
                    blocks.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            blocks.append(current)
        }
        return blocks
    }

    static func isWebVTTHeaderLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed == "WEBVTT"
            || trimmed.hasPrefix("WEBVTT ")
            || trimmed.hasPrefix("WEBVTT\t")
    }

    static func isWebVTTNonCueBlock(_ firstLine: String) -> Bool {
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        return trimmed == "NOTE" || trimmed.hasPrefix("NOTE ") || trimmed.hasPrefix("NOTE\t")
            || trimmed == "STYLE" || trimmed.hasPrefix("STYLE ") || trimmed.hasPrefix("STYLE\t")
            || trimmed == "REGION" || trimmed.hasPrefix("REGION ") || trimmed.hasPrefix("REGION\t")
    }

    static func looksLikeSubtitleTimingLine(_ line: String) -> Bool {
        guard let arrow = line.range(of: "-->") else { return false }
        let left = line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
        let right = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            .prefix(while: { $0 != " " && $0 != "\t" })
        return left.contains(":") && right.contains(":")
    }

    static func splitBlockOnEmbeddedTimings(_ block: [IndexedLine]) -> [[IndexedLine]] {
        let allArrowIndices = block.indices.filter { block[$0].text.contains("-->") }
        guard allArrowIndices.count > 1 else { return [block] }

        // Keep the first timing line even if malformed so it produces a line-numbered warning,
        // and only split subsequent lines when they actually look like subtitle timing ranges.
        let firstTiming = allArrowIndices[0]
        let timingIndices = [firstTiming] + allArrowIndices.dropFirst().filter {
            looksLikeSubtitleTimingLine(block[$0].text)
        }
        guard timingIndices.count > 1 else { return [block] }

        var splitPoints: [Int] = [0]
        var previousTiming = timingIndices[0]
        for timingIndex in timingIndices.dropFirst() {
            let candidateStart: Int
            if timingIndex - 1 > previousTiming,
               parseNonNegativeASCIIInt(block[timingIndex - 1].text.trimmingCharacters(in: .whitespaces)) != nil {
                candidateStart = timingIndex - 1
            } else {
                candidateStart = timingIndex
            }
            if candidateStart > splitPoints.last! {
                splitPoints.append(candidateStart)
            }
            previousTiming = timingIndex
        }

        var result: [[IndexedLine]] = []
        result.reserveCapacity(splitPoints.count)
        for index in splitPoints.indices {
            let start = splitPoints[index]
            let end = index + 1 < splitPoints.count ? splitPoints[index + 1] : block.count
            result.append(Array(block[start..<end]))
        }
        return result
    }

    static func parseTimingLine(_ line: String) -> TimingParseResult {
        guard let arrow = line.range(of: "-->") else {
            return .failure("malformed subtitle timing range.")
        }
        let remainder = line[arrow.upperBound...]
        if remainder.contains("-->") {
            return .failure("malformed subtitle timing range.")
        }

        let startRaw = line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
        let rightTrimmed = remainder.trimmingCharacters(in: .whitespaces)
        let endRaw = rightTrimmed.prefix(while: { $0 != " " && $0 != "\t" })

        guard let start = parseColonTimestamp(startRaw, allowTwoPartOverflowMinutes: true),
              let end = parseColonTimestamp(String(endRaw), allowTwoPartOverflowMinutes: true) else {
            return .failure("malformed subtitle timing range.")
        }

        guard end > start else {
            return .failure("malformed subtitle timing range (end must be after start).")
        }

        return .success((start, end))
    }

    static func searchableText(from raw: String) -> String {
        var stripped = raw
        let fullRange = { (value: String) in NSRange(value.startIndex..<value.endIndex, in: value) }
        stripped = assTagRegex.stringByReplacingMatches(in: stripped, options: [], range: fullRange(stripped), withTemplate: "")
        stripped = microDVDTagRegex.stringByReplacingMatches(in: stripped, options: [], range: fullRange(stripped), withTemplate: "")
        stripped = angleTagRegex.stringByReplacingMatches(in: stripped, options: [], range: fullRange(stripped), withTemplate: "")
        stripped = decodeHTMLEntities(stripped)
        return collapseWhitespace(stripped)
    }

    static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    static func collapseWhitespace(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        var pendingSpace = false
        for character in text {
            if character.isWhitespace || character.isNewline {
                if !output.isEmpty {
                    pendingSpace = true
                }
            } else {
                if pendingSpace {
                    output.append(" ")
                    pendingSpace = false
                }
                output.append(character)
            }
        }
        return output
    }

    static func matchesSingle(_ haystack: String, literal: String, regex: NSRegularExpression?) -> Bool {
        if let regex {
            let range = NSRange(haystack.startIndex..<haystack.endIndex, in: haystack)
            return regex.firstMatch(in: haystack, options: [], range: range) != nil
        }
        return haystack.range(of: literal, options: [.caseInsensitive]) != nil
    }

    static func matchesAcrossBoundary(
        first: String,
        second: String,
        literal: String,
        regex: NSRegularExpression?
    ) -> Bool {
        guard !first.isEmpty, !second.isEmpty else { return false }
        let combined = first + " " + second

        if let regex {
            let splitUTF16 = first.utf16.count
            let fullRange = NSRange(location: 0, length: combined.utf16.count)
            return regex.matches(in: combined, options: [], range: fullRange).contains { match in
                let matchRange = match.range
                return matchRange.location != NSNotFound
                    && matchRange.location < splitUTF16
                    && matchRange.location + matchRange.length > splitUTF16 + 1
            }
        }

        let separatorIndex = combined.utf16.index(combined.utf16.startIndex, offsetBy: first.utf16.count)
        let afterSeparator = combined.utf16.index(after: separatorIndex)
        var searchStart = combined.startIndex
        while searchStart < separatorIndex,
              let found = combined.range(of: literal, options: [.caseInsensitive], range: searchStart..<combined.endIndex) {
            if found.lowerBound < separatorIndex && found.upperBound > afterSeparator {
                return true
            }
            let nextStart = combined.index(after: found.lowerBound)
            guard nextStart > searchStart else { break }
            searchStart = nextStart
        }
        return false
    }
}
