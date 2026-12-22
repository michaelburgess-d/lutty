import CoreImage
import Darwin
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyGeneration

@Test(.fastTest, .timeLimit(.minutes(1))) func generatedMediaDownloadsExcludeLocalAndSpecialPurposeAddresses() async {
    #expect(GenerationURL.isPublicIPv4(1, 1, 1))
    #expect(!GenerationURL.isPublicIPv4(127, 0, 0))
    #expect(!GenerationURL.isPublicIPv4(192, 168, 1))
    #expect(!GenerationURL.isPublicIPv4(100, 64, 0))
    #expect(!GenerationURL.isPublicIPv4(169, 254, 169))
    #expect(GenerationURL.isPublicIPv6(0x26, 0x06, 0x47, 0x00))
    #expect(!GenerationURL.isPublicIPv6(0xfe, 0x80, 0, 0))
    #expect(!GenerationURL.isPublicIPv6(0xfc, 0, 0, 0))
    #expect(!GenerationURL.isPublicIPv6(0x20, 1, 0x0d, 0xb8))
    #expect(!GenerationURL.isPublicIPv6(0x20, 2, 127, 0))

    let rejectedIPv6 = [
        "::",
        "::1",
        "::ffff:127.0.0.1",
        "64:ff9b::1",
        "64:ff9b:1::1",
        "100::1",
        "100:0:0:1::1",
        "2001::1",
        "2001:1::1",
        "2001:2::1",
        "2001:3::1",
        "2001:4:112::1",
        "2001:10::1",
        "2001:20::1",
        "2001:30::1",
        "2001:1ff:ffff::1",
        "2001:db8::1",
        "2002::1",
        "2002:7f00:1::",
        "2620:4f:8000::1",
        "3fff::1",
        "3fff:fff::1",
        "5f00::1",
        "fc00::1",
        "fd12:3456::1",
        "fe80::1",
        "ff02::1",
    ]
    for address in rejectedIPv6 {
        #expect(!isPublicIPv6Address(address), "Expected special-purpose IPv6 \(address) to be rejected")
    }

    let acceptedIPv6 = [
        "2001:200::1",
        "2001:4860:4860::8888",
        "2001:db9::1",
        "2003::1",
        "2606:4700:4700::1111",
        "2620:4f:8001::1",
        "2a00:1450:4001::1",
        "3fff:1000::1",
    ]
    for address in acceptedIPv6 {
        #expect(isPublicIPv6Address(address), "Expected global unicast IPv6 \(address) to be accepted")
    }

    #expect(!(await GenerationURL.resolvesPublicly(URL(string: "https://127.0.0.1/file")!)))
}

private func isPublicIPv6Address(_ address: String) -> Bool {
    var parsed = in6_addr()
    precondition(inet_pton(AF_INET6, address, &parsed) == 1)
    return withUnsafeBytes(of: parsed) {
        GenerationURL.isPublicIPv6($0[0], $0[1], $0[2], $0[3], $0[4], $0[5])
    }
}

