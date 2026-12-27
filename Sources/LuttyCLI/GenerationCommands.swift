import Foundation
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyGeneration

enum GenerationCommands {
    static func run(_ command: Invocation, workspace: String?) async throws -> Any {
        let environment = ProcessInfo.processInfo.environment
        let id = command.command.id
        let ceiling: Decimal?
        if id == "generate cleanup" {
            ceiling = try command["max-cost-usd"].map(dollars)
        } else if id == "generate submit" {
            guard let amount = command["max-cost-usd"] else {
                throw CLIError.usage("Provide --max-cost-usd to authorize a generation charge.")
            }
            ceiling = try dollars(amount)
        } else {
            ceiling = nil
        }
        if command["import"] != nil, workspace == nil {
            throw CLIError.usage("Provide --workspace FILE to import a generated result.")
        }
        do {
            let directory = environment["LUTTY_GENERATION_DIR"].flatMap { $0.isEmpty ? nil : $0 }
                .map { URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true) }
            let key: String?
            let loadAPIKey: (@Sendable () async throws -> String)?
            switch environment["LUTTY_OPENROUTER_KEY_SOURCE"] ?? "environment" {
            case "environment":
                key = environment["OPENROUTER_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
                loadAPIKey = nil
            case "gopass":
                key = nil
                loadAPIKey = { try await GopassCredential.read() }
            default:
                throw CLIError.usage("Use environment or gopass for LUTTY_OPENROUTER_KEY_SOURCE.")
            }
            let hasKeySource = key != nil || loadAPIKey != nil
            let service = try GenerationService(apiKey: key, directory: directory, loadAPIKey: loadAPIKey)
            switch id {
            case "generate models":
                let value = command["kind"] ?? "image"
                guard let kind = GenerationKind(rawValue: value) else {
                    throw CLIError.usage("Use image, video, or svg for --kind.")
                }
                return ["models": try json(await service.models(kind: kind, refresh: command["refresh"] != nil))]
            case "generate plan", "generate submit":
                let request = try await request(command.arguments[0], workspace: workspace,
                                                defaultDirectory: service.defaultOutputDirectory)
                try refuseHiddenRecordings(in: request, workspace: workspace)
                let quote = try await service.plan(request)
                if let ceiling {
                    let job = try await service.submit(quote, maxCostUSD: ceiling)
                    return try submitResult(job, quote: quote)
                }
                return try publicQuote(quote)
            case "generate cleanup":
                let request = try await cleanupRequest(command, workspace: workspace,
                                                       defaultDirectory: service.defaultOutputDirectory)
                try refuseHiddenRecordings(in: request, workspace: workspace)
                if ceiling != nil, !hasKeySource { throw GenerationError.missingCredential }
                let quote = try await service.plan(request)
                if let ceiling {
                    let job = try await service.submit(quote, maxCostUSD: ceiling)
                    return try submitResult(job, quote: quote)
                }
                var result = try publicQuote(quote)
                result["target"] = command["target"]
                if let duration = quote.request.duration { result["duration"] = duration }
                if let frame = quote.request.references?.first?.videoFrame {
                    result["frameSeconds"] = frame.seconds
                    result["input"] = frame.input.rawValue
                    result["rendering"] = frame.rendering.rawValue
                    if let technicalLUT = frame.technicalLUT { result["technicalLUT"] = technicalLUT.path }
                    if frame.exposure != 0 { result["exposure"] = frame.exposure }
                    if frame.warmth != 0 { result["warmth"] = frame.warmth }
                    if frame.tint != 0 { result["tint"] = frame.tint }
                }
                return result
            case "generate jobs":
                return ["jobs": try json(await service.jobs())]
            case "generate status":
                let jobID = try jobID(command.arguments[0])
                if !hasKeySource {
                    return try json(await service.job(jobID))
                }
                return try json(await service.status(jobID))
            case "generate wait":
                return try json(await service.wait(jobID(command.arguments[0])))
            case "generate download":
                let downloadID = try jobID(command.arguments[0])
                let download = try await service.download(downloadID)
                if let workspace, command["import"] != nil, download.state == .completed {
                    try importResults(download.resultFiles, workspace: workspace)
                }
                return try json(download)
            case "generate budget":
                return try json(await budget(command, service: service))
            case "generate key-status":
                return try json(await service.keyUsage())
            default:
                throw CLIError.usage("Unknown generation command.")
            }
        } catch let error as GopassCredential.Failure {
            throw CLIError.failed("E_GENERATION_KEY", error.localizedDescription)
        } catch let error as GenerationError {
            let code = switch error {
            case .missingCredential: "E_GENERATION_KEY"
            case .budgetExceeded, .uncertainCost, .quoteChanged, .quoteExpired: "E_GENERATION_BUDGET"
            default: "E_GENERATION"
            }
            throw CLIError.failed(code, error.localizedDescription)
        }
    }

