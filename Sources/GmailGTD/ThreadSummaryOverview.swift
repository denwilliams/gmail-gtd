import SwiftUI
import GTDCore

/// Expansion is local presentation state: it never changes the whole-thread suggestion.
struct ThreadSummaryOverview: View {
    let thread: GmailThread
    let suggestion: TriageSuggestion
    @State private var expandedMessageIDs: Set<String>

    init(thread: GmailThread, suggestion: TriageSuggestion, initiallyExpanded: Set<String> = []) {
        self.thread = thread
        self.suggestion = suggestion
        _expandedMessageIDs = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let messages = thread.messages, messages.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Messages").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(messages) { message in
                        let summary = suggestion.messageSummaries?.first { $0.id == message.id }
                        DisclosureGroup(isExpanded: Binding(
                            get: { expandedMessageIDs.contains(message.id) },
                            set: { expanded in
                                if expanded { expandedMessageIDs.insert(message.id) }
                                else { expandedMessageIDs.remove(message.id) }
                            }
                        )) {
                            Text(summary?.summary ?? "Regenerate to summarise this message.")
                                .font(.body).lineSpacing(3).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                        } label: {
                            // Make the entire label clickable, not only the disclosure chevron.
                            Button {
                                if expandedMessageIDs.contains(message.id) { expandedMessageIDs.remove(message.id) }
                                else { expandedMessageIDs.insert(message.id) }
                            } label: {
                                HStack(spacing: 8) {
                                    Text(message.date?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown time")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(message.senderName.isEmpty ? "Unknown sender" : message.senderName)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: 120, alignment: .leading)
                                    // Keep every sentence available; the row width determines truncation.
                                    Text(summary?.summary ?? "Summary unavailable")
                                        .font(.callout).foregroundStyle(.secondary)
                                        .truncationMode(.tail)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .lineLimit(1).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(expandedMessageIDs.contains(message.id) ? "Expanded" : "Collapsed")
                        }
                        .accessibilityIdentifier("message-summary-\(message.id)")
                    }
                }
                Divider()
                Text("Current state").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(thread.messages?.last?.subject ?? "").font(.title2.bold())
            Text(suggestion.headline).font(.title3.weight(.semibold)).textSelection(.enabled)
            if !suggestion.details.isEmpty {
                Text(suggestion.details).font(.body).lineSpacing(3).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
