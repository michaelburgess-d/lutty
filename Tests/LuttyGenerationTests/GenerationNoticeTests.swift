import Foundation
import Testing
@testable import LuttyGeneration

private let us = Locale(identifier: "en_US")
private func usd(_ text: String) -> Decimal { Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))! }

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudMoneyShowsTwoDecimalsAndNeverUnderstatesAMaximum() {
    #expect(GenerationMoney.text(usd("3.2"), locale: us) == "$3.20")
    #expect(GenerationMoney.text(usd("0.0039"), locale: us) == "less than $0.01")
    #expect(GenerationMoney.text(0, locale: us) == "$0.00")
    #expect(GenerationMoney.text(usd("0.4123"), rounding: .up, locale: us) == "$0.42")
    #expect(GenerationMoney.text(usd("0.0039"), rounding: .up, locale: us) == "$0.01")
    #expect(GenerationMoney.text(usd("1.239"), rounding: .down, locale: us) == "$1.23")
    #expect(GenerationMoney.exact(usd("0.00393216"), locale: us) == "$0.00393216")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudLimitStartsAtTwentyDollarsOnlyForAFirstConnection() {
    #expect(GenerationBudget.suggestedMonthlyUSD == 20)

    let first = GenerationLimitChoice(budget: .init(), alreadyConnected: false)
    #expect(first.limited)
    #expect(first.enteredUSD == 20)
    #expect(first.applied(to: .init()).periodUSD == 20)

    // Someone who already uses Cloud AI without a limit keeps it that way.
    let existing = GenerationLimitChoice(budget: .init(), alreadyConnected: true)
    #expect(!existing.limited)
    #expect(existing.applied(to: .init()).periodUSD == nil)

    let budget = GenerationBudget(perJobUSD: 2, periodUSD: 7, periodDays: 14)
    let kept = GenerationLimitChoice(budget: budget, alreadyConnected: true)
    #expect(kept.limited)
    #expect(kept.applied(to: budget) == budget)

    var none = first
    none.limited = false
    #expect(none.isValid)
    #expect(none.applied(to: budget) == .init(perJobUSD: 2, periodUSD: nil, periodDays: 14))
}