    private static func request(_ path: String, workspace: String?, defaultDirectory: URL) async throws -> GenerationRequest {
        let file = URL(fileURLWithPath: WorkspaceState.path(path))
        let data = try FileHandle(forReadingFrom: file)
        defer { try? data.close() }
        let limit = 128 * 1024
        let bytes = try data.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else { throw CLIError.usage("Generation request JSON must be 128 KiB or smaller.") }
        var request: GenerationRequest
        do { request = try JSONDecoder().decode(GenerationRequest.self, from: bytes) }
        catch { throw CLIError.usage("Invalid generation request JSON. See the request fields in Docs/CLI.md.") }
        let folder = file.deletingLastPathComponent()
        // A video frame without "input" uses the default the app opens the clip with (its camera log tag).
        let explicitInputs = Self.referencesWithExplicitInput(bytes)
        var defaulted: [String] = []
        for (index, reference) in (request.references ?? []).enumerated()
            where reference.videoFrame != nil && !explicitInputs.contains(index) {
            defaulted.append(try localURL(reference.file, relativeTo: folder).path)
        }
        if !defaulted.isEmpty { await CameraTagIngest.prepare(defaulted, state: nil) }
        request.references = try request.references?.enumerated().map { index, reference in
            let source = try localURL(reference.file, relativeTo: folder)
            let videoFrame = try reference.videoFrame.map { frame in
                GenerationReference.VideoFrame(
                    seconds: frame.seconds,
                    input: explicitInputs.contains(index) ? frame.input : PreviewMedia.defaultInput(for: source, inherited: nil),
                    rendering: frame.rendering,
                    technicalLUT: try frame.technicalLUT.map { try localURL($0, relativeTo: folder) },
                    exposure: frame.exposure,
                    warmth: frame.warmth,
                    tint: frame.tint
                )
            }
            return GenerationReference(file: source, role: reference.role, videoFrame: videoFrame)
        }
        if let destination = request.outputDirectory {
            request.outputDirectory = try localURL(destination, relativeTo: folder)
        } else {
            request.outputDirectory = try outputFolder(workspace: workspace, defaultDirectory: defaultDirectory)
        }
        return request
    }

    /// Indices of request references whose video frame names an input.
    private static func referencesWithExplicitInput(_ json: Data) -> Set<Int> {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let references = object["references"] as? [Any] else { return [] }
        return Set(references.indices.filter { index in
            ((references[index] as? [String: Any])?["videoFrame"] as? [String: Any])?["input"] != nil
        })
    }

