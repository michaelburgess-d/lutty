import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// One recorded set-level Match Audio step stored in a version 10 `AutomationWorkflow`.
///
/// Replaying a recorded step applies the exact saved `AudioEdits` decisions via deterministic
/// 3-tier target mapping without reading PCM, running `AudioMatchProfiler`, or re-running
/// `AudioMatch.solve`.
public struct AutomationAudioMatchStep: Codable, Identifiable, Equatable, Sendable {
    public enum MissingTargetPolicy: String, CaseIterable, Codable, Equatable, Sendable {
        case fail
        case skipMissing
    }

    public struct TargetKey: Codable, Equatable, Hashable, Sendable {
        public let sourcePath: String
        public let relativePath: String
        public let fileName: String

        public init(sourcePath: String, relativePath: String, fileName: String) {
            self.sourcePath = sourcePath
            self.relativePath = relativePath
            self.fileName = fileName
        }

        public static func commonRoot(for urls: [URL]) -> URL {
            let parentPaths: [[String]] = urls
                .filter(\.isFileURL)
                .map { normalizedComponents(of: $0.standardizedFileURL.deletingLastPathComponent()) }
            guard var prefix = parentPaths.first else {
                return URL(fileURLWithPath: "/", isDirectory: true)
            }
            for components in parentPaths.dropFirst() {
                let limit = min(prefix.count, components.count)
                var sharedCount = 0
                while sharedCount < limit, prefix[sharedCount] == components[sharedCount] {
                    sharedCount += 1
                }
                prefix = Array(prefix.prefix(sharedCount))
                if prefix.count <= 1 { break }
            }
            if prefix.count <= 1 {
                return URL(fileURLWithPath: "/", isDirectory: true)
            }
            let joined = "/" + prefix.dropFirst().joined(separator: "/")
            return URL(fileURLWithPath: joined, isDirectory: true)
        }

        public static func relativePath(of url: URL, under root: URL) -> String {
            let standardizedURL = url.standardizedFileURL
            let targetComponents = normalizedComponents(of: standardizedURL)
            let rootComponents = normalizedComponents(of: root.standardizedFileURL)
            if targetComponents.count > rootComponents.count,
               Array(targetComponents.prefix(rootComponents.count)) == rootComponents {
                let relative = targetComponents.dropFirst(rootComponents.count).joined(separator: "/")
                if !relative.isEmpty {
                    return relative
                }
            }
            if targetComponents != rootComponents, targetComponents.count > 1 {
                let fromRoot = targetComponents.dropFirst().joined(separator: "/")
                if !fromRoot.isEmpty {
                    return fromRoot
                }
            }
            let name = standardizedURL.lastPathComponent
            if !name.isEmpty, name != "/" {
                return name
            }
            return "/"
        }

        private static func normalizedComponents(of url: URL) -> [String] {
            let raw = url.standardizedFileURL.pathComponents
            if raw.count > 1, raw.last == "/" {
                return Array(raw.dropLast())
            }
            return raw.isEmpty ? ["/"] : raw
        }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let target: TargetKey
        public let clipClass: AudioMatchProfile.ClipClass
        public let disposition: BatchAudioMatch.Disposition
        public let isReference: Bool
        public let before: AudioEdits
        public let after: AudioEdits

        public var hasAudioEditsChange: Bool { before != after }

        public init(
            target: TargetKey,
            clipClass: AudioMatchProfile.ClipClass,
            disposition: BatchAudioMatch.Disposition,
            isReference: Bool,
            before: AudioEdits,
            after: AudioEdits
        ) {
            self.target = target
            self.clipClass = clipClass
            self.disposition = disposition
            self.isReference = isReference
            self.before = before
            self.after = after
        }

