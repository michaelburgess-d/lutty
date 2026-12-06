import CoreGraphics
import Foundation
import LuttyCore

enum Screenshot {
    static func capture(_ command: Invocation) async throws -> [String: Any] {
        let app = URL(fileURLWithPath: WorkspaceState.path(command["app"] ?? "dist/Lutty.app"))
        guard let executable = Bundle(url: app)?.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw CLIError.failed("E_SCREENSHOT", "Build Lutty.app or provide its path with --app.")
        }
        let fullscreen = command["preview-fullscreen"] != nil
        let cleanup = command["cleanup"] != nil
        let tutorial = try command["tutorial"].map { guide in
            try command.choice(guide, from: TutorialGuide.allCases.map(\.rawValue), label: "tutorial")
        }
        let generationMode = try command["generation-mode"].map { mode in
            // Old screenshot scripts still open the native Image composer for SVG.
            try command.choice(mode.lowercased() == "svg" ? "image" : mode,
                               from: ["video", "image"], label: "generation mode")
        }
        guard [fullscreen, cleanup, tutorial != nil, generationMode != nil].filter({ $0 }).count <= 1 else {
            throw CLIError.usage("Choose one screenshot mode.")
        }
        if (fullscreen || cleanup) && command["file"] == nil {
            throw CLIError.usage("Provide --file to capture focused preview or cleanup.")
        }
        let textPreset = try command["text-preset"].map { preset in
            try command.choice(preset, from: TextPreset.allCases.map(\.rawValue), label: "text preset")
        }
        if textPreset != nil && (tutorial != nil || fullscreen) {
            throw CLIError.usage("Choose one screenshot mode.")
        }
        if textPreset != nil && command["file"] == nil {
            throw CLIError.usage("Provide --file to capture a text layer.")
        }
        let requestedPage = if tutorial != nil { "help" } else if cleanup || generationMode != nil { "generation" }
            else if textPreset != nil { command["page"] ?? "text" }
            else { command["page"] ?? (fullscreen ? "media" : "looks") }
        let page = try command.choice(WorkspaceState.ViewState.page(named: requestedPage),
                                      from: WorkspaceState.ViewState.pages, label: "page")
        let section = try command["section"].map {
            try command.choice($0.lowercased(), from: WorkspaceState.ViewState.recordSections, label: "section")
        }
        if section != nil && page != "record" {
            throw CLIError.usage("--section is only supported with --page record.")
        }
        if fullscreen && !WorkspaceState.ViewState.editorPages.contains(page) {
            throw CLIError.usage("Full-screen preview requires an editor page.")
        }
        if textPreset != nil && !WorkspaceState.ViewState.editorPages.contains(page) {
            throw CLIError.usage("Text layer capture requires an editor page.")
        }
        let time = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        if let file = command["file"] {
            let url = URL(fileURLWithPath: WorkspaceState.path(file))
            guard MediaFiles.isMedia(url), FileManager.default.fileExists(atPath: url.path) else {
                throw CLIError.failed("E_MEDIA", "Provide a readable photo or video for capture.")
            }
            if time != nil, !GradeEngine.isVideo(url) { throw CLIError.usage("--time requires a video.") }
        }
        if let look = command["look"] { _ = try Cube(file: URL(fileURLWithPath: look)) }
        let side: LayoutSide
        if let rawSide = command["side"] {
            let chosen = try command.choice(rawSide.lowercased(), from: LayoutSide.allCases.map(\.rawValue), label: "side")
            side = LayoutSide(rawValue: chosen) ?? .right
        } else if let storedSide = SettingsStore.shared.string(for: "appearance.layout.side").flatMap(LayoutSide.init(rawValue:)) {
            side = storedSide
        } else {
            side = .right
        }
        let mode = try command.choice(command["backend"] ?? "auto",
                                      from: ["auto", "content", "window"], label: "backend")
        let allowed = mode == "content" ? false : CGPreflightScreenCaptureAccess()
        let backend = mode == "auto" ? (allowed ? "window" : "content") : mode
        if backend == "window", !allowed {
            throw CLIError.failed("E_SCREENSHOT", "Window capture requires Screen Recording access. Use --backend content.")
        }
        let output = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        guard output.pathExtension.lowercased() == "png" else { throw CLIError.usage("Screenshot output uses .png.") }
        try Render.requireNewFile(output)

