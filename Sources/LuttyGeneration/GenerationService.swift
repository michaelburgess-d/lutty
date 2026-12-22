import CryptoKit
import Foundation
import LuttyCore
import LuttyFoundation

public actor GenerationService {
    public nonisolated let defaultOutputDirectory: URL
    private let directory: URL
    private let transport: any GenerationTransport
    private let ledger: GenerationLedger
    private let origin: URL
    private let loadAPIKey: (@Sendable () async throws -> String)?
    private let files = FileManager.default
    private let clock = ContinuousClock()
    private let jsonLimit = 2 * 1024 * 1024
    private let cacheAge: TimeInterval = 900
    private let quoteAge: TimeInterval = 300

    public init(apiKey: String?, directory: URL? = nil,
                transport: any GenerationTransport = OpenRouterTransport(),
                origin: URL = URL(string: "https://openrouter.ai")!,
                loadAPIKey: (@Sendable () async throws -> String)? = nil) throws {
        guard origin.scheme == "https", let host = origin.host, GenerationURL.hosts.contains(host),
              origin.path.isEmpty || origin.path == "/", origin.query == nil, origin.fragment == nil,
              GenerationURL.isPublicHTTPS(origin) else {
            throw GenerationError.invalidRequest("Select a supported OpenRouter API origin.")
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = directory ?? support.appending(path: "Lutty/Generation", directoryHint: .isDirectory)
        guard root.isFileURL else { throw GenerationError.storage }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if let loadAPIKey {
            self.loadAPIKey = loadAPIKey
        } else if let key = try Self.validatedKey(apiKey) {
            self.loadAPIKey = { key }
        } else {
            self.loadAPIKey = nil
        }
        self.directory = root
        self.origin = origin
        self.transport = transport
        defaultOutputDirectory = root.appending(path: "generated", directoryHint: .isDirectory)
        ledger = try GenerationLedger(url: root.appending(path: "jobs.sqlite"))
    }

    public func models(kind: GenerationKind, refresh: Bool = false) async throws -> [GenerationModel] {
        try await catalog(kind, force: refresh, staleAllowed: !refresh).map { $0.display(kind: kind) }
    }

    /// The model's options and limits. `refresh` also reads its provider endpoints again, after an explicit
    /// Refresh Models, so a model that keeps its ID but changes capabilities shows the new ones.
    public func details(for model: GenerationModel, refresh: Bool = false) async throws -> GenerationModel {
        guard let match = try await catalog(model.kind).first(where: { $0.id == model.id }) else { throw unavailableModel }
        if model.kind == .video {
            return try await match.display(kind: .video, videoProvider: videoProvider(match, force: refresh))
        }
        let endpoints = try await imageEndpoints(match, force: refresh)
        return match.display(kind: model.kind, imageEndpoints: endpoints)
    }

    public func plan(_ request: GenerationRequest) async throws -> GenerationQuote {
        try await quote(request, force: false)
    }

    /// Roughly what one model would cost with these settings, from the published prices alone. Settings the model
    /// doesn't offer are left out. Nil when it publishes no usable price, or when Lutty would refuse to send the
    /// request. The review still shows the exact quote.
    public func priceHint(for model: GenerationModel, like settings: GenerationRequest? = nil) async throws -> GenerationPriceHint? {
        guard let match = try await catalog(model.kind).first(where: { $0.id == model.id }) else { return nil }
        // The length of a clip to edit decides its price, so there is nothing to show before one is chosen.
        guard !match.isVideoEditor else { return nil }
        func offered<Value: Equatable>(_ value: Value?, _ choices: [Value]) -> Value? {
            value.flatMap { choices.contains($0) ? $0 : nil }
        }
        let references = settings?.references?.filter { $0.role != .sourceVideo } ?? []
        var request = GenerationRequest(modelID: model.id, kind: model.kind, prompt: settings?.prompt ?? "")
        if model.kind == .video {
            let shown = match.display(kind: .video)
            request.duration = offered(settings?.duration, shown.durations)
            request.resolution = offered(settings?.resolution, shown.resolutions)
            request.aspectRatio = offered(settings?.aspectRatio, shown.aspectRatios)
            request.generateAudio = shown.supportsAudio ? settings?.generateAudio : nil
            let usable = references.filter { shown.referenceRoles.contains($0.role ?? .reference) }
            request.references = Array(usable.prefix(shown.maximumReferences))
            guard (try? normalizeVideo(&request, match)) != nil, let seconds = request.duration else { return nil }
            let price = match.videoPrice(request)
            guard price.cap != nil, try await videoProvider(match, force: false) != nil else { return nil }
            if let estimate = price.estimate { return .init(amountUSD: estimate, basis: .about, unit: .clip(seconds: seconds)) }
            return price.cap.map { .init(amountUSD: $0, basis: .upTo, unit: .clip(seconds: seconds)) }
        }
        if model.kind == .svg { request.outputFormat = "svg" }
        let endpoints = try await imageEndpoints(match, force: false)
        let chosen = endpoints.filter { settings?.provider == $0.providerTag }
        var prices: [Decimal] = []
        for endpoint in chosen.isEmpty ? endpoints : chosen where Self.isUniquelyPinned(endpoint, among: endpoints) {
            func values(_ field: String) -> [String] { endpoint.parameters[field]?.strings ?? [] }
            var candidate = request
            candidate.references = Array(references.prefix(endpoint.maximumReferences))
            candidate.aspectRatio = offered(settings?.aspectRatio, values("aspect_ratio"))
            let qualities: [String?] = offered(settings?.quality, values("quality")).map { [$0] } ?? values("quality").map(Optional.some)
            let resolutions: [String?] = offered(settings?.resolution, values("resolution")).map { [$0] } ?? values("resolution").map(Optional.some)
            for quality in qualities.isEmpty ? [nil] : qualities {
                for resolution in resolutions.isEmpty ? [nil] : resolutions {
                    candidate.quality = quality
                    candidate.resolution = resolution
                    if endpoint.accepts(candidate), let cap = endpoint.quote(candidate).cap { prices.append(cap) }
                }
            }
        }
        guard let lowest = prices.min(), let highest = prices.max() else { return nil }
        guard lowest > 0 || highest == 0 else { return nil }
        return .init(amountUSD: lowest, basis: lowest == highest ? .about : .from, unit: .image)
    }

    /// Whether Lutty's record of jobs holds any that OpenRouter hadn't finished. Reads the record only: no key, no
    /// Keychain and no network, and it never creates the record.
    public static func unfinishedJobs(directory: URL? = nil) throws -> [UUID] {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = directory ?? support.appending(path: "Lutty/Generation", directoryHint: .isDirectory)
        let record = root.appending(path: "jobs.sqlite")
        guard FileManager.default.fileExists(atPath: record.path) else { return [] }
        return try GenerationLedger(url: record).jobs().map(\.job).filter(\.needsStatusCheck).map(\.id)
    }

    public func jobs() throws -> [GenerationJob] { try ledger.jobs().map { display($0.job) } }

    public func job(_ id: UUID) throws -> GenerationJob { try display(ledger.read(id).job) }

    public func budget() throws -> GenerationBudget { try ledger.budget() }

    public func periodSpendUSD(referenceDate: Date = Date()) throws -> Decimal {
        let current = try ledger.budget()
        return try ledger.periodSpendUSD(periodDays: current.periodDays, referenceDate: referenceDate)
    }

    public func budgetSnapshot(referenceDate: Date = Date()) throws -> (budget: GenerationBudget, periodSpendUSD: Decimal) {
        let current = try ledger.budget()
        let spent = try ledger.periodSpendUSD(periodDays: current.periodDays, referenceDate: referenceDate)
        return (current, spent)
    }

    public func setBudget(_ budget: GenerationBudget) throws { try ledger.setBudget(budget) }

    public func updateBudget(_ change: @Sendable (inout GenerationBudget) -> Void) throws -> GenerationBudget {
        try ledger.updateBudget(change)
    }

    public func keyUsage() async throws -> GenerationKeyUsage {
        let response: KeyResponse = try await get("/api/v1/key", withKey: true)
        return .init(limitUSD: response.data.limit?.value, remainingUSD: response.data.limitRemaining?.value,
                     usageUSD: response.data.usage?.value, limitReset: response.data.limitReset)
    }

    public func submit(_ prior: GenerationQuote, maxCostUSD: Decimal,
                       budget: GenerationBudget = .init()) async throws -> GenerationJob {
        guard loadAPIKey != nil else { throw GenerationError.missingCredential }
        guard prior.expiresAt > Date() else { throw GenerationError.quoteExpired }
        guard let oldCap = prior.upperBoundUSD, prior.canSubmit else { throw GenerationError.uncertainCost }
        guard maxCostUSD.isFinite, maxCostUSD >= 0, maxCostUSD <= 100_000, oldCap <= maxCostUSD else {
            throw GenerationError.budgetExceeded
        }
        let current = try await quote(prior.request, force: true)
        guard let cap = current.upperBoundUSD, current.provider == prior.provider, cap <= oldCap,
              current.request == prior.request else { throw GenerationError.quoteChanged }

        // Finish local reads and validate before reserving against the paid request.
        let body = try await encodeBody(current)
        let isVideo = current.request.kind == .video
        let endpoint = isVideo ? "/api/v1/videos" : "/api/v1/images"
        var request = try await apiRequest(url(endpoint), withKey: true)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard prior.expiresAt > Date() else { throw GenerationError.quoteExpired }
        try Task.checkCancellation()
        let job = GenerationJob(id: UUID(), createdAt: Date(), kind: current.request.kind, modelID: current.request.modelID,
                                provider: current.provider, state: .submitting, reservedUSD: cap)
        let record = StoredGenerationJob(job: job, destination: current.request.outputDirectory ?? defaultOutputDirectory)
        try ledger.reserve(record, narrowedBy: budget)

        let result: GenerationHTTPResponse
        do {
            result = try await response(request, maximumBytes: isVideo ? jsonLimit : GenerationMedia.imageLimit * 2)
        } catch {
            let completed = try ledger.update(job.id) {
                if case let GenerationError.http(code, _) = error,
                   [400, 401, 402, 403, 404, 405, 413, 415, 422, 429].contains(code) {
                    $0.job.state = .failed
                    settle(&$0, at: 0)
                    $0.job.message = (error as? GenerationError)?.errorDescription
                } else {
                    $0.job.state = .unresolved
                    $0.job.message = "We couldn’t confirm whether OpenRouter charged for this. Check your activity on OpenRouter before you try again."
                }
            }
            return completed.job
        }

        if isVideo { return try finishVideoSubmit(result.body, id: job.id) }
        return try await finishImageSubmit(result.body, id: job.id)
    }

    public func status(_ id: UUID) async throws -> GenerationJob {
        var record = try ledger.read(id)
        if record.job.kind == .video, !record.job.state.isTerminal, record.pollURL != nil {
            let remote = try await poll(record)
            record = try apply(remote, to: record)
        }
        record = try await reconcile(record)
        return display(record.job)
    }

    public func wait(_ id: UUID) async throws -> GenerationJob {
        var delay: Double = 2
        let deadline = clock.now.advanced(by: .seconds(900))
        while clock.now < deadline {
            try Task.checkCancellation()
            do {
                let current = try await status(id)
                if current.state.isTerminal || current.state == .submitting { return current }
            } catch let GenerationError.http(code, retryAfter) where code == 429 || (500 ..< 600).contains(code) {
                if let retryAfter, retryAfter.isFinite { delay = max(delay, retryAfter) }
            } catch GenerationError.connection {
                // A transient polling failure leaves the persisted job available for resumption.
            }
            if delay > 900 { break }
            try await clock.sleep(until: min(deadline, clock.now.advanced(by: .seconds(delay))))
            delay = min(30, delay * 1.5)
        }
        return try job(id)
    }

    public func download(_ id: UUID) async throws -> GenerationJob {
        try Task.checkCancellation()
        var record = try ledger.read(id)
        let staged = stageFile(id)
        if record.job.state == .completed {
            try? files.removeItem(at: staged)
            return record.job
        }
        if record.stagedExtension != nil, files.fileExists(atPath: staged.path) {
            return try await publish(record, stage: staged)
        }
        guard record.job.kind == .video else { throw GenerationError.downloadUnavailable }
        let remote = try await poll(record)
        record = try apply(remote, to: record)
        if record.job.state == .completed { return record.job }
        guard record.job.state == .ready, let remoteID = record.job.remoteID else { throw GenerationError.downloadUnavailable }

        let temporary = try makeStage()
        defer { try? files.removeItem(at: temporary) }
        var fetched = false
        let signed = remote.urls?.first.flatMap(URL.init(string:)).flatMap { try? publicRequest($0) }
        if let path = remote.unsignedUrls?.first,
           let content = URL(string: path), GenerationURL.isJob(content, origin: origin, id: remoteID, content: true) {
            let request = try await apiRequest(content, withKey: true)
            do {
                try await download(request, to: temporary, max: GenerationMedia.videoLimit, isSigned: false)
                fetched = true
            } catch {
                if Task.isCancelled || signed == nil { throw error }
                try? files.removeItem(at: temporary)
            }
        }
        if !fetched {
            guard let signed else { throw GenerationError.downloadUnavailable }
            try await download(signed, to: temporary, max: GenerationMedia.videoLimit, isSigned: true)
        }
        try Task.checkCancellation()
        let ext = try await GenerationMedia.videoExtension(at: temporary)
        try stage(temporary, as: ext, for: id)
        return try await publish(ledger.read(id), stage: staged)
    }

    private func quote(_ source: GenerationRequest, force: Bool) async throws -> GenerationQuote {
        var request = source
        try validate(request)
        guard let model = try await catalog(request.kind, force: force).first(where: { $0.id == request.modelID }) else {
            throw unavailableModel
        }
        let provider: String?
        let prices: (estimate: Decimal?, cap: Decimal?)
        if request.kind == .video {
            let candidate = try await videoProvider(model, force: force)
            guard request.provider == nil || request.provider == candidate else {
                throw GenerationError.invalidRequest("This provider doesn’t publish a price for this model. Set Provider back to Automatic.")
            }
            provider = candidate
            if model.isVideoEditor {
                try await normalizeVideoEdit(&request)
            } else {
                try normalizeVideo(&request, model)
            }
            prices = model.videoPrice(request)
        } else {
            if request.kind == .svg { request.outputFormat = "svg" }
            let endpoints = try await imageEndpoints(model, force: force)
            let compatible = endpoints.filter {
                (request.provider == nil || request.provider == $0.providerTag) && $0.accepts(request)
            }
            guard !compatible.isEmpty else { throw GenerationError.invalidRequest("This model can’t use these settings together. Set some back to Automatic, or choose another model.") }
            let candidates = compatible.map { endpoint in
                let pinned = Self.isUniquelyPinned(endpoint, among: endpoints)
                let prices = endpoint.quote(request)
                return (endpoint: endpoint, prices: (estimate: prices.estimate, cap: pinned ? prices.cap : nil))
            }
            let bounded = candidates.filter { $0.prices.cap != nil }
            let cheapest = bounded.min { left, right in
                let first = left.prices.cap ?? 0, second = right.prices.cap ?? 0
                return first == second ? (left.endpoint.providerTag ?? "") < (right.endpoint.providerTag ?? "") : first < second
            } ?? candidates.first
            provider = cheapest?.endpoint.providerTag
            prices = cheapest?.prices ?? (nil, nil)
        }
        let cap = provider == nil ? nil : prices.cap
        var warnings: [String] = []
        if provider == nil { warnings.append("Lutty couldn’t confirm which company would run this model, so it won’t send it.") }
        if prices.cap == nil { warnings.append("This model doesn’t publish a maximum price for these settings, so Lutty won’t send it.") }
        if let cap, prices.estimate == nil || prices.estimate != cap {
            warnings.append("The maximum is the highest published price for these settings. You’ll usually pay less.")
        }
        if model.isVideoEditor {
            warnings.append("FLUX returns a separate clip at up to 720p and 24 fps.")
        }
        return .init(request: request, provider: provider, estimatedUSD: prices.estimate, upperBoundUSD: cap,
                     expiresAt: Date().addingTimeInterval(quoteAge), warnings: warnings)
    }

    /// Routing pins a tag, not an individual endpoint. A shared tag cannot authorize one endpoint's price while
    /// another may serve the request.
    private static func isUniquelyPinned(_ endpoint: ImageEndpoint, among endpoints: [ImageEndpoint]) -> Bool {
        guard let tag = endpoint.providerTag, !tag.isEmpty else { return false }
        return endpoints.filter { $0.providerTag == tag }.count == 1
    }

    private func validate(_ request: GenerationRequest) throws {
        let trimmed = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, request.prompt.utf8.count <= 16_000 else {
            throw GenerationError.invalidRequest("Describe what you want in up to 16,000 characters.")
        }
        guard validModelID(request.modelID) else { throw unavailableModel }
        guard request.outputDirectory?.isFileURL != false else {
            throw GenerationError.invalidRequest("Choose a local output directory.")
        }
        let refs = request.references ?? []
        guard refs.count <= 16, refs.allSatisfy({ reference in
            guard reference.file.isFileURL else { return false }
            if let frame = reference.videoFrame {
                return frame.seconds.isFinite && frame.seconds >= 0 &&
                    frame.exposure.isFinite && frame.warmth.isFinite && frame.tint.isFinite &&
                    InputProfile.videoProfiles.contains(frame.input) &&
                    frame.technicalLUT?.isFileURL != false &&
                    reference.role != .sourceVideo &&
                    GradeEngine.isVideo(reference.file)
            }
            return true
        }) else {
            throw GenerationError.invalidRequest("Choose up to 16 valid local references.")
        }
        if request.kind != .video {
            guard request.duration == nil, request.generateAudio == nil,
                  refs.allSatisfy({ $0.role == nil || $0.role == .reference }) else {
                throw GenerationError.invalidRequest("Video timing, audio, and frame references require a video model.")
            }
            guard request.kind != .image || request.outputFormat != "svg" else {
                throw GenerationError.invalidRequest("Select the SVG output kind for a vector model.")
            }
        }
    }

    private func normalizeVideoEdit(_ request: inout GenerationRequest) async throws {
        guard let references = request.references, references.count == 1,
              let source = references.first, source.role == .sourceVideo, source.videoFrame == nil,
              request.resolution == nil, request.aspectRatio == nil, request.quality == nil,
              request.generateAudio == nil, request.outputFormat == nil || request.outputFormat == "mp4",
              request.prompt.count <= 4096 else {
            throw GenerationError.invalidRequest("Choose one clip, and describe the edit in up to 4,096 characters.")
        }
        let seconds = try await GenerationMedia.videoEditDuration(source.file)
        request.duration = seconds
        request.stripReferenceMetadata = false
    }

    private func normalizeVideo(_ request: inout GenerationRequest, _ model: CatalogModel) throws {
        let display = model.display(kind: .video)
        let roles = (request.references ?? []).map { $0.role ?? .reference }
        let frames = roles.filter { $0 != .reference }
        guard roles.count <= display.maximumReferences, Set(frames).count == frames.count,
              frames.isEmpty || frames.count == roles.count, roles.allSatisfy({ display.referenceRoles.contains($0) }),
              request.quality == nil,
              request.outputFormat == nil || request.outputFormat == "mp4",
              request.duration.map({ display.durations.contains($0) }) ?? true,
              request.resolution.map({ display.resolutions.contains($0) }) ?? true,
              request.aspectRatio.map({ display.aspectRatios.contains($0) }) ?? true,
              request.generateAudio == nil || display.supportsAudio else {
            throw GenerationError.invalidRequest("This model can’t use these settings together. Set some back to Automatic, or choose another model.")
        }
        request.duration = request.duration ?? display.durations.first(where: { $0 > 0 })
        request.resolution = request.resolution ?? display.resolutions.first
        if model.isSeedance { request.aspectRatio = request.aspectRatio ?? display.aspectRatios.first }
        request.generateAudio = request.generateAudio ?? display.defaultAudio
    }

    private var unavailableModel: GenerationError { .invalidRequest("This model isn’t available any more. Choose another.") }

    private func validModelID(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return value.count <= 200 && parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part.first?.isLetter == true &&
                part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_:".contains($0)) }
        }
    }

    private func catalog(_ kind: GenerationKind, force: Bool = false,
                         staleAllowed: Bool = false) async throws -> [CatalogModel] {
        let family = kind == .video ? "videos" : "images"
        let list: CatalogList = try await cached("/api/v1/\(family)/models", cacheName: family, force: force,
                                                  staleAllowed: staleAllowed)
        return list.data.filter { model in
            guard validModelID(model.id) else { return false }
            guard kind != .video else { return true }
            let makesVector = model.imageFormats.contains("svg")
            return kind == .svg ? makesVector : !makesVector || model.imageFormats.contains { $0 != "svg" }
        }
    }

    private func imageEndpoints(_ model: CatalogModel, force: Bool) async throws -> [ImageEndpoint] {
        let details: ImageEndpointList = try await cached("/api/v1/images/models/\(model.id)/endpoints",
                                                         cacheName: "image-" + model.id.replacingOccurrences(of: "/", with: "@"),
                                                         force: force)
        guard details.id == model.id else { throw GenerationError.invalidResponse }
        return details.endpoints
    }

    private func videoProvider(_ model: CatalogModel, force: Bool) async throws -> String? {
        if let advertised = model.providerTag, !advertised.isEmpty { return advertised }
        let details: GenericEndpointList = try await cached("/api/v1/models/\(model.id)/endpoints",
                                                           cacheName: "video-" + model.id.replacingOccurrences(of: "/", with: "@"),
                                                           force: force)
        guard details.data.id == model.id else { throw GenerationError.invalidResponse }
        let endpoints = details.data.endpoints
        if endpoints.count == 1 { return endpoints.first?.tag }
        // The video-specific price list refers to one serving endpoint. Rely on a unique canonical match.
        guard let canonical = model.canonicalSlug else { return nil }
        let matching = endpoints.filter { $0.name?.hasSuffix(" | " + canonical) == true }
        return matching.count == 1 ? matching.first?.tag : nil
    }

    private func encodeBody(_ quote: GenerationQuote) async throws -> Data {
        let value = quote.request
        let isVideo = value.kind == .video
        guard let provider = quote.provider else { throw GenerationError.uncertainCost }
        var routing: [String: Any] = ["only": [provider]]
        if !isVideo { routing["allow_fallbacks"] = false }
        var body: [String: Any] = ["model": value.modelID, "prompt": value.prompt, "provider": routing]
        body["resolution"] = value.resolution
        body["aspect_ratio"] = value.aspectRatio
        if isVideo {
            // The source determines duration for this endpoint. The normalized
            // duration is used for pricing only.
            if value.references?.contains(where: { $0.role == .sourceVideo }) != true {
                body["duration"] = value.duration
            }
            body["generate_audio"] = value.generateAudio
        } else {
            body["quality"] = value.quality
            body["output_format"] = value.outputFormat
            body["response_format"] = "url"
            body["n"] = 1
        }
        var inputs: [[String: Any]] = []
        var frames: [[String: Any]] = []
        var total = 0
        for reference in value.references ?? [] {
            try Task.checkCancellation()
            if reference.role == .sourceVideo {
                let source = try GenerationMedia.videoEditReference(reference.file)
                inputs.append(["type": "video_url", "video_url": ["url": source]])
                continue
            }
            let url: String
            if let frame = reference.videoFrame {
                url = try await GenerationMedia.frameReference(reference.file, frame: frame)
            } else {
                url = try GenerationMedia.imageReference(reference.file, stripMetadata: value.stripReferenceMetadata ?? true)
            }
            total += url.utf8.count
            guard total <= 28 * 1024 * 1024 else { throw GenerationError.invalidMedia }
            var entry: [String: Any] = ["type": "image_url", "image_url": ["url": url]]
            if let role = reference.role, role != .reference {
                entry["frame_type"] = role.rawValue
                frames.append(entry)
            } else {
                inputs.append(entry)
            }
        }
        if !inputs.isEmpty { body["input_references"] = inputs }
        if !frames.isEmpty { body["frame_images"] = frames }
        return try JSONSerialization.data(withJSONObject: body)
    }

    private func finishVideoSubmit(_ data: Data, id: UUID) throws -> GenerationJob {
        guard let remote: RemoteVideo = try? decode(data), let raw = remote.pollingUrl, let poll = URL(string: raw),
              validRemoteID(remote.id), GenerationURL.isJob(poll, origin: origin, id: remote.id) else {
            return try ledger.update(id) {
                $0.job.state = .unresolved
                $0.job.message = "OpenRouter accepted this but didn’t say which job it is. Check your activity on OpenRouter before you try again."
            }.job
        }
        let record = try ledger.update(id) {
            $0.job.remoteID = remote.id
            $0.pollURL = poll
        }
        return try apply(remote, to: record).job
    }

    private func finishImageSubmit(_ data: Data, id: UUID) async throws -> GenerationJob {
        guard let result: RemoteImage = try? decode(data) else {
            return try ledger.update(id) {
                $0.job.state = .unresolved
                $0.job.message = "OpenRouter answered without an image. Check your activity on OpenRouter before you try again."
            }.job
        }
        let record = try ledger.update(id) {
            if let remoteID = result.id, validRemoteID(remoteID) {
                $0.job.remoteID = remoteID
                if remoteID.hasPrefix("gen-") { $0.generationID = remoteID }
            }
            if let actual = result.usage?.cost?.value { settle(&$0, at: actual) }
        }
        do {
            guard let image = result.data.first else { throw GenerationError.invalidMedia }
            let temporary = try makeStage()
            defer { try? files.removeItem(at: temporary) }
            var extensionFromDownload: String?
            if let path = image.url, let url = URL(string: path), let request = try? publicRequest(url) {
                do {
                    try await downloadImage(request, to: temporary, hasInlineFallback: image.b64Json != nil)
                    extensionFromDownload = try GenerationMedia.imageExtension(at: temporary, expected: record.job.kind)
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    if image.b64Json == nil { throw error }
                    try? files.removeItem(at: temporary)
                }
            }
            if extensionFromDownload == nil {
                guard let b64 = image.b64Json, let decoded = Data(base64Encoded: b64),
                      decoded.count <= GenerationMedia.imageLimit else { throw GenerationError.invalidMedia }
                try decoded.write(to: temporary, options: .withoutOverwriting)
            }
            let ext = try extensionFromDownload ?? GenerationMedia.imageExtension(at: temporary, expected: record.job.kind)
            try stage(temporary, as: ext, for: id)
            return try await publish(ledger.read(id), stage: stageFile(id))
        } catch {
            return try ledger.update(id) {
                guard $0.job.state != .completed else { return }
                if $0.stagedExtension == nil {
                    $0.job.state = .failed
                    $0.job.message = "OpenRouter made an image, but Lutty couldn’t download it safely."
                } else {
                    $0.job.state = .ready
                    if let generationError = error as? GenerationError, case .publicationConflict = generationError {
                        $0.job.message = generationError.localizedDescription
                    } else {
                        $0.job.message = "The image is ready. Download it to save it on this Mac."
                    }
                }
            }.job
        }
    }

    private func downloadImage(_ request: URLRequest, to temporary: URL, hasInlineFallback: Bool) async throws {
        do {
            try await download(request, to: temporary, max: GenerationMedia.imageLimit, isSigned: true)
            return
        } catch let error as GenerationError {
            guard !hasInlineFallback else { throw error }
            let delay: Double
            switch error {
            case .connection: delay = 1
            case let .http(code, retryAfter) where code == 429 || (500..<600).contains(code):
                delay = max(1, retryAfter ?? 1)
            default: throw error
            }
            guard delay <= 30 else { throw error }
            try await clock.sleep(for: .seconds(delay))
        }
        try? files.removeItem(at: temporary)
        try await download(request, to: temporary, max: GenerationMedia.imageLimit, isSigned: true)
    }

    private func poll(_ stored: StoredGenerationJob) async throws -> RemoteVideo {
        guard let poll = stored.pollURL, let id = stored.job.remoteID, validRemoteID(id),
              GenerationURL.isJob(poll, origin: origin, id: id) else { throw GenerationError.downloadUnavailable }
        let request = try await apiRequest(poll, withKey: true)
        let result: RemoteVideo = try await decode(response(request).body)
        guard result.id == id else { throw GenerationError.invalidResponse }
        return result
    }

    private func apply(_ remote: RemoteVideo, to stored: StoredGenerationJob) throws -> StoredGenerationJob {
        try ledger.update(stored.job.id) {
            // Concurrent downloads and polls can return out of order. Preserve
            // the local result and avoid resurrecting a terminal remote failure.
            guard ![.completed, .expired, .failed, .cancelled].contains($0.job.state) else { return }
            if let generationID = remote.generationId, validRemoteID(generationID) { $0.generationID = generationID }
            // Pending responses can carry provisional usage. Keep the approved reserve
            // until a terminal response provides a final cost.
            if ["completed", "failed", "cancelled", "expired"].contains(remote.status),
               let actual = remote.usage?.cost?.value { settle(&$0, at: actual) }
            switch remote.status {
            case "pending":
                if $0.job.state == .submitting { $0.job.state = .pending }
            case "in_progress":
                if !$0.job.state.isTerminal { $0.job.state = .running }
            case "completed":
                if $0.job.state != .completed {
                    $0.job.state = .ready
                    $0.job.message = nil
                }
            case "failed", "cancelled", "expired":
                guard !$0.job.state.isTerminal || ($0.job.state == .ready && $0.stagedExtension == nil) else { return }
                $0.job.state = GenerationJobState(rawValue: remote.status) ?? .failed
                $0.job.message = Self.finishedText(remote.status)
            default:
                if !$0.job.state.isTerminal { $0.job.state = .running }
            }
        }
    }

    private func reconcile(_ stored: StoredGenerationJob) async throws -> StoredGenerationJob {
        guard stored.job.state.isTerminal, stored.job.actualUSD == nil,
              let id = stored.generationID, validRemoteID(id), loadAPIKey != nil else { return stored }
        let path = "/api/v1/generation?id=" + id
        if let metadata: UsageResponse = try? await get(path, withKey: true), let amount = metadata.data.totalCost?.value {
            return try ledger.update(stored.job.id) {
                if $0.job.actualUSD == nil { settle(&$0, at: amount) }
            }
        }
        return stored
    }

    private static func finishedText(_ status: String) -> String {
        switch status {
        case "cancelled": "OpenRouter cancelled this video."
        case "expired": "OpenRouter no longer has this video."
        default: "OpenRouter couldn’t make this video."
        }
    }

    private func settle(_ record: inout StoredGenerationJob, at amount: Decimal) {
        record.job.actualUSD = amount
        record.job.reservedUSD = 0
    }

    private func validRemoteID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 200 && id.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
    }

    private func display(_ persisted: GenerationJob) -> GenerationJob {
        var visible = persisted
        if visible.state == .submitting,
           Date().timeIntervalSince(visible.createdAt) > 360 {
            visible.state = .unresolved
            visible.message = "We couldn’t confirm whether OpenRouter charged for this. Check your activity on OpenRouter before you try again."
        }
        return visible
    }

    private func makeStage() throws -> URL {
        let root = directory.appending(path: "staging", directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root.appending(path: UUID().uuidString + ".transfer")
    }

    private func stageFile(_ id: UUID) -> URL {
        directory.appending(path: "staging/\(id.uuidString).media")
    }

    private func stage(_ temporary: URL, as ext: String, for id: UUID) throws {
        let file = stageFile(id)
        try ledger.update(id) {
            guard $0.job.state != .completed else { return }
            if $0.stagedExtension != nil, files.fileExists(atPath: file.path) { return }
            try GenerationMedia.installStage(temporary, at: file, kind: $0.job.kind)
            $0.stagedExtension = ext
            $0.publicationKey = nil
            $0.job.state = .ready
        }
    }

    private func publish(_ stored: StoredGenerationJob, stage: URL) async throws -> GenerationJob {
        if stored.job.state == .completed { return stored.job }
        let id = stored.job.id
        let prepared = try ledger.update(id) {
            guard $0.job.state != .completed, $0.publicationKey == nil else { return }
            $0.publicationKey = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        }
        if prepared.job.state == .completed { return prepared.job }
        let urls: [URL]
        do { urls = try await GenerationMedia.publish(staged: stage, record: prepared) }
        catch {
            if let latest = try? ledger.read(id), latest.job.state == .completed { return latest.job }
            throw error
        }
        let updated = try ledger.update(id) {
            guard $0.job.state != .completed else { return }
            guard $0.publicationKey == prepared.publicationKey, $0.stagedExtension == prepared.stagedExtension else {
                throw GenerationError.storage
            }
            $0.job.resultFiles = urls
            $0.job.state = .completed
            $0.job.message = nil
            $0.stagedExtension = nil
            $0.publicationKey = nil
        }
        try? files.removeItem(at: stage)
        return updated.job
    }

    private func cached<T: Decodable>(_ path: String, cacheName: String, force: Bool,
                                      staleAllowed: Bool = false) async throws -> T {
        let destination = directory.appending(path: cacheName + ".json")
        let saved = files.fileExists(atPath: destination.path) ? try? Data(contentsOf: destination) : nil
        let date = saved == nil ? nil : (try? destination.resourceValues(forKeys: [.contentModificationDateKey])).flatMap(\.contentModificationDate)
        if !force, let saved, let date, Date().timeIntervalSince(date) < cacheAge,
           let decoded: T = try? decode(saved) { return decoded }
        do {
            let fresh = try await response(apiRequest(url(path), withKey: false)).body
            let decoded: T = try decode(fresh)
            try? fresh.write(to: destination, options: .atomic)
            return decoded
        } catch {
            if staleAllowed, let saved { return try decode(saved) }
            throw error
        }
    }

    private func url(_ path: String) throws -> URL {
        guard let value = URL(string: path, relativeTo: origin)?.absoluteURL, GenerationURL.isAPI(value, origin: origin) else {
            throw GenerationError.invalidRequest("OpenRouter route is invalid.")
        }
        return value
    }

    private static func validatedKey(_ value: String?) throws -> String? {
        guard let key = value?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        guard key.utf8.count <= 1024, key.utf8.allSatisfy({ (33 ... 126).contains($0) }) else {
            throw GenerationError.invalidRequest("Enter a valid OpenRouter API key.")
        }
        return key
    }

    private func apiRequest(_ url: URL, withKey: Bool) async throws -> URLRequest {
        guard GenerationURL.isAPI(url, origin: origin) else { throw GenerationError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if withKey {
            guard let loadAPIKey, let apiKey = try await Self.validatedKey(loadAPIKey()) else {
                throw GenerationError.missingCredential
            }
            try Task.checkCancellation()
            request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func publicRequest(_ url: URL) throws -> URLRequest {
        guard GenerationURL.isPublicHTTPS(url) else { throw GenerationError.invalidResponse }
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    }

    private func response(_ request: URLRequest, maximumBytes: Int? = nil) async throws -> GenerationHTTPResponse {
        let limit = maximumBytes ?? jsonLimit
        let result = try await transport.send(request, maximumBytes: limit, allowRedirects: false)
        guard (200 ..< 300).contains(result.status) else { throw GenerationError.http(result.status, retryAfter: result.retryAfter) }
        guard result.body.count <= limit else { throw GenerationError.invalidResponse }
        return result
    }

    private func download(_ request: URLRequest, to url: URL, max: Int, isSigned: Bool) async throws {
        let result = try await transport.download(request, to: url, maximumBytes: max, allowRedirects: isSigned)
        guard (200 ..< 300).contains(result.status) else { throw GenerationError.http(result.status, retryAfter: result.retryAfter) }
        let properties = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard let size = properties.fileSize, (1 ... max).contains(size), properties.isRegularFile == true else {
            throw GenerationError.invalidMedia
        }
    }

    private func get<T: Decodable>(_ path: String, withKey: Bool) async throws -> T {
        try await decode(response(apiRequest(url(path), withKey: withKey)).body)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(T.self, from: data) }
        catch { throw GenerationError.invalidResponse }
    }
}

private struct KeyResponse: Decodable {
    let data: Usage
    struct Usage: Decodable {
        let limit: Money?
        let limitRemaining: Money?
        let usage: Money?
        let limitReset: String?
    }
}

private struct UsageResponse: Decodable {
    let data: Usage
    struct Usage: Decodable { let totalCost: Money? }
}

private struct RemoteUsage: Decodable { let cost: Money? }

private struct RemoteVideo: Decodable {
    let id: String
    let pollingUrl: String?
    let status: String
    let unsignedUrls: [String]?
    let urls: [String]?
    let generationId: String?
    let usage: RemoteUsage?
}

private struct RemoteImage: Decodable {
    let id: String?
    let data: [Result]
    let usage: RemoteUsage?
    struct Result: Decodable {
        let url: String?
        let b64Json: String?
    }
}