        /// Replays the saved Match Audio decision onto `edits` without profiling or re-solving.
        ///
        /// Non-`.matched` dispositions return `edits` unchanged. `.matched` applies changed fields
        /// from `AudioEdits.Change(before:after:)` and enforces `normalizeLoudness` and `gainDB`,
        /// preserving unrelated fields and remaining strictly idempotent.
        public func replayingSavedDecision(onto edits: AudioEdits) -> AudioEdits {
            guard disposition == .matched else { return edits }
            var updated = edits
            if let change = AudioEdits.Change(before: before, after: after) {
                change.apply(to: &updated)
            }
            updated.normalizeLoudness = after.normalizeLoudness
            updated.gainDB = after.gainDB
            return updated
        }
    }

    public struct ReplayOutcome: Equatable, Sendable {
        public let updatedAudioEdits: [URL: AudioEdits]
        public let matchedTargets: [URL]
        public let changedTargets: [URL]
        public let skippedMissingEntries: [Entry]
        public let unmatchedTargets: [URL]

        public init(
            updatedAudioEdits: [URL: AudioEdits],
            matchedTargets: [URL],
            changedTargets: [URL],
            skippedMissingEntries: [Entry],
            unmatchedTargets: [URL]
        ) {
            self.updatedAudioEdits = updatedAudioEdits
            self.matchedTargets = matchedTargets
            self.changedTargets = changedTargets
            self.skippedMissingEntries = skippedMissingEntries
            self.unmatchedTargets = unmatchedTargets
        }
    }

    public let id: UUID
    public var title: String
    public let mode: AudioMatch.Mode
    public var missingTargetPolicy: MissingTargetPolicy
    public let entries: [Entry]

    public init(
        id: UUID = UUID(),
        title: String = BatchAudioMatch.historyLabel,
        mode: AudioMatch.Mode,
        missingTargetPolicy: MissingTargetPolicy = .fail,
        entries: [Entry]
    ) {
        self.id = id
        self.title = title
        self.mode = mode
        self.missingTargetPolicy = missingTargetPolicy
        self.entries = entries
    }

    public static func capture(
        from transaction: BatchAudioMatch.Transaction,
        id: UUID = UUID(),
        title: String = BatchAudioMatch.historyLabel,
        missingTargetPolicy: MissingTargetPolicy = .fail
    ) throws -> AutomationAudioMatchStep {
        if let failure = transaction.validate() {
            throw failure
        }
        let root = TargetKey.commonRoot(for: transaction.orderedScope)
        let entries = transaction.entries.map { entry in
            let standardized = entry.clip.standardizedFileURL
            let target = TargetKey(
                sourcePath: standardized.path,
                relativePath: TargetKey.relativePath(of: standardized, under: root),
                fileName: standardized.lastPathComponent
            )
            return Entry(
                target: target,
                clipClass: entry.clipClass,
                disposition: entry.disposition,
                isReference: entry.isReference,
                before: entry.before,
                after: entry.after
            )
        }
        let step = AutomationAudioMatchStep(
            id: id,
            title: title,
            mode: transaction.options.mode,
            missingTargetPolicy: missingTargetPolicy,
            entries: entries
        )
        try step.validate()
        return step
    }

    public func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 512 else {
            throw LuttyError.message("The workflow contains an invalid Match Audio step.")
        }
        guard !entries.isEmpty, entries.count <= MediaFiles.limit else {
            throw LuttyError.message("A Match Audio step needs 1 to \(MediaFiles.limit) recorded clips.")
        }
        var seenSourcePaths: Set<String> = []
        seenSourcePaths.reserveCapacity(entries.count)
        var referenceCount = 0