        let temporaryCapture = FileManager.default.temporaryDirectory.appending(path: "capture.png")
        let scratch = try ExportStaging(beside: temporaryCapture, prefix: "LuttyCapture-")
        defer { scratch.finish() }
        let receipt = scratch.url.appending(path: "window.txt")
        let capture = scratch.url.appending(path: "capture.png")
        let application = Process()
        application.executableURL = executable
        application.arguments = ["--capture-receipt", receipt.path, "--capture-page", page, "--capture-side", side.rawValue]
        if let section { application.arguments?.append(contentsOf: ["--capture-section", section]) }
        for flag in ["file", "look"] {
            if let value = command[flag] { application.arguments?.append(contentsOf: ["--capture-" + flag, WorkspaceState.path(value)]) }
        }
        if let time { application.arguments?.append(contentsOf: ["--capture-time", String(time)]) }
        if fullscreen { application.arguments?.append("--capture-preview-fullscreen") }
        if cleanup { application.arguments?.append("--capture-cleanup") }
        if let tutorial { application.arguments?.append(contentsOf: ["--capture-tutorial", tutorial]) }
        if let generationMode { application.arguments?.append(contentsOf: ["--capture-generation-mode", generationMode]) }
        if let textPreset { application.arguments?.append(contentsOf: ["--capture-text-preset", textPreset]) }
        if backend == "content" { application.arguments?.append(contentsOf: ["--capture-content", capture.path]) }
        application.standardOutput = FileHandle.nullDevice
        application.standardError = FileHandle.nullDevice
        try application.run()
        defer { if application.isRunning { application.terminate() } }

        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        var window: UInt32?
        // The app writes a window number, or "error: <reason>" when it cannot capture faithfully and quits.
        func readReceipt() throws -> UInt32? {
            guard let text = try? String(contentsOf: receipt, encoding: .utf8) else { return nil }
            try scratch.recordWritten(receipt)
            if text.hasPrefix("error: ") { throw CLIError.failed("E_SCREENSHOT", String(text.dropFirst(7))) }
            return UInt32(text).flatMap { $0 > 0 ? $0 : nil }
        }
        while application.isRunning && ContinuousClock.now < deadline {
            if let id = try readReceipt() {
                window = id
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        if window == nil { window = try readReceipt() }
        guard let window else {
            throw CLIError.failed("E_SCREENSHOT", "The app did not report a rendered window. Check the input and GUI session.")
        }

        if backend == "window" {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-T0", "-l\(window)", capture.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw CLIError.failed("E_SCREENSHOT", "macOS could not capture the window. Use --backend content or grant Screen Recording access.")
            }
        }
        guard (try? capture.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0 else {
            throw CLIError.failed("E_SCREENSHOT", "The app produced no screenshot pixels.")
        }
        try scratch.recordWritten(capture)
        try Render.withNewOutput(output) { try scratch.publish(capture, to: output) }
        var result: [String: Any] = ["output": output.path, "page": page, "window": window, "backend": backend,
                                    "previewMode": fullscreen ? "fullscreen" : "editor", "cleanup": cleanup,
                                    "side": side.rawValue]
        if let section { result["section"] = section }
        else if page == "record" { result["section"] = "capture" }
        if let tutorial { result["tutorial"] = tutorial }
        if let generationMode { result["generationMode"] = generationMode }
        if let textPreset { result["textPreset"] = textPreset }
        return result
    }
}
