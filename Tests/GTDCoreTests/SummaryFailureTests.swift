import Foundation
import Testing
@testable import GTDCore

private func failureFixture() -> GmailThread {
    let bodies = [
        ("text/plain", "Please book the workshop for Tuesday.\n> Old proposal."),
        ("text/html", "<p>Move the workshop to Friday.</p><blockquote>Old proposal.</blockquote>"),
        ("text/plain", "The workshop is cancelled. No booking is needed.")
    ]
    let messages = bodies.enumerated().map { index, body in
        GmailMessage(id: "m\(index + 1)", threadId: "synthetic", labelIds: nil, snippet: nil,
                     internalDate: "1700000000000",
                     payload: .init(mimeType: body.0,
                                    headers: [.init(name: "From", value: "Planner <planner@example.test>"),
                                              .init(name: "Subject", value: "Workshop")],
                                    body: .init(data: Data(body.1.utf8).base64EncodedString()), parts: nil))
    }
    return GmailThread(id: "synthetic", historyId: "1", messages: messages)
}

private actor FailureProbe {
    let failingOperation: ModelRequestFailure.Operation?
    let reason: ModelRequestFailure.Reason
    private(set) var operations: [ModelRequestFailure.Operation] = []
    private(set) var prompts: [String] = []

    init(failingOperation: ModelRequestFailure.Operation? = nil, reason: ModelRequestFailure.Reason = .unknown) {
        self.failingOperation = failingOperation
        self.reason = reason
    }

    func generate(_ request: ThreadSummariser.Request) throws -> String {
        operations.append(request.operation)
        prompts.append(request.prompt)
        #expect(!request.prompt.contains("Old proposal"))
        #expect(!request.prompt.contains("<p>"))
        #expect(!request.prompt.contains("Content-Security-Policy"))
        if request.operation == failingOperation {
            throw ModelRequestFailure(operation: request.operation, reason: reason)
        }
        switch request.operation {
        case .messageSummary(1): return "A Tuesday workshop is proposed. A booking is requested."
        case .messageSummary(2): return "The workshop moves to Friday. This replaces Tuesday."
        case .messageSummary(3): return "The workshop is cancelled. No booking is needed."
        case .currentState: return "The workshop is cancelled. The proposed dates are superseded; no booking is needed."
        default: Issue.record("Unexpected request"); return "Unexpected"
        }
    }
}

@Test func previewConstructionDoesNotChangeSuccessfulPlainTextHTMLOrConversationSummaryInputs() async throws {
    let thread = failureFixture()
    let before = FailureProbe()
    let first = try await ThreadSummariser.summarise(thread, me: nil) { try await before.generate($0) }
    _ = OriginalEmailDocument.document(for: thread)
    for message in thread.messages ?? [] { _ = OriginalEmailDocument.document(for: message) }
    let after = FailureProbe()
    let second = try await ThreadSummariser.summarise(thread, me: nil) { try await after.generate($0) }
    #expect(first.messages == second.messages)
    #expect(first.summary == second.summary)
    #expect(second.summary.hasPrefix("The workshop is cancelled."))
    #expect(second.messages.map(\.id) == ["m1", "m2", "m3"])
    #expect(await before.prompts == after.prompts)
    #expect(await after.operations == [.messageSummary(1), .messageSummary(2), .messageSummary(3), .currentState])
}

@Test(arguments: ModelRequestFailure.Reason.allCases)
func messageFailureStopsWithoutSkippingRefusedContentOrFabricatingSummary(_ reason: ModelRequestFailure.Reason) async {
    let probe = FailureProbe(failingOperation: .messageSummary(2), reason: reason)
    do {
        _ = try await ThreadSummariser.summarise(failureFixture(), me: nil) { try await probe.generate($0) }
        Issue.record("A failed message must not produce a complete summary")
    } catch {
        #expect(error as? ModelRequestFailure == .init(operation: .messageSummary(2), reason: reason))
    }
    #expect(await probe.operations == [.messageSummary(1), .messageSummary(2)])
}

@Test(arguments: ModelRequestFailure.Reason.allCases)
func synthesisFailureIsNotReplacedWithAnIndividualMessageSummary(_ reason: ModelRequestFailure.Reason) async {
    let probe = FailureProbe(failingOperation: .currentState, reason: reason)
    do {
        _ = try await ThreadSummariser.summarise(failureFixture(), me: nil) { try await probe.generate($0) }
        Issue.record("A failed synthesis must not produce a complete summary")
    } catch {
        #expect(error as? ModelRequestFailure == .init(operation: .currentState, reason: reason))
    }
    #expect(await probe.operations.count == 4)
}

@Test func untypedGenerationFailureGetsTheMessageStageWithoutInventingARefusal() async {
    do {
        _ = try await ThreadSummariser.summarise(failureFixture(), me: nil) { _ in
            throw NSError(domain: "FoundationModels.GenerationError", code: -1)
        }
        Issue.record("Expected failure")
    } catch {
        #expect(error as? ModelRequestFailure == .init(operation: .messageSummary(1), reason: .unknown))
    }
}

@Test func failedSummaryPublishesOnlyAnHonestLocalError() async {
    let probe = FailureProbe(failingOperation: .messageSummary(2), reason: .refusal)
    let categoriser = Categoriser(local: { thread, me, _ in
        let result = try await ThreadSummariser.summarise(thread, me: me) { try await probe.generate($0) }
        return TriageSuggestion(bucket: .reference, nextAction: "", summary: result.summary, waitingOn: nil)
    })
    let output = await categoriser.evaluate(failureFixture(), me: nil, settings: CategorisationSettings(), token: nil)
    #expect(output.local == nil)
    #expect(output.localError == "Couldn’t summarise message 2: the on-device model declined this request.")
    #expect(output.jev == nil)
}

@Test func cancellationBeforeGenerationDoesNotMakeAModelRequest() async {
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await ThreadSummariser.summarise(failureFixture(), me: nil) { _ in
            Issue.record("Cancelled work must not generate")
            return "Not a summary"
        }
    }
    do { _ = try await task.value; Issue.record("Expected cancellation") }
    catch { #expect(error is CancellationError) }
}