        for entry in entries {
            guard entry.target.sourcePath.hasPrefix("/"),
                  seenSourcePaths.insert(entry.target.sourcePath).inserted else {
                throw LuttyError.message("Match Audio targets in a workflow must have distinct absolute paths.")
            }
            guard !entry.target.relativePath.isEmpty, !entry.target.fileName.isEmpty else {
                throw LuttyError.message("Match Audio targets in a workflow need non-empty relative paths and file names.")
            }
            guard entry.before.isValid, entry.after.isValid else {
                throw LuttyError.message("The workflow contains invalid Match Audio edits.")
            }
            if entry.isReference {
                referenceCount += 1
            }
            if mode == .off {
                guard entry.disposition == .skippedOff, entry.before == entry.after else {
                    throw LuttyError.message("An off-mode Match Audio step must record unchanged skipped entries.")
                }
            } else if entry.clipClass == .silent {
                guard entry.disposition == .skippedSilent, !entry.isReference, entry.before == entry.after else {
                    throw LuttyError.message("A silent Match Audio clip must be recorded as an unchanged skipped non-reference entry.")
                }
            } else if entry.disposition == .referenceUnchanged {
                guard entry.isReference, entry.before == entry.after else {
                    throw LuttyError.message("An unchanged reference Match Audio entry must mark the reference clip with no edit change.")
                }
            } else {
                guard entry.disposition == .matched else {
                    throw LuttyError.message("The workflow contains an inconsistent Match Audio disposition.")
                }
            }
        }