    /// Hide Participants covers people only in what Composite draws, so the recording itself is never sent.
    private static func refuseHiddenRecordings(in request: GenerationRequest, workspace: String?) throws {
        guard let workspace, let files = request.references?.map(\.file), !files.isEmpty,
              let composite = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: WorkspaceState.path(workspace)))
                .compositeProject,
              files.contains(where: { CompositeRegions.coversRawFile($0, in: composite) }) else { return }
        throw CLIError.failed("E_PRIVACY_CHECK", "Hide Participants is on, and this would send the recording itself, with nobody "
            + "covered. Send a picture made with `composite frame`, or turn off Hide Participants.")
    }

    private static func cleanupRequest(_ command: Invocation, workspace: String?,
                                       defaultDirectory: URL) async throws -> GenerationRequest {
        guard let model = command["model"], !model.isEmpty, let target = command["target"] else {
            throw CLIError.usage("Specify --target photo, frame, or clip and --model ID.")
        }
        guard let mode = GenerationCleanupMode(rawValue: command["mode"] ?? "denoise") else {
            throw CLIError.usage("Use --mode denoise, color, or custom.")
        }
        let path = WorkspaceState.path(command.arguments[0])
        let file = URL(fileURLWithPath: path)
        guard (try? file.mediaFile.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw CLIError.usage("Choose an existing local media file.")
        }
        if target != "frame", command["time"] != nil || command["input"] != nil {
            throw CLIError.usage("Use --time and --input with --target frame.")
        }
        let kind: GenerationKind
        let reference: GenerationReference
        switch target {
        case "photo":
            guard GradeEngine.isStill(file) else { throw CLIError.usage("Photo cleanup requires a still image.") }
            kind = .image
            reference = .init(file: file, role: .reference)
        case "frame":
            guard GradeEngine.isVideo(file), let time = command["time"].flatMap(Double.init),
                  time.isFinite, time >= 0 else {
                throw CLIError.usage("Frame cleanup requires a video and --time with nonnegative source seconds.")
            }
            let state: WorkspaceState? = if let workspace { try await WorkspaceLock.acquire(workspace).load() } else { nil }
            await CameraTagIngest.prepare([path], state: state)
            let decision = state?.decision(path)
            // Without --input, the frame uses the workspace input or the default the app opens the clip with.
            let inputName = command["input"] ?? decision?.input ?? PreviewMedia.defaultInput(for: file, inherited: nil).rawValue
            guard let input = InputProfile(cliName: inputName), InputProfile.videoProfiles.contains(input) else {
                let choices = InputProfile.videoProfiles.map(\.cliName).joined(separator: ", ")
                throw CLIError.usage("Enter a video input profile (\(choices)).")
            }
            let matchesWorkspaceInput = decision.flatMap { InputProfile(rawValue: $0.input) } == input
            let rendering: LogRendering = matchesWorkspaceInput
                ? (decision?.rendering.flatMap(LogRendering.init(rawValue:)) ?? .standard) : .standard
            let technicalLUT: URL? = input.isLog && matchesWorkspaceInput
                ? decision?.inputLut.map { URL(fileURLWithPath: $0) } : nil
            let exposure = decision?.picture?.exposure ?? 0
            let warmth = decision?.picture?.warmth ?? 0
            let tint = decision?.picture?.tint ?? 0
            kind = .image
            reference = .init(file: file, role: .reference,
                              videoFrame: .init(seconds: time, input: input, rendering: rendering,
                                                technicalLUT: technicalLUT, exposure: exposure, warmth: warmth,
                                                tint: tint))
        case "clip":
            guard file.pathExtension.lowercased() == "mp4" else {
                throw CLIError.usage("Full-clip cleanup requires an MP4 file.")
            }
            kind = .video
            reference = .init(file: file, role: .sourceVideo)
        default:
            throw CLIError.usage("Use --target photo, frame, or clip.")
        }
        let prompt = command["prompt"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? mode.prompt(for: kind)
        guard !prompt.isEmpty else { throw CLIError.usage("Provide cleanup instructions with --prompt.") }
        return GenerationRequest(modelID: model, kind: kind, prompt: prompt, references: [reference],
                                 stripReferenceMetadata: target != "clip",
                                 outputDirectory: try outputFolder(workspace: workspace, defaultDirectory: defaultDirectory))
    }

    private static func outputFolder(workspace: String?, defaultDirectory: URL) throws -> URL {
        guard let workspace, let project = try WorkspaceLock(workspace).load().folder else { return defaultDirectory }
        return URL(fileURLWithPath: project, isDirectory: true).appending(path: "generated")
    }

    private static func localURL(_ url: URL, relativeTo directory: URL) throws -> URL {
        if url.isFileURL, url.host() == nil || url.host() == "" || url.host() == "localhost" {
            return url.standardizedFileURL
        }
        guard url.scheme == nil, url.host() == nil, url.query() == nil, url.fragment() == nil,
              !url.path().isEmpty else {
            throw CLIError.usage("Generation references and destinations must be local file paths.")
        }
        let path = url.path(percentEncoded: false)
        return URL(fileURLWithPath: path, relativeTo: directory).standardizedFileURL
    }

    private static func publicQuote(_ quote: GenerationQuote) throws -> [String: Any] {
        var warnings = quote.warnings
        if let warning = metadataWarning(for: quote),
           !warnings.contains(where: { $0.localizedCaseInsensitiveContains("metadata") }) {
            warnings.append(warning)
        }
        var safe = ["modelID": quote.request.modelID, "kind": quote.request.kind.rawValue,
                    "referenceCount": (quote.request.references ?? []).count, "canSubmit": quote.canSubmit,
                    "warnings": warnings, "expiresAt": ISO8601DateFormatter().string(from: quote.expiresAt)] as [String: Any]
        if let provider = quote.provider { safe["provider"] = provider }
        if let estimate = quote.estimatedUSD { safe["estimatedUSD"] = try json(estimate) }
        if let bound = quote.upperBoundUSD { safe["upperBoundUSD"] = try json(bound) }
        if let directory = quote.request.outputDirectory { safe["outputDirectory"] = directory.path }
        return safe
    }

    private static func submitResult(_ job: GenerationJob, quote: GenerationQuote) throws -> Any {
        let encoded = try json(job)
        guard let warning = metadataWarning(for: quote), var dictionary = encoded as? [String: Any] else {
            return encoded
        }
        var warnings = (dictionary["warnings"] as? [String]) ?? []
        if !warnings.contains(where: { $0.localizedCaseInsensitiveContains("metadata") }) {
            warnings.append(warning)
        }
        dictionary["warnings"] = warnings
        return dictionary
    }

    private static func metadataWarning(for quote: GenerationQuote) -> String? {
        let references = quote.request.references ?? []
        guard !references.isEmpty, quote.request.stripReferenceMetadata == false else { return nil }
        if references.contains(where: { $0.role == .sourceVideo }) {
            return "Reference metadata is not stripped: the complete MP4, including its audio and embedded metadata, is sent to OpenRouter."
        }
        return "Reference metadata is not stripped before upload to OpenRouter."
    }

    private static func budget(_ command: Invocation, service: GenerationService) async throws -> GenerationBudget {
        let perJob = command["per-job-usd"], period = command["period-usd"]
        let days = try command["period-days"].map { try command.integer($0, in: 1...365, label: "Budget period") }
        guard perJob != nil || period != nil || days != nil else { return try await service.budget() }
        let jobCap = try perJob.flatMap { try $0 == "off" ? nil : dollars($0) }
        let periodCap = try period.flatMap { try $0 == "off" ? nil : dollars($0) }
        return try await service.updateBudget { budget in
            if perJob != nil { budget.perJobUSD = jobCap }
            if period != nil { budget.periodUSD = periodCap }
            if let days { budget.periodDays = days }
        }
    }

    private static func dollars(_ value: String) throws -> Decimal {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, value.count <= 32,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let amount = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")), amount > 0 else {
            throw CLIError.usage("Use a positive decimal dollar amount, such as 0.25.")
        }
        return amount
    }

    private static func jobID(_ value: String) throws -> UUID {
        guard let id = UUID(uuidString: value) else { throw CLIError.usage("Use the local generation job UUID.") }
        return id
    }

    private static func importResults(_ urls: [URL], workspace: String) throws {
        let lock = try WorkspaceLock(workspace)
        var state = try lock.load()
        let paths = urls.filter(MediaFiles.isMedia).map(\.path)
        guard !paths.isEmpty else { return }
        try state.add(paths, drop: false)
        try lock.save(state)
    }
}
