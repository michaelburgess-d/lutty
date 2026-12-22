import Foundation
import Testing
@testable import LuttyCore

/// The list order, position lookups and version tiles, checked against the plain versions they replaced.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LibraryListingTests {
    /// Names repeat across folders, as they do on cards from two cameras.
    private let files: [URL] = (0..<60).map { index in
        URL(fileURLWithPath: "/shoot/\(["b", "a", "c"][index % 3])/IMG_\(index * 7 % 20).\(index % 2 == 0 ? "JPG" : "mov")")
    }

    private var dates: [URL: Date] {
        Dictionary(uniqueKeysWithValues: files.enumerated().compactMap { index, url -> (URL, Date)? in
            index % 5 == 0 ? nil : (url, Date(timeIntervalSinceReferenceDate: Double(index % 4)))
        })
    }

    private func oldOrder(_ urls: [URL], modified: [URL: Date]?) -> [URL] {
        urls.sorted { left, right in
            if let modified {
                let a = modified[left] ?? .distantPast, b = modified[right] ?? .distantPast
                if a != b { return a > b }
            }
            return left.lastPathComponent.localizedStandardCompare(right.lastPathComponent) == .orderedAscending
        }
    }

    @Test func scanOrderMatchesTheOldSortIncludingEqualNames() {
        #expect(LibraryListing.scanOrder(files) == oldOrder(files, modified: nil))
        #expect(LibraryListing.scanOrder(files, modified: dates) == oldOrder(files, modified: dates))
        #expect(LibraryListing.scanOrder([]).isEmpty)
    }

    @Test func filteringTheSortedListEqualsSortingTheFilteredList() {
        let filters: [(URL) -> Bool] = [
            { $0.pathExtension == "mov" }, { $0.path.contains("/a/") }, { $0.lastPathComponent.contains("1") },
        ]
        for modified in [nil, dates] {
            let all = LibraryListing.scanOrder(files, modified: modified)
            for filter in filters {
                #expect(all.filter(filter) == oldOrder(files.filter(filter), modified: modified))
            }
        }
    }

    @Test func positionsAreTheFirstOnesAndFollowTheList() {
        var cache = ListPositionCache<String>(limit: 2)
        #expect(cache.positions(in: ["a", "b", "a"]) == ["a": 0, "b": 1])
        #expect(cache.positions(in: ["b", "a"]) == ["b": 0, "a": 1])
        #expect(cache.positions(in: ["c"]) == ["c": 0])
        #expect(cache.positions(in: ["a", "b", "a"]) == ["a": 0, "b": 1])
        #expect(cache.positions(in: []).isEmpty)
    }

    @Test func hiddenCountMatchesTheListVersion() {
        let shown = ["a", "b", "c"]
        let positions = ["a": 0, "b": 1, "c": 2]
        for selection: Set<String> in [[], ["a"], ["a", "x"], ["x", "y"], ["a", "b", "c", "x"]] {
            #expect(LibrarySelection.hiddenCount(selection, isShown: { positions[$0] != nil })
                    == LibrarySelection.hiddenCount(selection, shown: shown))
        }
    }

    @Test func anEmptyMarkTableReadsUnmarked() {
        var table = MediaMarkTable()
        let file = URL(fileURLWithPath: "/shoot/a/../b/one.mov")
        #expect(table.mark(for: file) == .unmarked)
        #expect(table.mark(forPath: file.path) == .unmarked)
        _ = table.applyMarks([file: .pick])
        #expect(table.mark(for: URL(fileURLWithPath: "/shoot/b/one.mov")) == .pick)
        _ = table.applyMarks([file: .unmarked])
        #expect(table.mark(for: file) == .unmarked)
    }

    @Test func versionTilesMatchTheOldAlgorithm() {
        let order = ["/v/one.mov", "/v/two.mov", "/v/x/../two.mov", "/v/keep.mov", "/v/three.mov", "/v/one.mov",
                     "/v/lone.mov"].map { URL(fileURLWithPath: $0) }
        let stacks = [
            MediaVersions.Stack(keeper: "/v/keep.mov", members: [
                .init(file: "/v/two.mov", relation: .duplicateCandidate),
                .init(file: "/v/hidden.mov", relation: .trimCandidate),
                .init(file: "/v/one.mov", relation: .trim),
            ]),
            MediaVersions.Stack(keeper: "/v/gone.mov", members: [.init(file: "/v/lone.mov", relation: .trimCandidate)]),
            MediaVersions.Stack(keeper: "/v/three.mov", members: []),
        ]
        for list in [[], [stacks[2]], stacks] {
            for enabled in [true, false] {
                for expanded: Set<String> in [[], ["/v/keep.mov"]] {
                    #expect(MediaVersions.tiles(order: order, stacks: list, stacksEnabled: enabled, expanded: expanded)
                            == oldTiles(order: order, stacks: list, stacksEnabled: enabled, expanded: expanded))
                }
            }
        }
    }

    /// `MediaVersions.tiles` before paths were read once per file and lists without stacks took a short way.
    private func oldTiles(order: [URL], stacks: [MediaVersions.Stack], stacksEnabled: Bool,
                          expanded: Set<String>) -> [MediaVersionTile] {
        var stackByPath: [String: MediaVersions.Stack] = [:]
        var memberByPath: [String: MediaVersions.Member] = [:]
        for stack in stacks where !stack.members.isEmpty {
            let keeper = MediaVersions.stackKey(stack)
            if stackByPath[keeper] == nil { stackByPath[keeper] = stack }
            for member in stack.members {
                let path = MediaVersions.normalizedPath(member.url)
                if stackByPath[path] == nil { stackByPath[path] = stack }
                if memberByPath[path] == nil { memberByPath[path] = member }
            }
        }
        var positions: [String: Int] = [:]
        var urls: [String: URL] = [:]
        for (index, url) in order.enumerated() {
            let path = MediaVersions.normalizedPath(url)
            if positions[path] == nil {
                positions[path] = index
                urls[path] = url
            }
        }
        var result: [MediaVersionTile] = []
        var emitted: Set<String> = []
        var seen: Set<String> = []
        for url in order {
            let path = MediaVersions.normalizedPath(url)
            guard seen.insert(path).inserted else { continue }
            guard let stack = stackByPath[path] else {
                result.append(MediaVersionTile(url: url))
                continue
            }
            let key = MediaVersions.stackKey(stack)
            let plain = MediaVersionTile(url: url, stackKey: key, member: memberByPath[path], isKeeper: path == key)
            guard stacksEnabled else {
                result.append(plain)
                continue
            }
            guard emitted.insert(key).inserted else { continue }
            let members = [key] + stack.members.map { MediaVersions.normalizedPath($0.url) }
            let visible = Set(members.filter { positions[$0] != nil }).sorted { positions[$0]! < positions[$1]! }
            guard visible.count >= 2 else {
                result.append(plain)
                continue
            }
            let head = visible.contains(key) ? key : visible[0]
            result.append(MediaVersionTile(url: urls[head]!, stackKey: key, memberCount: visible.count,
                                           isStackHead: true, isExpanded: expanded.contains(key),
                                           member: memberByPath[head], isKeeper: head == key))
            seen.formUnion(visible)
            if expanded.contains(key) {
                for member in visible where member != head {
                    result.append(MediaVersionTile(url: urls[member]!, stackKey: key,
                                                   member: memberByPath[member], isKeeper: member == key))
                }
            }
        }
        return result
    }
}