        guard referenceCount <= 1 else {
            throw LuttyError.message("A Match Audio step can name at most one reference clip.")
        }
    }

    public func replay(onto audioEdits: [URL: AudioEdits], orderedTargets: [URL]) throws -> ReplayOutcome {
        try validate()
        let validated = try Self.validateReplayInputs(audioEdits: audioEdits, orderedTargets: orderedTargets)
        let standardizedTargets = validated.standardizedTargets
        let resolvedEdits = validated.resolvedEdits

        let replayRoot = TargetKey.commonRoot(for: standardizedTargets)
        let targetRelPaths = standardizedTargets.map { TargetKey.relativePath(of: $0, under: replayRoot) }
        let targetFileNames = standardizedTargets.map(\.lastPathComponent)

        var entryRelCount: [String: Int] = [:]
        var entryFileNameCount: [String: Int] = [:]
        for entry in entries {
            entryRelCount[entry.target.relativePath, default: 0] += 1
            entryFileNameCount[entry.target.fileName, default: 0] += 1
        }
        var targetRelCount: [String: Int] = [:]
        var targetFileNameCount: [String: Int] = [:]
        for index in standardizedTargets.indices {
            targetRelCount[targetRelPaths[index], default: 0] += 1
            targetFileNameCount[targetFileNames[index], default: 0] += 1
        }

        var matchedEntryForTarget: [Int: Int] = [:]
        var matchedTargetForEntry: [Int: Int] = [:]

        // Tier 1: Exact standardized absolute path.
        var targetIndexBySourcePath: [String: Int] = [:]
        targetIndexBySourcePath.reserveCapacity(standardizedTargets.count)
        for (index, target) in standardizedTargets.enumerated() {
            targetIndexBySourcePath[target.path] = index
        }
        for (entryIndex, entry) in entries.enumerated() {
            if let targetIndex = targetIndexBySourcePath[entry.target.sourcePath] {
                matchedEntryForTarget[targetIndex] = entryIndex
                matchedTargetForEntry[entryIndex] = targetIndex
            }
        }

        // Tier 2: Unique relative path across all recorded entries and replay targets.
        var unmatchedTargetsByRel: [String: [Int]] = [:]
        for targetIndex in standardizedTargets.indices where matchedEntryForTarget[targetIndex] == nil {
            unmatchedTargetsByRel[targetRelPaths[targetIndex], default: []].append(targetIndex)
        }
        for (entryIndex, entry) in entries.enumerated() where matchedTargetForEntry[entryIndex] == nil {
            let rel = entry.target.relativePath
            guard let candidates = unmatchedTargetsByRel[rel], !candidates.isEmpty else { continue }
            if (entryRelCount[rel] ?? 0) > 1 || (targetRelCount[rel] ?? 0) > 1 {
                throw LuttyError.message("Ambiguous Match Audio target relative path: \(rel).")
            }
            let targetIndex = candidates[0]
            matchedEntryForTarget[targetIndex] = entryIndex
            matchedTargetForEntry[entryIndex] = targetIndex
        }

        // Tier 3: Unique basename across all recorded entries and replay targets.
        var unmatchedTargetsByFileName: [String: [Int]] = [:]
        for targetIndex in standardizedTargets.indices where matchedEntryForTarget[targetIndex] == nil {
            unmatchedTargetsByFileName[targetFileNames[targetIndex], default: []].append(targetIndex)
        }
        for (entryIndex, entry) in entries.enumerated() where matchedTargetForEntry[entryIndex] == nil {
            let name = entry.target.fileName
            guard let candidates = unmatchedTargetsByFileName[name], !candidates.isEmpty else { continue }
            if (entryFileNameCount[name] ?? 0) > 1 || (targetFileNameCount[name] ?? 0) > 1 {
                throw LuttyError.message("Ambiguous Match Audio target file name: \(name).")
            }
            let targetIndex = candidates[0]
            matchedEntryForTarget[targetIndex] = entryIndex
            matchedTargetForEntry[entryIndex] = targetIndex
        }

        let skippedMissingEntries: [Entry] = entries.enumerated().compactMap { index, entry in
            matchedTargetForEntry[index] == nil ? entry : nil
        }
        let unmatchedTargets: [URL] = standardizedTargets.enumerated().compactMap { index, target in
            matchedEntryForTarget[index] == nil ? target : nil
        }
        let matchedTargets: [URL] = standardizedTargets.enumerated().compactMap { index, target in
            matchedEntryForTarget[index] != nil ? target : nil
        }

        if missingTargetPolicy == .fail, !skippedMissingEntries.isEmpty || !unmatchedTargets.isEmpty {
            var details: [String] = []
            if !skippedMissingEntries.isEmpty {
                let missingNames = skippedMissingEntries.map(\.target.relativePath).joined(separator: ", ")
                details.append("missing recorded clip(s): \(missingNames)")
            }
            if !unmatchedTargets.isEmpty {
                let extraNames = unmatchedTargets.map(\.lastPathComponent).joined(separator: ", ")
                details.append("unmatched replay clip(s): \(extraNames)")
            }
            throw LuttyError.message("Match Audio targets did not match: \(details.joined(separator: "; ")).")
        }

        var updatedAudioEdits = audioEdits
        var changedTargets: [URL] = []
        for targetIndex in standardizedTargets.indices {
            guard let entryIndex = matchedEntryForTarget[targetIndex] else { continue }
            let target = standardizedTargets[targetIndex]
            guard let resolved = resolvedEdits[target] else { continue }
            let replayed = entries[entryIndex].replayingSavedDecision(onto: resolved.value)
            guard replayed.isValid else {
                throw LuttyError.message("Replayed Match Audio edits are invalid for clip: \(target.lastPathComponent).")
            }
            if replayed != resolved.value {
                updatedAudioEdits[resolved.originalKey] = replayed
                changedTargets.append(target)
            }
        }

        return ReplayOutcome(
            updatedAudioEdits: updatedAudioEdits,
            matchedTargets: matchedTargets,
            changedTargets: changedTargets,
            skippedMissingEntries: skippedMissingEntries,
            unmatchedTargets: unmatchedTargets
        )
    }

    fileprivate struct ValidatedReplayInputs {
        let standardizedTargets: [URL]
        let resolvedEdits: [URL: (originalKey: URL, value: AudioEdits)]
    }

    fileprivate static func validateReplayInputs(
        audioEdits: [URL: AudioEdits],
        orderedTargets: [URL]
    ) throws -> ValidatedReplayInputs {
        guard !orderedTargets.isEmpty else {
            throw LuttyError.message("Select at least one clip to replay Match Audio.")
        }
        var standardizedTargets: [URL] = []
        standardizedTargets.reserveCapacity(orderedTargets.count)
        var seenPaths: Set<String> = []
        seenPaths.reserveCapacity(orderedTargets.count)
        for url in orderedTargets {
            guard url.isFileURL else {
                throw LuttyError.message("Replay target is not a valid local file URL: \(url.absoluteString).")
            }
            let standardized = url.standardizedFileURL
            guard seenPaths.insert(standardized.path).inserted else {
                throw LuttyError.message("Duplicate clip in Match Audio replay targets: \(standardized.lastPathComponent).")
            }
            standardizedTargets.append(standardized)
        }

        let targetSet = Set(standardizedTargets)
        var resolvedEdits: [URL: (originalKey: URL, value: AudioEdits)] = [:]
        resolvedEdits.reserveCapacity(standardizedTargets.count)
        for (rawKey, edits) in audioEdits {
            guard rawKey.isFileURL else { continue }
            let standardized = rawKey.standardizedFileURL
            guard targetSet.contains(standardized) else { continue }
            guard resolvedEdits[standardized] == nil else {
                throw LuttyError.message("Conflicting duplicate audio edit entries for clip: \(standardized.lastPathComponent).")
            }
            resolvedEdits[standardized] = (originalKey: rawKey, value: edits)
        }

        for target in standardizedTargets {
            guard let resolved = resolvedEdits[target] else {
                throw LuttyError.message("Audio edits are missing for clip: \(target.lastPathComponent).")
            }
            guard resolved.value.isValid else {
                throw LuttyError.message("Audio edits are invalid for clip: \(target.lastPathComponent).")
            }
        }

        return ValidatedReplayInputs(standardizedTargets: standardizedTargets, resolvedEdits: resolvedEdits)
    }
}

