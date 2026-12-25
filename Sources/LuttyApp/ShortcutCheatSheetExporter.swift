import Foundation
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyRecord

extension ShortcutScope {
    /// Human-readable scope badge shown in Settings › Shortcuts and exported cheat sheets (`UX-123`).
    var settingsBadgeTitle: String {
        switch self {
        case .global: "Everywhere"
        case .asset: "Selected File"
        case .media: "Media"
        case .cull: "Cull"
        case .collection: "Collections"
        case .browser: "Media Tray"
        case .grid: "Media Grid"
        case .picture: "TouchUp & Frame"
        case .crop: "Crop Editing"
        case .retouch: "Retouch"
        case .brush: "Brush & Retouch"
        case .marks: "Media & Batch"
        case .styles: "Styles"
        case .audio: "Audio"
        case .text: "Text"
        case .batch: "Batch"
        case .export: "Export"
        case .playback: "Playback"
        case .timeline: "Timeline"
        case .video: "Video"
        case .timelineSelection: "Timeline Selection"
        case .overlaySelection: "Selected Text"
        case .momentSelection: "Selected Moment"
        case .generation: "AI Generation"
        case .record: "Record"
        case .composite: "Composite"
        }
    }
}

/// Generates a clean, printable HTML keyboard shortcut cheat sheet from the active `ShortcutProfile` (`UX-123`).
enum ShortcutCheatSheetExporter {
    static func html(
        profile: ShortcutProfile,
        globalCues: RecordGlobalCueProfile? = nil,
        assignedOnly: Bool = true
    ) -> String {
        var sectionsHTML: [String] = []

        for group in ShortcutAction.Group.allCases {
            let actions = ShortcutAction.allCases.filter { action in
                guard action.group == group else { return false }
                if assignedOnly {
                    return !profile.bindings(for: action).isEmpty
                }
                return true
            }
            guard !actions.isEmpty else { continue }

            var rowsHTML: [String] = []
            for action in actions {
                let bindings = profile.bindings(for: action)
                let keysMarkup: String
                if bindings.isEmpty {
                    let text = profile.overrides[action.rawValue] == nil ? "Unassigned" : "Off"
                    keysMarkup = "<span class=\"unassigned\">\(escape(text))</span>"
                } else {
                    keysMarkup = bindings.map { "<kbd>\(escape($0.display))</kbd>" }.joined(separator: " <span class=\"sep\">/</span> ")
                }
                rowsHTML.append("""
                <tr>
                    <td class="action">\(escape(action.title))</td>
                    <td class="scope"><span class="badge">\(escape(action.scope.settingsBadgeTitle))</span></td>
                    <td class="keys">\(keysMarkup)</td>
                </tr>
                """)
            }

            sectionsHTML.append("""
            <section class="group">
                <h2>\(escape(group.rawValue))</h2>
                <table>
                    <thead>
                        <tr><th>Action</th><th>Scope</th><th class="keys-head">Shortcut</th></tr>
                    </thead>
                    <tbody>
                        \(rowsHTML.joined(separator: "\n"))
                    </tbody>
                </table>
            </section>
            """)
        }

        var places: [String] = []
        for title in FixedKey.allCases.map(\.place.title) where !places.contains(title) { places.append(title) }
        let fixedRows = places.flatMap { place in
            FixedKey.allCases.filter { $0.place.title == place }.map { key in
                let keys = key.chords.map { "<kbd>\(escape($0.display))</kbd>" }.joined(separator: " <span class=\"sep\">/</span> ")
                return """
                <tr>
                    <td class="action">\(escape(key.title))</td>
                    <td class="scope"><span class="badge">\(escape(place))</span></td>
                    <td class="keys">\(keys)</td>
                </tr>
                """
            }
        }
        sectionsHTML.append("""
        <section class="group">
            <h2>Keys That Can’t Be Changed</h2>
            <table>
                <thead>
                    <tr><th>Action</th><th>Where</th><th class="keys-head">Key</th></tr>
                </thead>
                <tbody>
                    \(fixedRows.joined(separator: "\n"))
                </tbody>
            </table>
        </section>
        """)

        if let globalCues, globalCues.enabled {
            let cueRows = RecordCueAction.allCases.compactMap { action -> String? in
                guard let chord = globalCues.binding(for: action) else { return nil }
                return """
                <tr>
                    <td class="action">\(escape(action.title))</td>
                    <td class="scope"><span class="badge">Global (Recording)</span></td>
                    <td class="keys"><kbd>\(escape(chord.display))</kbd></td>
                </tr>
                """
            }
            if !cueRows.isEmpty {
                sectionsHTML.append("""
                <section class="group">
                    <h2>Global Recording Cues</h2>
                    <table>
                        <thead>
                            <tr><th>Cue</th><th>Scope</th><th class="keys-head">Hot Key</th></tr>
                        </thead>
                        <tbody>
                            \(cueRows.joined(separator: "\n"))
                        </tbody>
                    </table>
                </section>
                """)
            }
        }

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .none
        let generatedDate = dateFormatter.string(from: Date())
        let note = "\(assignedOnly ? "Assigned shortcuts" : "All shortcuts") · Generated \(generatedDate)"

        return """
        <!doctype html>
        <html lang="en-GB">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Lutty Keyboard Shortcuts</title>
        <style>
            :root {
                color-scheme: light dark;
                --bg: #ffffff;
                --fg: #111318;
                --muted: #5a6170;
                --border: #dfe3ea;
                --card: #f6f7fa;
                --kbd-bg: #eef1f6;
                --kbd-border: #cfd5e0;
            }
            @media (prefers-color-scheme: dark) {
                :root {
                    --bg: #0c0d10;
                    --fg: #f0f1f3;
                    --muted: #a6acb8;
                    --border: #2a2d35;
                    --card: #15171c;
                    --kbd-bg: #1e2129;
                    --kbd-border: #3a3f4b;
                }
            }
            * { box-sizing: border-box; }
            body {
                margin: 0;
                padding: 28px 32px;
                font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
                font-size: 13px;
                line-height: 1.45;
                background: var(--bg);
                color: var(--fg);
            }
            header {
                margin-bottom: 20px;
                padding-bottom: 12px;
                border-bottom: 1px solid var(--border);
                display: flex;
                justify-content: space-between;
                align-items: baseline;
                flex-wrap: wrap;
                gap: 8px;
            }
            h1 { margin: 0; font-size: 20px; font-weight: 600; }
            .meta { color: var(--muted); font-size: 12px; }
            main {
                column-count: 2;
                column-gap: 24px;
            }
            @media (max-width: 760px) { main { column-count: 1; } }
            section.group {
                break-inside: avoid;
                margin: 0 0 18px 0;
                padding: 12px 14px;
                border: 1px solid var(--border);
                border-radius: 8px;
                background: var(--card);
            }
            h2 {
                margin: 0 0 8px 0;
                font-size: 14px;
                font-weight: 600;
            }
            table {
                width: 100%;
                border-collapse: collapse;
            }
            th {
                text-align: left;
                font-size: 11px;
                font-weight: 600;
                color: var(--muted);
                padding: 0 4px 6px 0;
                border-bottom: 1px solid var(--border);
            }
            th.keys-head { text-align: right; }
            td {
                padding: 5px 4px 5px 0;
                border-bottom: 1px solid var(--border);
                vertical-align: middle;
            }
            tr:last-child td { border-bottom: none; }
            td.action { font-weight: 500; }
            td.scope { white-space: nowrap; }
            td.keys { text-align: right; white-space: nowrap; }
            .badge {
                display: inline-block;
                font-size: 11px;
                color: var(--muted);
                padding: 1px 6px;
                border: 1px solid var(--border);
                border-radius: 4px;
            }
            kbd {
                display: inline-block;
                font-family: ui-monospace, "SF Mono", Menlo, monospace;
                font-size: 12px;
                padding: 1px 6px;
                border-radius: 4px;
                background: var(--kbd-bg);
                border: 1px solid var(--kbd-border);
            }
            .sep, .unassigned { color: var(--muted); font-size: 11px; }
            @media print {
                :root {
                    --bg: #ffffff;
                    --fg: #111318;
                    --muted: #5a6170;
                    --border: #d5dae3;
                    --card: #ffffff;
                    --kbd-bg: #f2f4f8;
                    --kbd-border: #c5ccd8;
                }
                body { padding: 0; font-size: 11px; }
                main { column-count: 2; column-gap: 16px; }
            }
        </style>
        </head>
        <body>
        <header>
            <h1>Lutty Keyboard Shortcuts</h1>
            <div class="meta">\(escape(note))</div>
        </header>
        <main>
        \(sectionsHTML.joined(separator: "\n"))
        </main>
        </body>
        </html>
        """
    }

    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

/// SwiftUI `FileDocument` wrapper for exporting the printable HTML keyboard cheat sheet (`UX-123`).
struct ShortcutCheatSheetDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.html] }

    let html: String

    init(profile: ShortcutProfile, globalCues: RecordGlobalCueProfile? = nil, assignedOnly: Bool = true) {
        self.html = ShortcutCheatSheetExporter.html(
            profile: profile,
            globalCues: globalCues,
            assignedOnly: assignedOnly
        )
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.html = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(html.utf8))
    }
}
