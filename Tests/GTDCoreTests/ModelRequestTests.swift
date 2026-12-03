import Foundation
import Testing
@testable import GTDCore
#if canImport(FoundationModels)
import FoundationModels
#endif

@Test(arguments: ModelRequestFailure.Reason.allCases)
func onlyExplicitRefusalsAreDescribedAsDeclines(_ reason: ModelRequestFailure.Reason) {
    let error = ModelRequestFailure(operation: .messageSummary(2), reason: reason)
    #expect(error.localizedDescription.contains("summarise message 2"))
    #expect(error.localizedDescription.contains("declined") == (reason == .refusal))
    #expect(!error.localizedDescription.contains("declined this thread"))
}

@Test func requestOperationsIdentifyClassificationAndEachSummaryStage() {
    let operations: [ModelRequestFailure.Operation] = [
        .classification, .messageSummary(1), .messageSummary(2), .currentState, .digest, .projectPlan
    ]
    let descriptions = operations.map { ModelRequestFailure(operation: $0, reason: .busy).localizedDescription }
    #expect(Set(descriptions).count == operations.count)
    #expect(descriptions[0].contains("classify this thread"))
    #expect(!descriptions[0].contains("summarise"))
    #expect(descriptions[3].contains("conversation's current state"))
}

@Test func unknownAndBridgedErrorsDoNotInventRefusalsOrExposePrivateContext() async {
    for domain in ["FoundationModels.GenerationError", "Unrelated"] {
        let underlying = NSError(domain: domain, code: -1, userInfo: [
            NSLocalizedDescriptionKey: "refusal PRIVATE EMAIL", "prompt": "PRIVATE EMAIL"
        ])
        do {
            let _: String = try await ModelRequest.readable(.classification) { throw underlying }
            Issue.record("Expected failure")
        } catch {
            #expect(error as? ModelRequestFailure == .init(operation: .classification, reason: .unknown))
            #expect(!error.localizedDescription.contains("PRIVATE EMAIL"))
            #expect(!error.localizedDescription.contains("declined"))
        }
    }
}

@Test func requestWrapperPreservesSuccessAndCancellation() async throws {
    #expect(try await ModelRequest.readable(.classification) { "Result" } == "Result")
    do {
        let _: String = try await ModelRequest.readable(.messageSummary(1)) { throw CancellationError() }
        Issue.record("Expected cancellation")
    } catch { #expect(error is CancellationError) }
}

#if canImport(FoundationModels)
@Test func frameworkErrorsAreMappedByTypedCaseNotDebugText() async {
    let context = LanguageModelSession.GenerationError.Context(debugDescription: "PRIVATE EMAIL refusal")
    let cases: [(LanguageModelSession.GenerationError, ModelRequestFailure.Reason)] = [
        (.refusal(.init(transcriptEntries: []), context), .refusal),
        (.guardrailViolation(context), .safetyBlock),
        (.exceededContextWindowSize(context), .contextLimit),
        (.unsupportedLanguageOrLocale(context), .unsupportedLanguage),
        (.assetsUnavailable(context), .unavailable),
        (.rateLimited(context), .busy),
        (.concurrentRequests(context), .busy),
        (.decodingFailure(context), .invalidOutput),
        (.unsupportedGuide(context), .unsupportedRequest)
    ]
    for (underlying, reason) in cases {
        do {
            let _: String = try await ModelRequest.readable(.classification) { throw underlying }
            Issue.record("Expected failure")
        } catch {
            #expect(error as? ModelRequestFailure == .init(operation: .classification, reason: reason))
            #expect(!error.localizedDescription.contains("PRIVATE EMAIL"))
        }
    }
}
#endif