// MARK: - Workflows

extension AutomationWorkflow {
    public var hasAudioMatchSteps: Bool { !audioMatch.isEmpty }

    /// Replays this workflow's set-level Match Audio steps sequentially onto `audioEdits` for `orderedTargets`.
    public func applyingAudioMatch(
        to audioEdits: [URL: AudioEdits],
        orderedTargets: [URL]
    ) throws -> AutomationAudioMatchStep.ReplayOutcome {
        try validate()
        let initial = try AutomationAudioMatchStep.validateReplayInputs(
            audioEdits: audioEdits,
            orderedTargets: orderedTargets
        )
        if audioMatch.isEmpty {
            return AutomationAudioMatchStep.ReplayOutcome(
                updatedAudioEdits: audioEdits,
                matchedTargets: [],
                changedTargets: [],
                skippedMissingEntries: [],
                unmatchedTargets: initial.standardizedTargets
            )
        }

        var currentEdits = audioEdits
        var matchedSet: Set<URL> = []
        var skippedMissingEntries: [AutomationAudioMatchStep.Entry] = []

        for (index, step) in audioMatch.enumerated() {
            try Task.checkCancellation()
            let outcome: AutomationAudioMatchStep.ReplayOutcome
            do {
                outcome = try step.replay(onto: currentEdits, orderedTargets: orderedTargets)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw LuttyError.message("Match Audio step \(index + 1) (\(step.title)): \(error.localizedDescription)")
            }
            currentEdits = outcome.updatedAudioEdits
            matchedSet.formUnion(outcome.matchedTargets)
            skippedMissingEntries.append(contentsOf: outcome.skippedMissingEntries)
        }

        let matchedTargets = initial.standardizedTargets.filter { matchedSet.contains($0) }
        let unmatchedTargets = initial.standardizedTargets.filter { !matchedSet.contains($0) }
        let changedTargets = initial.standardizedTargets.filter { target in
            guard let original = initial.resolvedEdits[target] else { return false }
            return currentEdits[original.originalKey] != original.value
        }

        return AutomationAudioMatchStep.ReplayOutcome(
            updatedAudioEdits: currentEdits,
            matchedTargets: matchedTargets,
            changedTargets: changedTargets,
            skippedMissingEntries: skippedMissingEntries,
            unmatchedTargets: unmatchedTargets
        )
    }
}
