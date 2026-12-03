import Foundation
import Testing
@testable import GTDCore

private func summaryMessage(_ id: String, body: String, html: Bool = false) -> GmailMessage {
    GmailMessage(id: id, threadId: "workshop", labelIds: nil, snippet: nil,
                 internalDate: "1700000000000",
                 payload: .init(mimeType: html ? "text/html" : "text/plain",
                                headers: [.init(name: "From", value: "Planner <planner@example.com>"),
                                          .init(name: "Subject", value: "Workshop")],
                                body: .init(data: Data(body.utf8).base64EncodedString()), parts: nil))
}

private func changingConversation() -> GmailThread {
    GmailThread(id: "workshop", historyId: "1", messages: [
        summaryMessage("proposal", body: "The workshop is scheduled for Tuesday. Please book a room."),
        summaryMessage("update", body: "Move the workshop to Friday.\n\nOn Monday, Planner wrote:\nThe workshop is scheduled for Tuesday. Please book a room."),
        summaryMessage("cancel", body: "The workshop is cancelled. No room booking is needed.\n> Move the workshop to Friday.")
    ])
}

private actor SummaryProbe {
    private(set) var requests: [ThreadSummariser.Request] = []
    func generate(_ request: ThreadSummariser.Request) -> String {
        requests.append(request)
        switch request.kind {
        case .message:
            #expect(request.instructions.contains("individual email's new contribution"))
            #expect(request.instructions.contains("Ignore quoted"))
            if request.prompt.contains("cancelled") {
                #expect(!request.prompt.contains("Friday"))
                return "The planner cancels the workshop. No room booking is needed."
            } else if request.prompt.contains("Friday") {
                #expect(!request.prompt.contains("Tuesday"))
                return "The planner moves the workshop to Friday. This replaces the proposed date."
            } else {
                #expect(!request.prompt.contains("Friday"))
                #expect(!request.prompt.contains("cancelled"))
                return "The planner proposes a Tuesday workshop. A room booking is requested."
            }
        case .currentState:
            #expect(request.instructions.contains("Later updates"))
            #expect(request.instructions.contains("supersede earlier information"))
            #expect(request.instructions.contains("entire conversation"))
            #expect(request.prompt.contains("Tuesday"))
            #expect(request.prompt.contains("Friday"))
            #expect(request.prompt.contains("cancels"))
            let proposal = request.prompt.range(of: "Tuesday")!.lowerBound
            let update = request.prompt.range(of: "Friday")!.lowerBound
            let cancellation = request.prompt.range(of: "cancels")!.lowerBound
            #expect(proposal < update && update < cancellation)
            return "The workshop is cancelled. The proposed Tuesday date and Friday reschedule are superseded; no room booking is needed."
        }
    }
}

@Test func messageContributionsAndCurrentStateUseIndependentRequests() async throws {
    let probe = SummaryProbe()
    let result = try await ThreadSummariser.summarise(changingConversation(), me: "planner@example.com") {
        await probe.generate($0)
    }
    #expect(result.messages.map(\.id) == ["proposal", "update", "cancel"])
    #expect(result.messages[0].summary.contains("Tuesday"))
    #expect(result.messages[1].summary.contains("Friday"))
    #expect(!result.messages[1].summary.contains("Tuesday"))
    #expect(result.messages[2].summary.contains("cancels"))
    #expect(result.summary.hasPrefix("The workshop is cancelled."))
    #expect(result.summary != result.messages.last?.summary)
    #expect(result.messages[0].headline == "The planner proposes a Tuesday workshop.")
    let requests = await probe.requests
    #expect(requests.count == 4)
    #expect(requests[0].prompt.contains("(you)"))
}

@Test func summaryInputRemovesCommonQuotedHistory() {
    let bodies = [
        "New contribution.\n> Old quoted text.",
        "New contribution.\nOn Tuesday, Someone wrote:\nOld quoted text.",
        "New contribution.\n-----Original Message-----\nOld quoted text.",
        "New contribution.\n________________________________\nFrom: Old quoted text."
    ]
    for body in bodies {
        #expect(summaryMessage("m", body: body).authoredText == "New contribution.")
    }
    #expect(summaryMessage("m", body: "<p>New contribution.</p><blockquote>Old quoted text.</blockquote>", html: true).authoredText == "New contribution.")
    #expect(summaryMessage("m", body: "<p>New contribution.</p><div class=\"gmail_quote\">Old quoted text.</div>", html: true).authoredText == "New contribution.")
}

