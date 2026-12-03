import Foundation
import LuttyCore
import SwiftUI

typealias TutorialExample = TutorialExampleKind

enum TutorialArea: Hashable {
    case rail, inspector, preview
}

enum TutorialTarget: Hashable {
    case tab(Page)
    case example(TutorialExample)
    case play, scrub, split
    case style(StockLook)
    case crop(FrameCrop)
    case applyCrop
    case preset(ExportTarget)
    case exportScope, export

    var area: TutorialArea {
        switch self {
        case .tab: .rail
        case .play, .scrub, .split: .preview
        default: .inspector
        }
    }
}

extension TutorialTarget {
    var action: TutorialAction {
        switch self {
        case .tab(let page): .init(.tab, page.automationName)
        case .example(let kind): .init(.example, kind.rawValue)
        case .play: .init(.play)
        case .scrub: .init(.scrub)
        case .split: .init(.split)
        case .style(let look): .init(.style, look.rawValue)
        case .crop(let crop): .init(.crop, crop.rawValue)
        case .applyCrop: .init(.applyCrop)
        case .preset(let preset): .init(.preset, preset.rawValue)
        case .exportScope: .init(.exportScope)
        case .export: .init(.export)
        }
    }

    init?(_ action: TutorialAction) {
        let value = action.value ?? ""
        switch action.kind {
        case .tab:
            guard let page = Page.allCases.first(where: { $0.automationName == value }) else { return nil }
            self = .tab(page)
        case .example:
            guard let kind = TutorialExample(rawValue: value) else { return nil }
            self = .example(kind)
        case .play: self = .play
        case .scrub: self = .scrub
        case .split: self = .split
        case .style:
            guard let stock = StockLook(rawValue: value) else { return nil }
            self = .style(stock)
        case .crop:
            guard let crop = FrameCrop(rawValue: value) else { return nil }
            self = .crop(crop)
        case .applyCrop: self = .applyCrop
        case .preset:
            guard let preset = ExportTarget(rawValue: value) else { return nil }
            self = .preset(preset)
        case .exportScope: self = .exportScope
        case .export: self = .export
        }
    }
}

extension TutorialStep {
    var target: TutorialTarget? { TutorialTarget(action) }
    var page: Page? { Page.allCases.first { $0.automationName == requiredPage } }
}

@MainActor
final class GuidedTutorials: ObservableObject {
    struct Run {
        let guide: TutorialGuide
        let steps: [TutorialStep]
        var index = 0
        var source: URL?
        var pendingExport: UUID?
        var exportError: String?

        var step: TutorialStep { steps[index] }
    }

    struct Completion: Identifiable {
        let id = UUID()
        let guide: TutorialGuide
        let output: URL
    }

    @Published private(set) var run: Run?
    @Published private(set) var completion: Completion?
    @Published private(set) var scrollRequest = 0

    var expected: TutorialTarget? { run?.step.target }

    func begin(_ guide: TutorialGuide) {
        completion = nil
        run = Run(guide: guide, steps: guide.steps)
    }

    func perform(_ target: TutorialTarget, source: URL? = nil) {
        guard var current = run else { return }
        let next = current.guide.index(after: current.index, event: target.action)
        guard next > current.index, next < current.steps.count else { return }
        if case .example = target {
            guard let source else { return }
            current.source = source
        }
        current.index = next
        run = current
    }

    func exportQueued(_ job: AppExportJob) {
        guard run?.step.target == .export, run?.source == job.source else { return }
        run?.pendingExport = job.id
        run?.exportError = nil
    }

    func exportFailed(_ message: String) {
        guard run?.step.target == .export else { return }
        run?.pendingExport = nil
        run?.exportError = message
    }

    func checkExport(_ job: AppExportJob) {
        guard let current = run, current.pendingExport == job.id else { return }
        switch job.status {
        case .done:
            completion = Completion(guide: current.guide, output: job.destination)
            run = nil
        case .failed, .cancelled:
            exportFailed(job.error ?? (job.status == .cancelled ? "The export was cancelled. Click Export to try again." : "The export failed. Check the destination and try again."))
        case .waiting, .rendering:
            break
        }
    }

    func focusTarget() { scrollRequest += 1 }

    func cancel() { run = nil }
}