@Test(.fastTest, .timeLimit(.minutes(1)), arguments: ["", "0", "-3", "abc"])
func cloudLimitRejectsAnAmountThatIsNotMoney(_ typed: String) {
    var choice = GenerationLimitChoice(budget: .init(), alreadyConnected: false)
    choice.amount = typed
    #expect(!choice.isValid)
    // An unusable amount never quietly becomes "no limit".
    let budget = GenerationBudget(periodUSD: 9)
    #expect(choice.applied(to: budget).periodUSD == 9)
    #expect(choice.applied(to: .init()).periodUSD == 20)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudLimitIsSavedOnEveryFirstConnection() {
    // The sheet showed $20 and nobody touched it. It's still sent, also when an earlier attempt failed.
    let shown = GenerationLimitChoice(budget: .init(), alreadyConnected: false)
    #expect(shown.toSave(openedWith: shown, alreadyConnected: false) == shown)

    let existing = GenerationLimitChoice(budget: .init(periodUSD: 7), alreadyConnected: true)
    #expect(existing.toSave(openedWith: existing, alreadyConnected: true) == nil)
    var changed = existing
    changed.amount = "9"
    #expect(changed.toSave(openedWith: existing, alreadyConnected: true) == changed)
    changed.limited = false
    #expect(changed.toSave(openedWith: existing, alreadyConnected: true) == changed)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func gopassFailuresOfferToTryAgainUnlessTheKeyIsWrong() {
    let unlock = GenerationNotice.describing(GopassCredential.Failure.unlock, during: .connectingKey)
    #expect(unlock?.action == .tryAgain)
    let invalid = GenerationNotice.describing(GopassCredential.Failure.invalid, during: .connectingKey)
    #expect(invalid?.action == .replaceKey)
    let submitting = GenerationNotice.describing(GopassCredential.Failure.unlock, during: .submitting)
    #expect(submitting?.action != .tryAgain)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudLimitSaysWhatIsSpentAndWhatStops() {
    let budget = GenerationBudget(perJobUSD: 5, periodUSD: 20)
    #expect(budget.spentText(usd("3.2"), locale: us) == "$3.20 of $20.00 in the last 30 days")
    #expect(GenerationBudget().spentText(0, locale: us) == "$0.00 in the last 30 days")
    #expect(budget.blocks(usd("5"), spent: 15) == nil)
    #expect(budget.blocks(usd("5.01"), spent: 0) == .perRequest(5))
    #expect(budget.blocks(usd("5"), spent: usd("15.01")) == .period(remaining: usd("4.99")))
    #expect(GenerationBudget().blocks(1_000, spent: 1_000) == nil)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudMessagesNeverClaimWhatIsNotKnown() throws {
    let loading = try #require(GenerationNotice.describing(GenerationError.invalidResponse, during: .loadingModels))
    #expect(loading.text == "Couldn’t load models. OpenRouter didn’t answer as expected. Nothing was sent or charged.")
    #expect(loading.action == .tryAgain)

    let key = try #require(GenerationNotice.describing(GenerationError.http(401, retryAfter: nil), during: .connectingKey))
    #expect(key.title == "OpenRouter didn’t accept your key.")
    #expect(key.action == .replaceKey)
    #expect(key.details?.contains("401") == true)
    #expect(!key.text.contains("401"))

    // A storage failure can follow the paid request, so nothing is claimed and nothing invites a second one.
    for error in [GenerationError.storage as any Error, CocoaError(.fileWriteUnknown)] {
        let unknown = try #require(GenerationNotice.describing(error, during: .submitting))
        #expect(unknown.title == GenerationNotice.chargeUnknownTitle)
        #expect(!unknown.text.contains("Nothing was"))
        #expect(unknown.action == .checkOnOpenRouter)
    }
    // Checks made before anything is sent can say so.
    let changed = try #require(GenerationNotice.describing(GenerationError.quoteChanged, during: .submitting))
    #expect(changed.message.contains("Nothing was sent or charged."))
    #expect(GenerationNotice.describing(CancellationError(), during: .submitting) == nil)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudSubmittingNeverOffersToTryAgain() {
    let errors: [GenerationError] = [
        .missingCredential, .invalidRequest("x"), .invalidResponse, .connection, .http(401, retryAfter: nil),
        .http(402, retryAfter: nil), .http(403, retryAfter: nil), .http(429, retryAfter: 1), .http(500, retryAfter: nil),
        .quoteExpired, .quoteChanged, .uncertainCost, .budgetExceeded, .missingJob, .downloadUnavailable, .invalidMedia,
        .unsupportedSVG, .storage, .keychain(-25_300),
    ]
    for error in errors {
        #expect(GenerationNotice.describing(error, during: .submitting)?.action != .tryAgain)
        #expect(error.errorDescription?.contains("defensible") == false)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudPriceHintsReadPlainlyAndSortCheapestFirst() {
    #expect(GenerationPriceHint(amountUSD: usd("0.04"), basis: .from, unit: .image).text(locale: us) == "from about $0.04 per image")
    #expect(GenerationPriceHint(amountUSD: usd("0.35"), basis: .about, unit: .clip(seconds: 5)).text(locale: us) == "about $0.35 for 5 s")
    #expect(GenerationPriceHint(amountUSD: usd("0.804"), basis: .upTo, unit: .clip(seconds: 4)).text(locale: us) == "up to $0.81 for 4 s")
    #expect(GenerationPriceHint(amountUSD: usd("0.004"), basis: .about, unit: .image).text(locale: us) == "less than $0.01 per image")
    #expect(GenerationPriceHint(amountUSD: 0, basis: .about, unit: .image).text(locale: us) == "Free")
}

/// Answers from fixed text and records every request. It never opens a connection.
private actor QuietRouter: GenerationTransport {
    private(set) var requests: [String] = []
    private var finished = false

    func finish() { finished = true }

    func send(_ request: URLRequest, maximumBytes: Int, allowRedirects: Bool) async throws -> GenerationHTTPResponse {
        let method = request.httpMethod ?? "GET", path = request.url?.path ?? ""
        requests.append(method + " " + path)
        switch (method, path) {
        case ("GET", "/api/v1/videos/models"):
            return answer("""
                {"data":[{"id":"test/video","name":"Test Video","provider_tag":"one","supported_durations":[5],
                 "supported_resolutions":["720p"],"pricing_skus":{"duration_seconds":"0.07"}},
                 {"id":"test/unpriced","name":"Unpriced","provider_tag":"one","supported_durations":[5]}]}
                """)
        case ("GET", "/api/v1/images/models"):
            return answer("""
                {"data":[{"id":"test/image","name":"Test Image"},{"id":"test/tokens","name":"Tokens"},
                 {"id":"test/shared","name":"Shared"}]}
                """)
        case ("GET", "/api/v1/images/models/test/image/endpoints"):
            return answer("""
                {"id":"test/image","endpoints":[{"provider_tag":"one",
                 "supported_parameters":{"quality":{"type":"enum","values":["low","high"]}},
                 "pricing":[{"billable":"output_image","unit":"image","variant":"low","cost_usd":"0.04"},
                            {"billable":"output_image","unit":"image","variant":"high","cost_usd":"0.17"}]}]}
                """)
        case ("GET", "/api/v1/images/models/test/tokens/endpoints"):
            return answer("""
                {"id":"test/tokens","endpoints":[{"provider_tag":"one",
                 "pricing":[{"billable":"output_image","unit":"token","cost_usd":"0.00003"}]}]}
                """)
        case ("GET", "/api/v1/images/models/test/shared/endpoints"):
            return answer("""
                {"id":"test/shared","endpoints":[
                 {"provider_tag":"one","pricing":[{"billable":"output_image","unit":"image","cost_usd":"0.04"}]},
                 {"provider_tag":"one","pricing":[{"billable":"output_image","unit":"image","cost_usd":"0.09"}]}]}
                """)
        case ("POST", "/api/v1/videos"):
            return answer("""
                {"id":"video-1","polling_url":"https://openrouter.ai/api/v1/videos/video-1","status":"pending"}
                """, status: 202)
        case ("GET", "/api/v1/videos/video-1"):
            return answer("""
                {"id":"video-1","status":"\(finished ? "completed" : "in_progress")","usage":{"cost":0.35}}
                """)
        default:
            Issue.record("Unexpected request: \(method) \(path)")
            return .init(status: 404)
        }
    }

    func download(_ request: URLRequest, to destination: URL, maximumBytes: Int,
                  allowRedirects: Bool) async throws -> GenerationHTTPResponse {
        Issue.record("A status check must not download anything.")
        return .init(status: 404)
    }

    private func answer(_ text: String, status: Int = 200) -> GenerationHTTPResponse {
        .init(status: status, body: Data(text.utf8))
    }
}

private func scratch() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "LuttyNotice-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudPriceHintsUsePublishedPricesForTheChosenSettings() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = try GenerationService(apiKey: nil, directory: directory, transport: QuietRouter())
    let videos = try await service.models(kind: .video), images = try await service.models(kind: .image)
    let video = try #require(videos.first { $0.id == "test/video" })
    #expect(try await service.priceHint(for: video) == .init(amountUSD: usd("0.35"), basis: .about, unit: .clip(seconds: 5)))
    let unpriced = try #require(videos.first { $0.id == "test/unpriced" })
    #expect(try await service.priceHint(for: unpriced) == nil)

    let image = try #require(images.first { $0.id == "test/image" })
    #expect(try await service.priceHint(for: image) == .init(amountUSD: usd("0.04"), basis: .from, unit: .image))
    let high = GenerationRequest(modelID: "test/other", kind: .image, prompt: "", quality: "high")
    #expect(try await service.priceHint(for: image, like: high) == .init(amountUSD: usd("0.17"), basis: .about, unit: .image))
    // A price per token has no published maximum, so no figure is shown.
    let tokens = try #require(images.first { $0.id == "test/tokens" })
    #expect(try await service.priceHint(for: tokens) == nil)
    // Two endpoints under one provider name can't be told apart, so Lutty won't send this and shows no price.
    let shared = try #require(images.first { $0.id == "test/shared" })
    #expect(try await service.priceHint(for: shared) == nil)
    let quote = try await service.plan(.init(modelID: "test/shared", kind: .image, prompt: "Waves"))
    #expect(!quote.canSubmit)

    let hints = ["test/image": GenerationPriceHint(amountUSD: 1, basis: .about, unit: .image)]
    #expect(GenerationPriceHint.sorted([tokens, image], by: hints).map(\.id) == ["test/image", "test/tokens"])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unfinishedCloudJobsAreCheckedWithoutSendingOrDownloadingAgain() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    // Nothing has been made: no record appears just from looking.
    #expect(try GenerationService.unfinishedJobs(directory: directory).isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

    let router = QuietRouter()
    let service = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    let quote = try await service.plan(.init(modelID: "test/video", kind: .video, prompt: "Waves"))
    let sent = try await service.submit(quote, maxCostUSD: 1)
    #expect(try GenerationService.unfinishedJobs(directory: directory) == [sent.id])

    await router.finish()
    let reopened = try GenerationService(apiKey: "mock-key", directory: directory, transport: router)
    #expect(try await reopened.wait(sent.id).state == .ready)
    #expect(await router.requests.filter { $0.hasPrefix("POST") }.count == 1)
    #expect(try GenerationService.unfinishedJobs(directory: directory).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudModelTilesTellSimilarModelsApart() async throws {
    #expect(GenerationModel.trait(of: "FLUX 2 Schnell") == "Fast")
    #expect(GenerationModel.trait(of: "Veo 3.1 Fast") == nil)
    #expect(GenerationModel.trait(of: "GPT Image 1 Mini") == "Smaller, simpler")
    #expect(GenerationModel.trait(of: "Imagen Ultra") == "More detailed")
    #expect(GenerationModel.trait(of: "Seedream 4.5") == nil)
    let data = Data("""
        {"id":"google/veo-3.1-lite","name":"Google: Veo 3.1 Lite","description":"","kind":"video","providers":[],
         "resolutions":[],"aspectRatios":[],"durations":[],"qualities":[],"outputFormats":[],"referenceRoles":[],
         "maximumReferences":0,"supportsAudio":false}
        """.utf8)
    let model = try JSONDecoder().decode(GenerationModel.self, from: data)
    #expect(model.tileText.title == "Veo 3.1 Lite")
    #expect(model.tileText.subtitle == "Smaller, simpler · Google")
}
