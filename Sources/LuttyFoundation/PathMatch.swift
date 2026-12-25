import Darwin
import Foundation

extension CanonicalPath {
    private static let privateSystemPrefixes = ["/private/var/", "/private/tmp/", "/private/etc/"]

    /// `standardized(path)` with macOS's `/private` prefix dropped from `/private/var/...`, `/private/tmp/...` and
    /// `/private/etc/...` so missing paths still match what `URL.standardizedFileURL` produces when the file exists.
    /// Virtual copy suffixes are preserved.
    package static func normalizedMediaPath(_ path: String) -> String {
        stripPrivateSystemPrefix(standardized(path), caseInsensitive: false)
    }

    /// Strips `/private` from `/private/var/...`, `/private/tmp/...` and `/private/etc/...` (matching
    /// case-insensitively on the prefix when `caseInsensitive` is true).
    package static func stripPrivateSystemPrefix(_ path: String, caseInsensitive: Bool) -> String {
        let comparable = caseInsensitive ? path.lowercased() : path
        for prefix in privateSystemPrefixes where comparable.hasPrefix(prefix) {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// Whether the volume containing `path` (or its nearest existing ancestor on the same mounted volume) ignores
    /// filename case. Returns `false` when the volume is case-sensitive, unmounted, or cannot be queried.
    package static func volumeIgnoresCase(atPath path: String) -> Bool {
        let filePath = VirtualCopyKey.sourcePath(of: path)
        let url = URL(fileURLWithPath: standardized(filePath))
        guard let ancestor = VolumeSpace.nearestExistingAncestor(for: url) else { return false }
        if let values = try? ancestor.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]),
           let caseSensitive = values.volumeSupportsCaseSensitiveNames {
            return !caseSensitive
        }
        return pathconf(ancestor.path, _PC_CASE_SENSITIVE) == 0
    }

    /// Whether `lhs` and `rhs` name the same path, accounting for macOS `/private` aliases and (when the volume
    /// ignores case) letter case. Virtual copies match only copies with the same ID and matching source path.
    package static func matches(
        _ lhs: String,
        _ rhs: String,
        volumeIgnoresCase: (String) -> Bool = Self.volumeIgnoresCase(atPath:)
    ) -> Bool {
        if lhs == rhs { return true }
        let lhsCopy = VirtualCopyKey.parts(of: lhs)
        let rhsCopy = VirtualCopyKey.parts(of: rhs)
        if lhsCopy != nil || rhsCopy != nil {
            guard let lhsCopy, let rhsCopy, lhsCopy.id == rhsCopy.id else { return false }
            return matches(lhsCopy.source, rhsCopy.source, volumeIgnoresCase: volumeIgnoresCase)
        }
        let normLHS = normalizedMediaPath(lhs)
        let normRHS = normalizedMediaPath(rhs)
        if normLHS == normRHS { return true }
        let foldLHS = stripPrivateSystemPrefix(normLHS, caseInsensitive: true).lowercased()
        let foldRHS = stripPrivateSystemPrefix(normRHS, caseInsensitive: true).lowercased()
        guard foldLHS == foldRHS else { return false }
        return volumeIgnoresCase(normLHS) && volumeIgnoresCase(normRHS)
    }

    /// Finds the stored path in `candidates` that names the same item as `query`.
    /// Prefers an exact match, then an exact normalized match (handling `/private/...` aliases), and falls back to a
    /// case-insensitive match only when the volume ignores case and exactly one candidate matches.
    package static func match<S: Sequence>(
        _ query: String,
        in candidates: S,
        volumeIgnoresCase: (String) -> Bool = Self.volumeIgnoresCase(atPath:)
    ) -> String? where S.Element == String {
        let list = Array(candidates)
        if list.contains(query) { return query }
        let queryCopy = VirtualCopyKey.parts(of: query)
        let querySource = queryCopy?.source ?? query
        let normQuery = normalizedMediaPath(querySource)
        for candidate in list {
            let candidateCopy = VirtualCopyKey.parts(of: candidate)
            guard candidateCopy?.id == queryCopy?.id else { continue }
            if normalizedMediaPath(candidateCopy?.source ?? candidate) == normQuery { return candidate }
        }
        let foldQuery = stripPrivateSystemPrefix(normQuery, caseInsensitive: true).lowercased()
        var caseMatches: [String] = []
        for candidate in list {
            let candidateCopy = VirtualCopyKey.parts(of: candidate)
            guard candidateCopy?.id == queryCopy?.id else { continue }
            let candidateSource = candidateCopy?.source ?? candidate
            let normCandidate = normalizedMediaPath(candidateSource)
            guard stripPrivateSystemPrefix(normCandidate, caseInsensitive: true).lowercased() == foldQuery else { continue }
            if volumeIgnoresCase(normCandidate) && volumeIgnoresCase(normQuery), !caseMatches.contains(candidate) {
                caseMatches.append(candidate)
            }
        }
        return caseMatches.count == 1 ? caseMatches[0] : nil
    }
}