private enum Fixture {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l9sAAAAASUVORK5CYII=")!
    static let gif = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!
    static let svg = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" width="48" height="32" viewBox="0 0 48 32">
          <defs><linearGradient id="fill"><stop offset="0" stop-color="#33c"/><stop offset="1" stop-color="#ff9"/></linearGradient></defs>
          <rect width="48" height="32" style="fill:url(#fill);opacity:0.8"/>
        </svg>
        """
    static let images = """
        {"data":[
          {"id":"test/image","name":"Test Image","description":"A fixture.",
           "supported_parameters":{"quality":{"type":"enum","values":["low","high"]},"output_format":{"type":"enum","values":["png"]}}},
          {"id":"test/vector","name":"Test Vector","supported_parameters":{"output_format":{"type":"enum","values":["svg"]}}},
          {"id":"test/cleanup","name":"Test Cleanup","input_modalities":[
           {"type":"image","supported_inputs":{"references":{"min":1,"max":1}}}]}
        ]}
        """
    static let video = """
        {"data":[{"id":"test/video","canonical_slug":"test/video-2026","name":"Test Video",
          "supported_durations":[-1,4,6],"supported_resolutions":["720p","1080p"],
          "supported_aspect_ratios":["16:9"],"supported_frame_images":["first_frame"],"generate_audio":false,
          "pricing_skus":{"duration_seconds_with_audio":"0.40","duration_seconds_without_audio":"0.20",
          "duration_seconds_without_audio_720p":"0.18","cents_per_image_input":"1"}},
          {"id":"bytedance/seedance-2.0","name":"Seedance 2.0","supported_durations":null,
          "supported_resolutions":null,"pricing_skus":{"video_tokens":"0.000007",
          "video_tokens_without_audio":"0.000007","video_tokens_with_video_input":"0.0000043"}},
          {"id":"black-forest-labs/flux-video-edit","name":"FLUX Video Edit","provider_tag":"route-one",
          "input_modalities":[{"type":"video"}],"pricing_skus":{"cents_per_second_output":"3"}}]}
        """
    static let genericEndpoint = """
        {"data":{"id":"test/video","endpoints":[{"name":"Provider | test/video-2026","tag":"route-one"}]}}
        """
    static let key = """
        {"data":{"usage":0.028,"limit":5,"limit_remaining":4.972,"limit_reset":"monthly"}}
        """
}

private actor RouterFixture: GenerationTransport {
    enum ImageMode: Sendable { case inline, retrySigned, duplicateTag, uncertain, ambiguous, rejected, svg, hostileSVG, gif }
    private let mode: ImageMode
    private var posted: Int = 0
    private var sawSigned = false
    private var signedAttempts = 0
    private var authorizedVideo = false
    private var sentFirstFrame = false
    private var sentReference: String?
    private var contentDownloads = 0
    private var changedPrice = false

    init(_ mode: ImageMode = .inline) { self.mode = mode }

    func observations() -> (posts: Int, signedSeparate: Bool, videoAuth: Bool, contentDownloads: Int, firstFrameSent: Bool) {
        (posted, sawSigned, authorizedVideo, contentDownloads, sentFirstFrame)
    }

    func increasePrice() { changedPrice = true }
    /// The picture or clip that went out with the last request that takes one.
    func submittedReference() -> String? { sentReference }

    func send(_ request: URLRequest, maximumBytes: Int, allowRedirects: Bool) async throws -> GenerationHTTPResponse {
        let url = try #require(request.url)
        let bearer = request.value(forHTTPHeaderField: "Authorization")
        if url.host == "assets.example.com" {
            signedAttempts += 1
            if mode == .retrySigned, signedAttempts == 1 { return .init(status: 503) }
            sawSigned = bearer == nil && allowRedirects
            return .init(status: 200, body: Fixture.png)
        }
        #expect(url.host == "openrouter.ai")
        #expect(!allowRedirects)
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/v1/images/models"):
            #expect(bearer == nil)
            return json(Fixture.images)
        case ("GET", "/api/v1/images/models/test/image/endpoints"):
            #expect(bearer == nil)
            if mode == .uncertain {
                return json("""
                    {"id":"test/image","endpoints":[{
                      "provider_tag":"route-one","pricing":[{"billable":"output_image","unit":"token","cost_usd":"0.00003"}]}]}
                    """)
            }
            return json("""
                {"id":"test/image","endpoints":[
                    {"provider_tag":"route-one","supported_parameters":{"quality":{"type":"enum","values":["low","high"]},
                    "output_format":{"type":"enum","values":["png"]}},
                    "pricing":[{"billable":"output_image","unit":"image","variant":"low","cost_usd":\(changedPrice ? "0.04" : "0.02")},
                    {"billable":"output_image","unit":"image","variant":"high","cost_usd":0.04}]},
                    {"provider_tag":"\(mode == .duplicateTag ? "route-one" : "route-two")","supported_parameters":{"quality":{"type":"enum","values":["low","high"]},
                    "output_format":{"type":"enum","values":["png"]}},
                    "pricing":[{"billable":"output_image","unit":"image","cost_usd":"0.06"}]}]}
                """)
        case ("GET", "/api/v1/images/models/test/vector/endpoints"):
            return json("""
                {"id":"test/vector","endpoints":[{"provider_tag":"route-one",
                  "supported_parameters":{"output_format":{"type":"enum","values":["svg"]}},
                  "pricing":[{"billable":"output_image","unit":"image","cost_usd":"0.08"}]}]}
                """)
        case ("GET", "/api/v1/images/models/test/cleanup/endpoints"):
            return json("""
                {"id":"test/cleanup","endpoints":[{"provider_tag":"route-one",
                 "supported_parameters":{"input_references":{"min":1,"max":1}},
                 "pricing":[{"billable":"output_image","unit":"image","cost_usd":"0.04"}]}]}
                """)
        case ("GET", "/api/v1/videos/models"):
            return json(Fixture.video)
        case ("GET", "/api/v1/models/test/video/endpoints"):
            return json(Fixture.genericEndpoint)
        case ("GET", "/api/v1/models/bytedance/seedance-2.0/endpoints"):
            return json("""
                {"data":{"id":"bytedance/seedance-2.0","endpoints":[{"tag":"seed"}]}}
                """)
        case ("GET", "/api/v1/key"):
            #expect(bearer == "Bearer mock-key")
            return json(Fixture.key)
        case ("POST", "/api/v1/images"):
            posted += 1
            #expect(bearer == "Bearer mock-key")
            let payload = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Any]
            let provider = payload?["provider"] as? [String: Any]
            #expect(provider?["only"] as? [String] == ["route-one"])
            #expect(provider?["allow_fallbacks"] as? Bool == false)
            #expect(payload?["n"] as? Int == 1)
            if payload?["model"] as? String == "test/cleanup" {
                let inputs = payload?["input_references"] as? [[String: Any]]
                #expect(inputs?.count == 1)
                let source = inputs?.first?["image_url"] as? [String: String]
                sentReference = source?["url"]
            }
            switch mode {
            case .ambiguous: throw GenerationError.connection
            case .rejected: return .init(status: 402)
            case .retrySigned:
                return json("""
                    {"data":[{"url":"https://assets.example.com/fixture?temporary-token=sensitive"}],"usage":{"cost":0.012}}
                    """)
            case .svg, .hostileSVG:
                let vector = mode == .svg ? Fixture.svg : "<svg><image href=\"https://assets.example.com/x\"/></svg>"
                return json("""
                    {"data":[{"b64_json":"\(Data(vector.utf8).base64EncodedString())"}],"usage":{"cost":"0.07"}}
                    """)
            case .gif:
                return json("""
                    {"data":[{"b64_json":"\(Fixture.gif.base64EncodedString())"}],"usage":{"cost":"0.012"}}
                    """)
            default:
                return json("""
                    {"id":"gen-fixture","data":[{"b64_json":"\(Fixture.png.base64EncodedString())"}],"usage":{"cost":"0.012"}}
                    """)
            }
        case ("POST", "/api/v1/videos"):
            posted += 1
            #expect(bearer == "Bearer mock-key")
            let payload = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Any]
            let provider = payload?["provider"] as? [String: Any]
            #expect(provider?["only"] as? [String] == ["route-one"])
            #expect(provider?["allow_fallbacks"] == nil)
            if payload?["model"] as? String == "black-forest-labs/flux-video-edit" {
                #expect(payload?["duration"] == nil)
                #expect(payload?["resolution"] == nil)
                let inputs = payload?["input_references"] as? [[String: Any]]
                #expect(inputs?.count == 1)
                #expect(inputs?.first?["type"] as? String == "video_url")
                let source = inputs?.first?["video_url"] as? [String: String]
                sentReference = source?["url"]
            }
            let frames = payload?["frame_images"] as? [[String: Any]]
            let ref = frames?.first?["image_url"] as? [String: String]
            sentFirstFrame = frames?.first?["frame_type"] as? String == "first_frame" &&
                ref?["url"]?.hasPrefix("data:image/") == true
            return json("""
                {"id":"video-123","polling_url":"https://openrouter.ai/api/v1/videos/video-123","status":"pending","usage":{"cost":0}}
                """, status: 202)
        case ("GET", "/api/v1/videos/video-123"):
            #expect(bearer == "Bearer mock-key")
            return json("""
                {"id":"video-123","status":"completed","unsigned_urls":["https://openrouter.ai/api/v1/videos/video-123/content?index=0"],
                 "usage":{"cost":0.61}}
                """)
        case ("GET", "/api/v1/videos/video-123/content"):
            contentDownloads += 1
            authorizedVideo = bearer == "Bearer mock-key" && url.query == "index=0"
            let directory = try fixtureDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let video = directory.appending(path: "generated.mp4")
            try await writeTestVideo(to: video)
            return .init(status: 200, body: try Data(contentsOf: video))
        default:
            Issue.record("Unexpected fixture route: \(url.path)")
            return .init(status: 404)
        }
    }

    private func json(_ response: String, status: Int = 200) -> GenerationHTTPResponse {
        .init(status: status, body: Data(response.utf8))
    }
}

private func fixtureDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "LuttyGeneration-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func cost(_ text: String) -> Decimal { Decimal(string: text)! }

private var imageRequest: GenerationRequest {
    .init(modelID: "test/image", kind: .image, prompt: "Café at dusk", outputFormat: "png", quality: "low")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterDiscoveryQuoteAndImageDownload() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // The first attempt to download the picture fails.
    let router = RouterFixture(.retrySigned)
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let images = try await service.models(kind: .image)
    #expect(images.map(\.id) == ["test/image", "test/cleanup"])
    #expect(try await service.models(kind: .svg).map(\.id) == ["test/vector"])
    let details = try await service.details(for: try #require(images.first))
    #expect(details.providers == ["route-one", "route-two"])
    try await service.setBudget(GenerationBudget(perJobUSD: 1, periodUSD: 5))
    let before = try await service.budgetSnapshot()
    #expect(before.budget.periodUSD == 5)
    #expect(before.periodSpendUSD == 0)
    let quote = try await service.plan(imageRequest)
    #expect(quote.provider == "route-one")
    #expect(quote.estimatedUSD == cost("0.02"))
    let job = try await service.submit(quote, maxCostUSD: cost("0.02"))
    #expect(job.state == .completed)
    #expect(job.actualUSD == cost("0.012"))
    #expect(job.reservedUSD == 0)
    #expect(try await service.budgetSnapshot().periodSpendUSD == cost("0.012"))
    #expect(try Data(contentsOf: #require(job.resultFiles.first)) == Fixture.png)
    let seen = await router.observations()
    #expect(seen.signedSeparate)
    // Only the download is tried again, never the paid request.
    #expect(seen.posts == 1)
    let key = try await service.keyUsage()
    #expect(key.limitUSD == 5)
    #expect(key.remainingUSD == cost("4.972"))

    let reader = try GenerationService(apiKey: nil, directory: directory, transport: router)
    #expect(try await reader.download(job.id).resultFiles == job.resultFiles)
    let stored = try Data(contentsOf: directory.appending(path: "jobs.sqlite"))
    #expect(stored.range(of: Data("Café at dusk".utf8)) == nil)
    #expect(stored.range(of: Data("mock-key".utf8)) == nil)
    #expect(stored.range(of: Data("temporary-token".utf8)) == nil)
}

enum UnusableQuote: CaseIterable {
    case priceRose, noPublishedMaximum, providerTagShared, maximumBelowQuote, expired
}

@Test(.fastTest, .timeLimit(.minutes(1)), arguments: UnusableQuote.allCases)
func openRouterQuoteMustBeBoundedAndRefreshed(problem: UnusableQuote) async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture(problem == .noPublishedMaximum ? .uncertain : problem == .providerTagShared ? .duplicateTag : .inline)
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    var request = imageRequest
    if problem == .noPublishedMaximum { (request.outputFormat, request.quality) = (nil, nil) }
    var quote = try await service.plan(request)
    var maximum: Decimal = 1
    let refusal: GenerationError
    switch problem {
    case .priceRose:
        await router.increasePrice()
        refusal = .quoteChanged
    case .noPublishedMaximum, .providerTagShared:
        #expect(quote.upperBoundUSD == nil)
        #expect(!quote.canSubmit)
        refusal = .uncertainCost
    case .maximumBelowQuote:
        #expect(quote.upperBoundUSD == cost("0.02"))
        maximum = cost("0.0199")
        refusal = .budgetExceeded
    case .expired:
        quote = GenerationQuote(request: quote.request, provider: quote.provider, estimatedUSD: quote.estimatedUSD,
                                upperBoundUSD: quote.upperBoundUSD, expiresAt: Date(timeIntervalSinceNow: -1),
                                warnings: quote.warnings)
        refusal = .quoteExpired
    }
    await #expect(throws: refusal) { try await service.submit(quote, maxCostUSD: maximum) }
    #expect(await router.observations().posts == 0)
    #expect(try await service.jobs().isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterBudgetIsSharedAndAmbiguousPostIsNeverRetried() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture(.ambiguous)
    let app = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let cli = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let quote = try await app.plan(imageRequest)
    #expect(quote.upperBoundUSD == cost("0.02"))

    // Limits set in two places at once are both kept.
    async let perJob = app.updateBudget { $0.perJobUSD = cost("0.0199") }
    async let period = cli.updateBudget { $0.periodUSD = cost("0.03") }
    _ = try await (perJob, period)
    let limits = GenerationBudget(perJobUSD: cost("0.0199"), periodUSD: cost("0.03"))
    #expect(try await app.budget() == limits)
    #expect(try await cli.budget() == limits)

    // A run that could pass a limit is refused before anything is sent, also when the limit is for that run only.
    await #expect(throws: GenerationError.budgetExceeded) { try await cli.submit(quote, maxCostUSD: 1) }
    try await app.setBudget(.init(perJobUSD: cost("0.02"), periodUSD: cost("0.03")))
    for limit in [GenerationBudget(perJobUSD: cost("0.0199")), GenerationBudget(periodUSD: cost("0.0199"))] {
        await #expect(throws: GenerationError.budgetExceeded) {
            try await app.submit(quote, maxCostUSD: 1, budget: limit)
        }
    }
    #expect(await router.observations().posts == 0)
    #expect(try await app.jobs().isEmpty)

    // Either of two runs fits, but not both.
    let first = Task { try await app.submit(quote, maxCostUSD: 1) }
    let second = Task { try await cli.submit(quote, maxCostUSD: 1) }
    let results = await [first.result, second.result]
    let sent = results.compactMap { try? $0.get() }
    #expect(sent.count == 1)
    for case .failure(let error) in results { #expect(error as? GenerationError == .budgetExceeded) }
    let job = try #require(sent.first)

    // The connection dropped, so nobody knows whether it was charged. It keeps its share and is never sent again.
    #expect(job.state == .unresolved)
    #expect(job.reservedUSD == cost("0.02"))
    #expect(try await cli.wait(job.id).id == job.id)
    #expect(await router.observations().posts == 1)

    // A run that uses the limit up exactly is allowed, and the next is not.
    try await app.setBudget(.init(perJobUSD: cost("0.02"), periodUSD: cost("0.04")))
    #expect(try await app.submit(quote, maxCostUSD: 1).reservedUSD == cost("0.02"))
    await #expect(throws: GenerationError.budgetExceeded) { try await cli.submit(quote, maxCostUSD: 1) }
    #expect(await router.observations().posts == 2)
    #expect(try await cli.jobs().count == 2)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterRejectedSubmissionReleasesBudget() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture(.rejected)
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let quote = try await service.plan(imageRequest)
    try await service.setBudget(.init(periodUSD: cost("0.02")))

    // Nothing is sent or set aside when the key can't be read.
    let locked = try GenerationService(apiKey: nil, directory: directory, transport: router,
                                       loadAPIKey: { throw GopassCredential.Failure.unlock })
    await #expect(throws: GopassCredential.Failure.unlock) { try await locked.submit(quote, maxCostUSD: 1) }
    #expect(try await service.jobs().isEmpty)
    #expect(await router.observations().posts == 0)

    for _ in 0 ..< 2 {
        let job = try await service.submit(quote, maxCostUSD: 1)
        #expect(job.state == .failed)
        #expect(job.actualUSD == 0)
        #expect(job.reservedUSD == 0)
    }
    #expect(await router.observations().posts == 2)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func openRouterVideoResumesAndDownloadsWithAuthorizedContentEndpoint() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // Looking for unfinished jobs leaves no record behind.
    #expect(try GenerationService.unfinishedJobs(directory: directory).isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

    let reference = directory.appending(path: "Reference.png")
    try Fixture.png.write(to: reference)
    let router = RouterFixture()
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let request = GenerationRequest(modelID: "test/video", kind: .video, prompt: "A still picture comes alive",
                                    references: [.init(file: reference, role: .firstFrame)])
    let quote = try await service.plan(request)
    #expect(quote.estimatedUSD == cost("0.73"))
    #expect(quote.upperBoundUSD == cost("0.81"))
    let submitted = try await service.submit(quote, maxCostUSD: 1)
    #expect(submitted.reservedUSD == cost("0.81"))
    #expect(submitted.actualUSD == nil)
    #expect(submitted.state == .pending)
    #expect(submitted.remoteID == "video-123")
    #expect(await router.observations().firstFrameSent)
    #expect(try GenerationService.unfinishedJobs(directory: directory) == [submitted.id])

    // Lutty stops waiting. The job goes on, and is found again after a relaunch.
    let interrupted = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await service.wait(submitted.id)
    }
    await #expect(throws: CancellationError.self) { try await interrupted.value }
    #expect(try await service.job(submitted.id).state == .pending)
    let reopened = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let ready = try await reopened.wait(submitted.id)
    #expect(ready.state == .ready)
    #expect(ready.actualUSD == cost("0.61"))
    #expect(try GenerationService.unfinishedJobs(directory: directory).isEmpty)
    let checked = await router.observations()
    #expect(checked.posts == 1)
    #expect(checked.contentDownloads == 0)

    let done = try await reopened.download(submitted.id)
    #expect(done.state == .completed)
    #expect(done.resultFiles.first?.pathExtension == "mp4")
    #expect(await router.observations().videoAuth)
    #expect(await router.observations().posts == 1)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterSVGPreservesVectorAndPublishesPNGAndRejectsHostileSVG() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let request = GenerationRequest(modelID: "test/vector", kind: .svg, prompt: "Gradient geometries")
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: RouterFixture(.svg))
    let quote = try await service.plan(request)
    #expect(quote.request.outputFormat == "svg")
    let result = try await service.submit(quote, maxCostUSD: 1)
    #expect(result.state == .completed)
    #expect(result.resultFiles.map(\.pathExtension) == ["svg", "png"])
    let original = try #require(result.resultFiles.first)
    #expect(try String(contentsOf: original, encoding: .utf8) == Fixture.svg)
    let preview = try #require(result.resultFiles.last)
    let source = try #require(CGImageSourceCreateWithURL(preview as CFURL, nil))
    let png = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(png.width == 48)
    #expect(png.height == 32)

    let unsafe = try GenerationService(apiKey: "mock-key", directory: directory, transport: RouterFixture(.hostileSVG))
    let unsafeQuote = try await unsafe.plan(request)
    let rejected = try await unsafe.submit(unsafeQuote, maxCostUSD: 1)
    #expect(rejected.state == .failed)
    #expect(rejected.resultFiles.isEmpty)
    #expect(rejected.actualUSD == cost("0.07"))

    // An animation is kept as it is, with its first frame beside it to edit.
    let animated = try GenerationService(apiKey: "mock-key", directory: directory, transport: RouterFixture(.gif))
    let animation = try await animated.submit(
        animated.plan(GenerationRequest(modelID: "test/image", kind: .image, prompt: "A moving icon")), maxCostUSD: 1)
    #expect(animation.state == .completed)
    #expect(animation.resultFiles.map(\.pathExtension) == ["gif", "png"])
    #expect(try Data(contentsOf: #require(animation.resultFiles.first)) == Fixture.gif)
}

private func stagedResult(in directory: URL, bytes: Data, ext: String) throws -> (StoredGenerationJob, URL) {
    let id = UUID()
    let job = GenerationJob(id: id, createdAt: Date(), kind: .image, modelID: "test/image", provider: nil,
                            state: .ready, reservedUSD: 0, actualUSD: cost("0.01"))
    let stored = StoredGenerationJob(job: job, destination: directory, stagedExtension: ext,
                                     publicationKey: Data(repeating: 0x1C, count: 32))
    let ledger = try GenerationLedger(url: directory.appending(path: "jobs.sqlite"))
    try ledger.reserve(stored, narrowedBy: GenerationBudget())
    let staging = directory.appending(path: "staging")
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
    let staged = staging.appending(path: "\(id.uuidString).media")
    try bytes.write(to: staged)
    #expect(try GenerationMedia.imageExtension(at: staged, expected: .image) == ext)
    return (stored, staged)
}

@Test(.fastTest, .timeLimit(.minutes(1)), arguments: [false, true])
func generationPublicationPreservesStageOnOccupiedResult(fileIsDirectory: Bool) async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (record, staged) = try stagedResult(in: directory, bytes: Fixture.png, ext: "png")
    let final = directory.appending(path: "generated-" + record.job.id.uuidString.lowercased())
    let result = final.appending(path: "result.png")
    let otherBytes = Data("different output".utf8)
    try FileManager.default.createDirectory(at: final, withIntermediateDirectories: false)
    if fileIsDirectory {
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: false)
    } else {
        try otherBytes.write(to: result)
    }
    let router = RouterFixture()
    let service = try GenerationService(apiKey: nil, directory: directory, transport: router)
    await #expect(throws: GenerationError.publicationConflict(final.path)) {
        try await service.download(record.job.id)
    }
    let current = try await service.job(record.job.id)
    #expect(current.state == .ready && current.resultFiles.isEmpty)
    #expect(try Data(contentsOf: staged) == Fixture.png)
    if fileIsDirectory {
        #expect(try result.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
    } else {
        #expect(try Data(contentsOf: result) == otherBytes)
    }
    try FileManager.default.moveItem(at: final, to: directory.appending(path: "saved-conflict"))
    let published = try await service.download(record.job.id)
    #expect(published.state == .completed)
    #expect(try Data(contentsOf: #require(published.resultFiles.first)) == Fixture.png)
    #expect(!FileManager.default.fileExists(atPath: staged.path))
    #expect(await router.observations().posts == 0)
}

@Test(.fastTest, .timeLimit(.minutes(1)))
func generationPublicationAuthenticatesConcurrentResultAndRecoversAfterRestart() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (record, staged) = try stagedResult(in: directory, bytes: Fixture.gif, ext: "gif")
    // Publish twice with the ledger still in its pre-commit state, as if a process exited after rename.
    async let first = GenerationMedia.publish(staged: staged, record: record)
    async let second = GenerationMedia.publish(staged: staged, record: record)
    let (urls, repeated) = try await (first, second)
    #expect(urls == repeated)
    #expect(urls.map(\.pathExtension) == ["gif", "png"])
    let preview = try #require(urls.last)
    let authentic = try Data(contentsOf: preview)
    try Fixture.png.write(to: preview, options: .atomic)
    let router = RouterFixture()
    let resumed = try GenerationService(apiKey: nil, directory: directory, transport: router)
    await #expect(throws: GenerationError.publicationConflict(preview.deletingLastPathComponent().path)) {
        try await resumed.download(record.job.id)
    }
    #expect(try Data(contentsOf: staged) == Fixture.gif)
    try authentic.write(to: preview, options: .atomic)
    // A directory at an authenticated filename also fails despite a valid neighboring receipt.
    try FileManager.default.removeItem(at: preview)
    try FileManager.default.createDirectory(at: preview, withIntermediateDirectories: false)
    await #expect(throws: GenerationError.publicationConflict(preview.deletingLastPathComponent().path)) {
        try await resumed.download(record.job.id)
    }
    try FileManager.default.removeItem(at: preview)
    try authentic.write(to: preview, options: .withoutOverwriting)
    let completed = try await resumed.download(record.job.id)
    #expect(completed.state == .completed && completed.resultFiles == urls)
    #expect(!FileManager.default.fileExists(atPath: staged.path))
    #expect(await router.observations().posts == 0)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterPriceBoundsRequireKnownDimensionsAndDuration() async throws {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let model = try decoder.decode(CatalogModel.self, from: Data("""
        {"id":"bytedance/seedance-2.0","name":"Seedance","supported_sizes":["1280x720","1080x1920"],
         "pricing_skus":{"video_tokens":"0.000007"}}
        """.utf8))
    var request = GenerationRequest(modelID: model.id, kind: .video, prompt: "Clouds",
                                    resolution: "720p", duration: -1)
    #expect(model.videoPrice(request).cap == nil)
    request.duration = 4
    #expect(model.videoPrice(request).cap == cost("1.3608"))

    let endpoint = try decoder.decode(ImageEndpoint.self, from: Data("""
        {"supported_parameters":{"quality":{"values":["low","high"]}},
         "pricing":[{"billable":"output_image","unit":"image","variant":"low","cost_usd":"0.02"},
                    {"billable":"output_image","unit":"image","variant":"low_4k","cost_usd":"0.08"}]}
        """.utf8))
    #expect(endpoint.quote(imageRequest).cap == cost("0.08"))
    #expect(throws: (any Error).self) { try decoder.decode(Money.self, from: Data(#""0.00junk""#.utf8)) }

    // Without published lengths and sizes, the model's documented ones set the price.
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = try GenerationService(apiKey: nil, directory: directory, transport: RouterFixture())
    let seedance = try await service.models(kind: .video).first { $0.id == "bytedance/seedance-2.0" }
    #expect(seedance?.durations == Array(4 ... 15))
    #expect(seedance?.resolutions.contains("4K") == true)
    let quote = try await service.plan(.init(modelID: "bytedance/seedance-2.0", kind: .video, prompt: "Autumn cloud motion"))
    #expect(quote.provider == "seed")
    #expect(quote.request.duration == 4)
    #expect(quote.request.resolution == "480p")
    #expect(quote.estimatedUSD == cost("0.281232"))
    #expect(quote.upperBoundUSD == cost("0.281232"))
}

enum CleanupSource: CaseIterable {
    case clipFrame, photoWithLocation, sonyRAW
}

/// Where a picture was taken, in either place a file can say it.
private func location(in picture: CGImageSource) -> Any? {
    let properties = CGImageSourceCopyPropertiesAtIndex(picture, 0, nil) as? [CFString: Any]
    if let gps = properties?[kCGImagePropertyGPSDictionary] { return gps }
    return CGImageSourceCopyMetadataAtIndex(picture, 0, nil).flatMap {
        CGImageMetadataCopyStringValueWithPath($0, nil, "exif:GPSLatitude" as CFString)
    }
}

private func cameraModel(in picture: CGImageSource) -> String? {
    let properties = CGImageSourceCopyPropertiesAtIndex(picture, 0, nil) as? [CFString: Any]
    return (properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String
}

private func writePhotoWithLocation(to url: URL) throws {
    let frame = CGRect(x: 0, y: 0, width: 16, height: 16)
    let image = try #require(GradeEngine().context.createCGImage(flatPicture([0.5, 0.5, 0.5], in: frame), from: frame))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
                                        kCGImagePropertyGPSLongitude: 0.12, kCGImagePropertyGPSLongitudeRef: "W"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
    ] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)), arguments: CleanupSource.allCases)
func openRouterCleanupSendsOnlyTheChosenFrameAfterApproval(from kind: CleanupSource) async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let reference: GenerationReference
    switch kind {
    case .clipFrame:
        let clip = directory.appending(path: "source.mp4")
        try await writeTestVideo(to: clip) { _ in (128, 128, 128) }
        reference = .init(file: clip, role: .reference, videoFrame: .init(seconds: 0.5, input: .display))
    case .photoWithLocation:
        let photo = directory.appending(path: "source.jpg")
        try writePhotoWithLocation(to: photo)
        let original = try #require(CGImageSourceCreateWithURL(photo as CFURL, nil))
        try #require(location(in: original) != nil)
        try #require(cameraModel(in: original) == "Test Camera")
        reference = .init(file: photo, role: .reference)
    case .sonyRAW:
        let raw = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Samples/Extra/Sony-RX100V-Flower.ARW")
        try #require(FileManager.default.fileExists(atPath: raw.path))
        reference = .init(file: raw, role: .reference)
    }

    let router = RouterFixture()
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let editable = try await service.models(kind: .image).first { $0.id == "test/cleanup" }
    #expect(editable?.maximumReferences == 1)
    let quote = try await service.plan(.init(modelID: "test/cleanup", kind: .image, prompt: "Reduce noise",
                                             references: [reference]))
    #expect(quote.upperBoundUSD == cost("0.04"))
    #expect(await router.observations().posts == 0)

    let result = try await service.submit(quote, maxCostUSD: cost("0.04"))
    #expect(result.state == .completed)
    #expect(await router.observations().posts == 1)
    let inline = try #require(await router.submittedReference())
    let header = try #require(inline.firstRange(of: ";base64,"))
    #expect(["data:image/jpeg", "data:image/png"].contains(inline[..<header.lowerBound]))
    let bytes = try #require(Data(base64Encoded: String(inline[header.upperBound...])))
    let sent = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
    #expect(CGImageSourceGetCount(sent) == 1)
    #expect(location(in: sent) == nil)
    if kind == .sonyRAW {
        withKnownIssue("A RAW is sent with the metadata of its file, which can include a location") {
            #expect(cameraModel(in: sent) == nil)
        }
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(sent, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 1600)
    } else {
        #expect(cameraModel(in: sent) == nil)
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func openRouterVideoEditPricesSourceLengthAndSendsTheApprovedClip() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture()
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let source = directory.appending(path: "source.mp4")
    try await writeTestVideo(to: source) { _ in (128, 128, 128) }
    let editor = try await service.models(kind: .video).first { $0.id == "black-forest-labs/flux-video-edit" }
    #expect(editor?.referenceRoles == [.sourceVideo])
    var request = GenerationRequest(modelID: try #require(editor?.id), kind: .video, prompt: "Reduce artifacts",
                                    references: [.init(file: source, role: .sourceVideo)])
    let seconds = try await GenerationMedia.videoEditDuration(source)
    let quote = try await service.plan(request)
    #expect(quote.request.duration == seconds)
    #expect(quote.request.stripReferenceMetadata == false)
    #expect(quote.upperBoundUSD == Decimal(seconds) * cost("0.03"))
    #expect(await router.observations().posts == 0)

    request.references = nil
    await #expect(throws: GenerationError.self) { try await service.plan(request) }
    #expect(await router.observations().posts == 0)

    let job = try await service.submit(quote, maxCostUSD: try #require(quote.upperBoundUSD))
    #expect(job.state == .pending)
    let inline = try #require(await router.submittedReference())
    let prefix = "data:video/mp4;base64,"
    #expect(inline.hasPrefix(prefix))
    #expect(try Data(base64Encoded: String(inline.dropFirst(prefix.count))) == Data(contentsOf: source))
}