private actor LongSummaryProbe {
    private(set) var requests: [ThreadSummariser.Request] = []
    func generate(_ request: ThreadSummariser.Request) -> String {
        requests.append(request)
        if case .message = request.kind {
            let marker = request.prompt.components(separatedBy: "Contribution ").last!.prefix { $0.isNumber }
            return "Contribution \(marker). " + String(repeating: "Detail. ", count: 300)
        }
        return "Combined current state \(requests.count)."
    }
}

@Test func longConversationsIncludeEveryMessageWithinBoundedSynthesisRequests() async throws {
    let messages = (0..<11).map { summaryMessage("m\($0)", body: "Contribution \($0).") }
    let thread = GmailThread(id: "workshop", historyId: "1", messages: messages)
    let probe = LongSummaryProbe()
    let result = try await ThreadSummariser.summarise(thread, me: nil) { await probe.generate($0) }
    #expect(result.messages.count == 11)
    let requests = await probe.requests
    let synthesis = requests.filter { if case .currentState = $0.kind { true } else { false } }
    #expect(synthesis.count > 1)
    #expect(synthesis.allSatisfy { $0.prompt.count < 6000 })
    for i in 0..<11 { #expect(synthesis.contains { $0.prompt.contains("Contribution \(i).") }) }
    #expect(result.summary.hasPrefix("Combined current state"))
}

@Test func singleMessageDoesNotNeedAnExtraSynthesisRequest() async throws {
    let probe = SummaryProbe()
    let thread = GmailThread(id: "workshop", historyId: "1", messages: [changingConversation().messages![0]])
    let result = try await ThreadSummariser.summarise(thread, me: nil) { await probe.generate($0) }
    #expect(await probe.requests.count == 1)
    #expect(result.summary == result.messages[0].summary)
}

@Test @MainActor func messageSummariesPersistAndInvalidateTogetherWithCurrentState() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "timeline-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let thread = changingConversation()
    let probe = SummaryProbe()
    let result = try await ThreadSummariser.summarise(thread, me: nil) { await probe.generate($0) }
    var suggestion = TriageSuggestion(bucket: .reference, nextAction: "", summary: result.summary, waitingOn: nil)
    suggestion.messageSummaries = result.messages
    let first = SummaryStore(fileURL: file)
    first.setSuggestion(suggestion, for: thread)
    first.flush()
    let restored = SummaryStore(fileURL: file)
    #expect(restored.suggestion(for: thread.id)?.messageSummaries == result.messages)
    #expect(restored.suggestion(for: thread.id)?.summary == result.summary)
    restored.note(GmailThread(id: thread.id, historyId: "2", messages: thread.messages), header: nil)
    #expect(restored.suggestion(for: thread.id)?.messageSummaries == result.messages)
    restored.note(GmailThread(id: thread.id, historyId: "3", messages: thread.messages! + [summaryMessage("reply", body: "Reopened.")]), header: nil)
    #expect(restored.suggestion(for: thread.id) == nil)
}

@Test @MainActor func legacyMultiMessageCachesRegenerateButSingleMessageCachesSurvive() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "legacy-timeline-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let legacy = try JSONDecoder().decode(TriageSuggestion.self, from: Data(#"{"bucket":"reference","nextAction":"","summary":"Old summary.","waitingOn":null}"#.utf8))
    #expect(legacy.messageSummaries == nil)
    let first = SummaryStore(fileURL: file)
    first.setSuggestion(legacy, for: changingConversation())
    first.setSuggestion(legacy, for: GmailThread(id: "single", historyId: "1", messages: [summaryMessage("one", body: "Notice.")]))
    first.flush()
    let restored = SummaryStore(fileURL: file)
    #expect(restored.suggestion(for: "workshop") == nil)
    #expect(restored.suggestion(for: "single")?.summary == "Old summary.")
}
