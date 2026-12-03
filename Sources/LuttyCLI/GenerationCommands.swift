import Foundation
import LuttyCore

enum GenerationCommands {
    static func run(_ command: Invocation, workspace: String?) async throws -> Any {
        let environment = ProcessInfo.processInfo.environment
        let id = command.command.id
        let ceiling: Decimal?
        if id == "generate submit" {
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
            let key = environment["OPENROUTER_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            let service = try GenerationService(apiKey: key, directory: directory)
            switch id {
            case "generate models":
                let value = command["kind"] ?? "image"
                guard let kind = GenerationKind(rawValue: value) else {
                    throw CLIError.usage("Use image, video, or svg for --kind.")
                }
                return ["models": try json(await service.models(kind: kind, refresh: command["refresh"] != nil))]
            case "generate plan", "generate submit":
                let request = try request(command.arguments[0], workspace: workspace,
                                          defaultDirectory: service.defaultOutputDirectory)
                let quote = try await service.plan(request)
                if let ceiling { return try json(await service.submit(quote, maxCostUSD: ceiling)) }
                return try publicQuote(quote)
            case "generate jobs":
                return ["jobs": try json(await service.jobs())]
            case "generate status":
                let jobID = try jobID(command.arguments[0])
                if key == nil {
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
        } catch let error as GenerationError {
            let code = switch error {
            case .missingCredential: "E_GENERATION_KEY"
            case .budgetExceeded, .uncertainCost, .quoteChanged, .quoteExpired: "E_GENERATION_BUDGET"
            default: "E_GENERATION"
            }
            throw CLIError.failed(code, error.localizedDescription)
        }
    }

    private static func request(_ path: String, workspace: String?, defaultDirectory: URL) throws -> GenerationRequest {
        let file = URL(fileURLWithPath: WorkspaceState.path(path))
        let data = try FileHandle(forReadingFrom: file)
        defer { try? data.close() }
        let limit = 128 * 1024
        let bytes = try data.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else { throw CLIError.usage("Generation request JSON must be 128 KiB or smaller.") }
        var request: GenerationRequest
        do { request = try JSONDecoder().decode(GenerationRequest.self, from: bytes) }
        catch { throw CLIError.usage("Invalid generation request JSON. See the request fields in CLI.md.") }
        let folder = file.deletingLastPathComponent()
        request.references = try request.references?.map { reference in
            GenerationReference(file: try localURL(reference.file, relativeTo: folder), role: reference.role)
        }
        if let destination = request.outputDirectory {
            request.outputDirectory = try localURL(destination, relativeTo: folder)
        } else if let workspace, let project = try WorkspaceLock(workspace).load().folder {
            request.outputDirectory = URL(fileURLWithPath: project, isDirectory: true).appending(path: "generated")
        } else {
            request.outputDirectory = defaultDirectory
        }
        return request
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
        var safe = ["modelID": quote.request.modelID, "kind": quote.request.kind.rawValue,
                    "referenceCount": (quote.request.references ?? []).count, "canSubmit": quote.canSubmit,
                    "warnings": quote.warnings, "expiresAt": ISO8601DateFormatter().string(from: quote.expiresAt)] as [String: Any]
        if let provider = quote.provider { safe["provider"] = provider }
        if let estimate = quote.estimatedUSD { safe["estimatedUSD"] = try json(estimate) }
        if let bound = quote.upperBoundUSD { safe["upperBoundUSD"] = try json(bound) }
        if let directory = quote.request.outputDirectory { safe["outputDirectory"] = directory.path }
        return safe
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
