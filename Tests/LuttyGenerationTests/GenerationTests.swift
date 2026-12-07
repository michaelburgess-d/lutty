import Darwin
import Foundation
import ImageIO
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

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterDownloadPublishRefusesToOverwriteExistingFileOrSymlink() throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }

    let staged = directory.appending(path: "downloaded.tmp")
    let destination = directory.appending(path: "published.bin")
    let payload = Data("fresh-download".utf8)
    try payload.write(to: staged)
    try OpenRouterTransport.publishDownloadedFile(staged, to: destination)
    #expect(try Data(contentsOf: destination) == payload)
    #expect(!FileManager.default.fileExists(atPath: staged.path))

    let second = directory.appending(path: "second.tmp")
    try Data("overwrite-attempt".utf8).write(to: second)
    var caught: NSError?
    do {
        try OpenRouterTransport.publishDownloadedFile(second, to: destination)
    } catch {
        caught = error as NSError
    }
    let existingError = try #require(caught)
    #expect(existingError.domain == NSPOSIXErrorDomain)
    #expect(existingError.code == Int(EEXIST))
    #expect(try Data(contentsOf: destination) == payload)

    let danglingLink = directory.appending(path: "dangling.bin")
    try FileManager.default.createSymbolicLink(atPath: danglingLink.path, withDestinationPath: directory.appending(path: "missing-target").path)
    var linkCaught: NSError?
    do {
        try OpenRouterTransport.publishDownloadedFile(second, to: danglingLink)
    } catch {
        linkCaught = error as NSError
    }
    let linkError = try #require(linkCaught)
    #expect(linkError.domain == NSPOSIXErrorDomain)
    #expect(linkError.code == Int(EEXIST))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: danglingLink.path) == directory.appending(path: "missing-target").path)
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
    enum ImageMode: Sendable { case inline, signed, retrySigned, duplicateTag, uncertain, ambiguous, rejected, svg, hostileSVG, gif }
    private let mode: ImageMode
    private var posted: Int = 0
    private var sawSigned = false
    private var signedAttempts = 0
    private var authorizedVideo = false
    private var frameMetadataStripped = false
    private var cleanupReference: String?
    private var changedPrice = false

    init(_ mode: ImageMode = .inline) { self.mode = mode }

    func observations() -> (posts: Int, signedSeparate: Bool, videoAuth: Bool, stripped: Bool) {
        (posted, sawSigned, authorizedVideo, frameMetadataStripped)
    }

    func increasePrice() { changedPrice = true }
    func submittedCleanupReference() -> String? { cleanupReference }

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
                cleanupReference = source?["url"]
            }
            switch mode {
            case .ambiguous: throw GenerationError.connection
            case .rejected: return .init(status: 402)
            case .signed, .retrySigned:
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
                cleanupReference = source?["url"]
            }
            let frames = payload?["frame_images"] as? [[String: Any]]
            let ref = frames?.first?["image_url"] as? [String: String]
            frameMetadataStripped = frames?.first?["frame_type"] as? String == "first_frame" &&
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
    let router = RouterFixture(.signed)
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let images = try await service.models(kind: .image)
    #expect(images.map(\.id) == ["test/image", "test/cleanup"])
    #expect(try await service.models(kind: .svg).map(\.id) == ["test/vector"])
    let details = try await service.details(for: try #require(images.first))
    #expect(details.providers == ["route-one", "route-two"])
    let quote = try await service.plan(imageRequest)
    #expect(quote.provider == "route-one")
    #expect(quote.estimatedUSD == cost("0.02"))
    let job = try await service.submit(quote, maxCostUSD: cost("0.02"))
    #expect(job.state == .completed)
    #expect(job.actualUSD == cost("0.012"))
    #expect(job.reservedUSD == 0)
    #expect(try Data(contentsOf: #require(job.resultFiles.first)) == Fixture.png)
    #expect(await router.observations().signedSeparate)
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

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterQuoteMustBeBoundedAndRefreshed() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let changing = RouterFixture()
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: changing)
    let quote = try await service.plan(imageRequest)
    await changing.increasePrice()
    await #expect(throws: GenerationError.quoteChanged) {
        try await service.submit(quote, maxCostUSD: 1)
    }
    #expect(await changing.observations().posts == 0)

    let uncertainDirectory = directory.appending(path: "uncertain")
    let uncertain = RouterFixture(.uncertain)
    let alternative = try GenerationService(apiKey: "mock-key", directory: uncertainDirectory, transport: uncertain)
    let estimate = try await alternative.plan(.init(modelID: "test/image", kind: .image, prompt: "Forest"))
    #expect(estimate.upperBoundUSD == nil)
    #expect(!estimate.canSubmit)
    await #expect(throws: GenerationError.uncertainCost) {
        try await alternative.submit(estimate, maxCostUSD: 1)
    }
    #expect(await uncertain.observations().posts == 0)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterLookupFailureLeavesNoChargeReservation() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture()
    let service = try GenerationService(apiKey: nil, directory: directory, transport: router,
                                        loadAPIKey: { throw GopassCredential.Failure.unlock })
    let quote = try await service.plan(imageRequest)
    await #expect(throws: GopassCredential.Failure.unlock) {
        _ = try await service.submit(quote, maxCostUSD: cost("0.02"))
    }
    #expect(try await service.jobs().isEmpty)
    #expect(await router.observations().posts == 0)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterBudgetIsSharedAndAmbiguousPostIsNeverRetried() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture(.ambiguous)
    let app = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let cli = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    try await app.setBudget(.init(periodUSD: cost("0.03")))
    #expect(try await cli.budget().periodUSD == cost("0.03"))
    let quote = try await app.plan(imageRequest)

    let first = Task { try await app.submit(quote, maxCostUSD: 1) }
    let second = Task { try await cli.submit(quote, maxCostUSD: 1) }
    let results = await [first.result, second.result]
    let job = try #require(results.compactMap { try? $0.get() }.first)
    #expect(results.compactMap { try? $0.get() }.count == 1)
    #expect(job.state == .unresolved)
    #expect(job.reservedUSD == cost("0.02"))
    #expect(try await cli.wait(job.id).id == job.id)
    #expect(await router.observations().posts == 1)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterRejectedSubmissionReleasesBudget() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture(.rejected)
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let quote = try await service.plan(imageRequest)
    try await service.setBudget(.init(periodUSD: cost("0.02")))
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
    let reopened = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let ready = try await reopened.wait(submitted.id)
    #expect(ready.state == .ready)
    #expect(ready.actualUSD == cost("0.61"))
    let done = try await reopened.download(submitted.id)
    #expect(done.state == .completed)
    #expect(done.resultFiles.first?.pathExtension == "mp4")
    #expect(await router.observations().videoAuth)
    #expect(await router.observations().stripped)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterSeedanceUsesPublishedDimensionsForUpperBound() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = try GenerationService(apiKey: nil, directory: directory, transport: RouterFixture())
    let model = try await service.models(kind: .video).first { $0.id == "bytedance/seedance-2.0" }
    #expect(model?.durations == Array(4 ... 15))
    #expect(model?.resolutions.contains("4K") == true)
    let request = GenerationRequest(modelID: "bytedance/seedance-2.0", kind: .video, prompt: "Autumn cloud motion")
    let quote = try await service.plan(request)
    #expect(quote.provider == "seed")
    #expect(quote.request.duration == 4)
    #expect(quote.request.resolution == "480p")
    #expect(quote.estimatedUSD == cost("0.281232"))
    #expect(quote.upperBoundUSD == cost("0.281232"))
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
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterPreservesGIFAndProvidesEditableFirstFrame() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: RouterFixture(.gif))
    let request = GenerationRequest(modelID: "test/image", kind: .image, prompt: "A moving icon")
    let result = try await service.submit(service.plan(request), maxCostUSD: 1)
    #expect(result.state == .completed)
    #expect(result.resultFiles.map(\.pathExtension) == ["gif", "png"])
    #expect(try Data(contentsOf: #require(result.resultFiles.first)) == Fixture.gif)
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

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterPriceBoundsRequireKnownDimensionsAndDuration() throws {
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
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterSharedTagCannotAuthorizeOneEndpointPrice() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture(.duplicateTag)
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let quote = try await service.plan(imageRequest)
    #expect(!quote.canSubmit)
    #expect(await router.observations().posts == 0)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterTransientImageDownloadRetriesOnlyTheGET() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture(.retrySigned)
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let quote = try await service.plan(imageRequest)
    #expect(try await service.submit(quote, maxCostUSD: 1).state == .completed)
    #expect(await router.observations().posts == 1)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterConcurrentBudgetEditsPreserveBothLimits() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = try GenerationService(apiKey: nil, directory: directory, transport: RouterFixture())
    let second = try GenerationService(apiKey: nil, directory: directory, transport: RouterFixture())
    async let jobCap = first.updateBudget { $0.perJobUSD = 1 }
    async let periodCap = second.updateBudget { $0.periodUSD = 2 }
    _ = try await (jobCap, periodCap)
    #expect(try await first.budget() == GenerationBudget(perJobUSD: 1, periodUSD: 2))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterCancelledLocalWaitLeavesJobResumable() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture()
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let quote = try await service.plan(.init(modelID: "test/video", kind: .video, prompt: "Moving clouds"))
    let job = try await service.submit(quote, maxCostUSD: 1)
    let interrupted = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await service.wait(job.id)
    }
    await #expect(throws: CancellationError.self) { try await interrupted.value }
    #expect(try await service.job(job.id).state == .pending)
    #expect(try await service.wait(job.id).state == .ready)
    #expect(await router.observations().posts == 1)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func openRouterCleanupSendsOnlyTheChosenFrameAfterApproval() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture()
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let source = directory.appending(path: "source.mp4")
    try await writeTestVideo(to: source) { _ in (128, 128, 128) }
    let frame = GenerationReference.VideoFrame(seconds: 0.5, input: .display)
    let editable = try await service.models(kind: .image).first { $0.id == "test/cleanup" }
    #expect(editable?.maximumReferences == 1)
    let request = GenerationRequest(modelID: "test/cleanup", kind: .image, prompt: "Reduce noise",
                                    references: [.init(file: source, role: .reference, videoFrame: frame)])
    let quote = try await service.plan(request)
    #expect(quote.upperBoundUSD == cost("0.04"))
    #expect(await router.observations().posts == 0)

    let result = try await service.submit(quote, maxCostUSD: cost("0.04"))
    #expect(result.state == .completed)
    #expect(await router.observations().posts == 1)
    let inline = try #require(await router.submittedCleanupReference())
    let prefix = "data:image/jpeg;base64,"
    #expect(inline.hasPrefix(prefix))
    let bytes = try #require(Data(base64Encoded: String(inline.dropFirst(prefix.count))))
    let image = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
    #expect(CGImageSourceGetCount(image) == 1)
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyGPSDictionary] == nil)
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
    let inline = try #require(await router.submittedCleanupReference())
    let prefix = "data:video/mp4;base64,"
    #expect(inline.hasPrefix(prefix))
    #expect(try Data(base64Encoded: String(inline.dropFirst(prefix.count))) == Data(contentsOf: source))
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func generationCleanupDevelopsTheSonyRAWReferenceToJPEG() throws {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Samples/Extra/Sony-RX100V-Flower.ARW")
    let prefix = "data:image/jpeg;base64,"
    let inline = try GenerationMedia.imageReference(source, stripMetadata: true)
    #expect(inline.hasPrefix(prefix))
    let bytes = try #require(Data(base64Encoded: String(inline.dropFirst(prefix.count))))
    let image = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyPixelWidth] as? Int == 1600)
    #expect(properties[kCGImagePropertyGPSDictionary] == nil)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openRouterBudgetSnapshotTracksRollingPeriodSpend() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let router = RouterFixture(.signed)
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    try await service.setBudget(GenerationBudget(perJobUSD: cost("1.00"), periodUSD: cost("5.00"), periodDays: 30))

    let initial = try await service.budgetSnapshot()
    #expect(initial.budget.periodUSD == cost("5.00"))
    #expect(initial.periodSpendUSD == .zero)

    let quote = try await service.plan(imageRequest)
    let job = try await service.submit(quote, maxCostUSD: cost("0.02"))
    let expectedCost = job.actualUSD ?? job.reservedUSD
    #expect(expectedCost == cost("0.012"))

    let after = try await service.budgetSnapshot()
    #expect(after.periodSpendUSD == expectedCost)
}
