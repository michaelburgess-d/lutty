import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyGeneration

private let us = Locale(identifier: "en_US")

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudLimitRejectsAnAmountThatIsNotMoney() {
    #expect(GenerationBudget.suggestedMonthlyUSD == 20)
    let first = GenerationLimitChoice(budget: .init(), alreadyConnected: false)
    #expect(first.limited)
    #expect(first.enteredUSD == 20)
    #expect(first.applied(to: .init()).periodUSD == 20)
    // The sheet showed $20 and nobody touched it. It's still saved, also when an earlier attempt failed.
    #expect(first.toSave(openedWith: first, alreadyConnected: false) == first)

    // Someone who already uses Cloud AI without a limit keeps it that way.
    let unlimited = GenerationLimitChoice(budget: .init(), alreadyConnected: true)
    #expect(!unlimited.limited)
    #expect(unlimited.applied(to: .init()).periodUSD == nil)

    let budget = GenerationBudget(perJobUSD: 2, periodUSD: 7, periodDays: 14)
    let kept = GenerationLimitChoice(budget: budget, alreadyConnected: true)
    #expect(kept.limited)
    #expect(kept.applied(to: budget) == budget)
    #expect(kept.toSave(openedWith: kept, alreadyConnected: true) == nil)
    var changed = kept
    changed.amount = "9"
    #expect(changed.applied(to: budget).periodUSD == 9)
    #expect(changed.toSave(openedWith: kept, alreadyConnected: true) == changed)
    changed.limited = false
    #expect(changed.isValid)
    #expect(changed.applied(to: budget) == .init(perJobUSD: 2, periodUSD: nil, periodDays: 14))
    #expect(changed.toSave(openedWith: kept, alreadyConnected: true) == changed)

    // An unusable amount never quietly becomes "no limit".
    for typed in ["", "0", "-3", "abc"] {
        var choice = first
        choice.amount = typed
        #expect(!choice.isValid, "\(typed)")
        #expect(choice.applied(to: budget).periodUSD == 7, "\(typed)")
        #expect(choice.applied(to: .init()).periodUSD == 20, "\(typed)")
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cloudSubmittingNeverOffersToTryAgain() throws {
    let errors: [any Error] = [
        GenerationError.missingCredential, GenerationError.invalidRequest("x"), GenerationError.invalidResponse,
        GenerationError.connection, GenerationError.http(401, retryAfter: nil), GenerationError.http(402, retryAfter: nil),
        GenerationError.http(403, retryAfter: nil), GenerationError.http(429, retryAfter: 1),
        GenerationError.http(500, retryAfter: nil), GenerationError.quoteExpired, GenerationError.quoteChanged,
        GenerationError.uncertainCost, GenerationError.budgetExceeded, GenerationError.missingJob,
        GenerationError.downloadUnavailable, GenerationError.invalidMedia, GenerationError.unsupportedSVG,
        GenerationError.storage, GenerationError.keychain(-25_300), GopassCredential.Failure.unlock,
    ]
    for error in errors {
        let notice = try #require(GenerationNotice.describing(error, during: .submitting), "\(error)")
        #expect(notice.action != .tryAgain, "\(error)")
    }

    // A storage failure can follow the paid request, so nothing is claimed.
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

    // Before a request, trying again is fine, unless the key is wrong.
    let loading = try #require(GenerationNotice.describing(GenerationError.invalidResponse, during: .loadingModels))
    #expect(loading.text == "Couldn’t load models. OpenRouter didn’t answer as expected. Nothing was sent or charged.")
    #expect(loading.action == .tryAgain)
    let key = try #require(GenerationNotice.describing(GenerationError.http(401, retryAfter: nil), during: .connectingKey))
    #expect(key.title == "OpenRouter didn’t accept your key.")
    #expect(key.action == .replaceKey)
    #expect(key.details?.contains("401") == true)
    #expect(!key.text.contains("401"))
    #expect(GenerationNotice.describing(GopassCredential.Failure.unlock, during: .connectingKey)?.action == .tryAgain)
    #expect(GenerationNotice.describing(GopassCredential.Failure.invalid, during: .connectingKey)?.action == .replaceKey)
}
