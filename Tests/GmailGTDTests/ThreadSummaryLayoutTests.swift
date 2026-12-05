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

@MainActor private func overviewImage(thread: GmailThread, suggestion: TriageSuggestion,
                                     expanded: Set<String>, width: CGFloat) throws -> NSImage {
    let view = ThreadSummaryOverview(thread: thread, suggestion: suggestion, initiallyExpanded: expanded)
        .frame(width: width).fixedSize(horizontal: false, vertical: true)
    return try #require(ImageRenderer(content: view).nsImage)
}

@MainActor private func overviewSize(thread: GmailThread, suggestion: TriageSuggestion,
                                    expanded: Set<String>, width: CGFloat) throws -> CGSize {
    try overviewImage(thread: thread, suggestion: suggestion, expanded: expanded, width: width).size
}

private func pixels(_ image: NSImage) throws -> Data {
    let tiff = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: tiff))
    let bytes = try #require(bitmap.bitmapData)
    return Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
}

@Test @MainActor func timelinePreviewUsesLaterSentencesWhenTheyFit() throws {
    let thread = try timelineFixture()
    var suggestion = TriageSuggestion(bucket: .reference, nextAction: "", summary: "Current state.", waitingOn: nil)
    suggestion.messageSummaries = [MessageSummary(id: "proposal", summary: "A proposal.")]
    let firstSentence = try overviewImage(thread: thread, suggestion: suggestion, expanded: [], width: 1200)
    suggestion.messageSummaries = [MessageSummary(id: "proposal", summary: "A proposal. The room is reserved. Supplies are ready.")]
    let fullSummary = try overviewImage(thread: thread, suggestion: suggestion, expanded: [], width: 1200)
    #expect(fullSummary.size == firstSentence.size)
    // Only the collapsed preview changed: later sentences must appear, without adding lines.
    #expect(try pixels(fullSummary) != pixels(firstSentence))
}

@Test(arguments: [CGFloat(320), 1600]) @MainActor
func timelinePreviewTruncatesOnlyAtTheAvailableWidth(width: CGFloat) throws {
    let thread = try timelineFixture()
    let prefix = "A proposal. " + String(repeating: "More planning detail. ", count: 5)
    var suggestion = TriageSuggestion(bucket: .reference, nextAction: "", summary: "Current state.", waitingOn: nil)
    suggestion.messageSummaries = [MessageSummary(id: "proposal", summary: prefix + "The room is booked.")]
    let original = try overviewImage(thread: thread, suggestion: suggestion, expanded: [], width: width)
    suggestion.messageSummaries = [MessageSummary(id: "proposal", summary: prefix + "No room is booked.")]
    let changed = try overviewImage(thread: thread, suggestion: suggestion, expanded: [], width: width)
    #expect(original.size.width == width)
    #expect(changed.size == original.size)
    // The changed ending is hidden at narrow widths, but visible when the row has room.
    #expect(try (pixels(original) == pixels(changed)) == (width == 320))

    suggestion.messageSummaries = [MessageSummary(id: "proposal", summary: "A proposal.")]
    let short = try overviewImage(thread: thread, suggestion: suggestion, expanded: [], width: width)
    #expect(original.size == short.size) // Overflow never wraps the collapsed row.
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
