import Foundation

/// Loads a list of style files for the library, several at a time and in list order.
package enum StyleFileLoader {
    package struct Outcome: Sendable {
        package let file: URL
        /// The file's revision from before the read, so a concurrent on-disk change is reloaded later.
        package let revision: UnifyFileFingerprint?
        package let result: Result<Cube, any Error>
    }

    /// Outcomes for the files not in `known`, in the order of `files`. A file listed again is skipped once it has
    /// loaded, and tried again if it failed. `shouldContinue` is asked before each file; when it says no, the
    /// outcomes before that file are returned. No load is running when this returns.
    package static func load(_ files: [URL], known: Set<URL>, library: [URL], width: Int = 4,
                             isolation: isolated (any Actor)? = #isolation,
                             while shouldContinue: () async -> Bool) async -> [Outcome] {
        var seen = known
        let unique = files.filter { seen.insert($0).inserted }
        return await withTaskGroup(of: (Int, Outcome).self) { group in
            var outcomes: [Outcome] = []
            var loaded = known
            var firstTries: Set<URL> = []
            var finished: [Int: Outcome] = [:]
            var started = 0
            for file in files where !loaded.contains(file) {
                guard await shouldContinue() else { break }
                let outcome: Outcome
                if firstTries.insert(file).inserted {
                    let position = firstTries.count - 1
                    while started < unique.count, started < position + width {
                        let index = started
                        let next = unique[index]
                        group.addTask { (index, await attempt(next, library: library)) }
                        started += 1
                    }
                    while finished[position] == nil, let (index, result) = await group.next() {
                        finished[index] = result
                    }
                    guard let result = finished.removeValue(forKey: position) else { break }
                    outcome = result
                } else {
                    outcome = await attempt(file, library: library)
                }
                if case .success = outcome.result { loaded.insert(file) }
                outcomes.append(outcome)
            }
            group.cancelAll()
            return outcomes
        }
    }

    private static func attempt(_ file: URL, library: [URL]) async -> Outcome {
        let revision = UnifyFileFingerprint.resolved(file)
        do {
            return Outcome(file: file, revision: revision, result: .success(try await Cube.load(file: file, library: library)))
        } catch {
            return Outcome(file: file, revision: revision, result: .failure(error))
        }
    }
}
