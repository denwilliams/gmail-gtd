import SwiftUI
import GTDCore

/// Kept per message, directly above its body; creating/rendering this view has no external effects.
struct UnsubscribeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let message: GmailMessage
    @State private var flow = UnsubscribeFlow()
    @State private var showingConfirmation = false
    @State private var result: String?

    var body: some View {
        if message.unsubscribeDestination != nil {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("Mailing list", systemImage: "envelope.badge")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Unsubscribe") {
                        flow.begin(for: message)
                        showingConfirmation = flow.pending != nil
                    }
                }
                if let result { Text(result).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .alert("Open unsubscribe flow?", isPresented: $showingConfirmation, presenting: flow.pending) { confirmation in
                Button(confirmation.destination.method == .web ? "Open Website" : "Open Mail Draft") {
                    flow.confirm(confirmation.id) { destination in
                        guard !model.demo else {
                            result = "Demo mode: no unsubscribe flow was opened."
                            return
                        }
                        openURL(destination.url) { accepted in
                            result = accepted
                                ? "Opened the unsubscribe flow. Cancellation of the subscription is not confirmed."
                                : "Could not open the unsubscribe flow. No cancellation is confirmed."
                        }
                    }
                }
                Button("Cancel", role: .cancel) { flow.cancel() }
            } message: { confirmation in
                Text(verbatim: confirmationText(confirmation.destination))
            }
            .onDisappear { flow.cancel(); showingConfirmation = false }
        }
    }

    private func confirmationText(_ destination: UnsubscribeDestination) -> String {
        let action = destination.method == .web
            ? "Open the sender-provided website at \(destination.displayDestination)? Opening it may immediately unsubscribe you."
            : "Open an unsent unsubscribe email to \(destination.displayDestination) in your default mail app? Review it before sending."
        return action + " Only continue if you trust this sender. This app cannot confirm that the subscription is cancelled."
    }
}
