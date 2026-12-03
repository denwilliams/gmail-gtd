import AppKit
import SwiftUI
import Testing
@testable import GTDCore
@testable import GmailGTD

private func timelineFixture() throws -> GmailThread {
    let json = """
    {"id":"synthetic","messages":[
      {"id":"proposal","threadId":"synthetic","internalDate":"1700000000000","payload":{"headers":[
        {"name":"From","value":"Planner <planner@example.com>"},{"name":"Subject","value":"Workshop"}]}},
      {"id":"cancel","threadId":"synthetic","internalDate":"1700086400000","payload":{"headers":[
        {"name":"From","value":"Organiser <organiser@example.com>"},{"name":"Subject","value":"Workshop"}]}}
    ]}
    """
    return try JSONDecoder().decode(GmailThread.self, from: Data(json.utf8))
}

@MainActor private func overviewSize(thread: GmailThread, suggestion: TriageSuggestion,
                                    expanded: Set<String>, width: CGFloat) throws -> CGSize {
    let view = ThreadSummaryOverview(thread: thread, suggestion: suggestion, initiallyExpanded: expanded)
        .frame(width: width).fixedSize(horizontal: false, vertical: true)
    return try #require(ImageRenderer(content: view).nsImage).size
}

@Test(arguments: [CGFloat(320), 800]) @MainActor
func timelineExpandsMessagesIndependentlyAndKeepsWholeThreadSynthesis(width: CGFloat) throws {
    let thread = try timelineFixture()
    let fullDetails = String(repeating: "Message-specific details explain this contribution. ", count: 8)
    var suggestion = TriageSuggestion(bucket: .reference, nextAction: "", summary: "The workshop is cancelled. No booking is needed.", waitingOn: nil)
    suggestion.messageSummaries = [
        MessageSummary(id: "proposal", summary: "The planner proposes Tuesday. " + fullDetails),
        MessageSummary(id: "cancel", summary: "The organiser cancels the workshop. " + fullDetails)
    ]
    let collapsed = try overviewSize(thread: thread, suggestion: suggestion, expanded: [], width: width)
    let first = try overviewSize(thread: thread, suggestion: suggestion, expanded: ["proposal"], width: width)
    let both = try overviewSize(thread: thread, suggestion: suggestion, expanded: ["proposal", "cancel"], width: width)
    #expect(collapsed.width == width)
    #expect(first.width == width)
    #expect(both.width == width)
    #expect(first.height > collapsed.height)
    #expect(both.height > first.height)
    // Longer whole-thread prose must still add space when rows are expanded: it is never replaced.
    suggestion.summary += " " + String(repeating: "Earlier dates are superseded by the cancellation. ", count: 15)
    let longerCurrentState = try overviewSize(thread: thread, suggestion: suggestion, expanded: ["proposal", "cancel"], width: width)
    #expect(longerCurrentState.height > both.height)
}

@Test @MainActor func singleMessageSummaryHasNoTimelineToExpand() throws {
    let multi = try timelineFixture()
    let data = #"{"id":"single","messages":[{"id":"proposal","threadId":"single"}]}"#
    let single = try JSONDecoder().decode(GmailThread.self, from: Data(data.utf8))
    let suggestion = TriageSuggestion(bucket: .reference, nextAction: "", summary: "A notice.", waitingOn: nil)
    let collapsed = try overviewSize(thread: single, suggestion: suggestion, expanded: [], width: 400)
    let expanded = try overviewSize(thread: single, suggestion: suggestion, expanded: ["proposal"], width: 400)
    #expect(collapsed == expanded)
    #expect(try overviewSize(thread: multi, suggestion: suggestion, expanded: [], width: 400).height > collapsed.height)
}
