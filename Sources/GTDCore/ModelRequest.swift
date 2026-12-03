import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Fixed, privacy-safe descriptions: never show model debug context, prompts or refusal explanations.
struct ModelRequestFailure: Error, LocalizedError, Sendable, Equatable {
    enum Operation: Sendable, Equatable {
        case classification, messageSummary(Int), currentState, digest, projectPlan

        var description: String {
            switch self {
            case .classification: "classify this thread"
            case .messageSummary(let number): "summarise message \(number)"
            case .currentState: "summarise the conversation's current state"
            case .digest: "create the briefing"
            case .projectPlan: "plan this project"
            }
        }
    }

    enum Reason: Sendable, Equatable, CaseIterable {
        case refusal, safetyBlock, contextLimit, unsupportedLanguage, unavailable, busy
        case invalidOutput, unsupportedRequest, unknown

        var description: String {
            switch self {
            case .refusal: "the on-device model declined this request."
            case .safetyBlock: "the on-device model's safety checks blocked the prompt or response."
            case .contextLimit: "the request is too long for the on-device model."
            case .unsupportedLanguage: "the on-device model doesn't support this language."
            case .unavailable: "Apple Intelligence isn't ready yet. Try again later."
            case .busy: "the on-device model is busy. Try again shortly."
            case .invalidOutput: "the on-device model couldn't produce the required response format."
            case .unsupportedRequest: "the on-device model doesn't support this request format."
            case .unknown: "the on-device model failed for an unknown reason."
            }
        }
    }

    let operation: Operation
    let reason: Reason
    var errorDescription: String? { "Couldn’t \(operation.description): \(reason.description)" }
}

enum ModelRequest {
    /// Only a typed refusal is a decline. Bridged/unknown errors must not be guessed from text or codes.
    static func reason(for error: any Error) -> ModelRequestFailure.Reason {
        #if canImport(FoundationModels)
        if let error = error as? LanguageModelSession.GenerationError {
            return switch error {
            case .refusal: .refusal
            case .guardrailViolation: .safetyBlock
            case .exceededContextWindowSize: .contextLimit
            case .unsupportedLanguageOrLocale: .unsupportedLanguage
            case .assetsUnavailable: .unavailable
            case .rateLimited, .concurrentRequests: .busy
            case .decodingFailure: .invalidOutput
            case .unsupportedGuide: .unsupportedRequest
            default: .unknown
            }
        }
        #endif
        return .unknown
    }

    static func readable<T>(_ operation: ModelRequestFailure.Operation,
                            _ request: () async throws -> T) async throws -> T {
        do { return try await request() }
        catch is CancellationError { throw CancellationError() }
        catch let error as ModelRequestFailure { throw error }
        catch { throw ModelRequestFailure(operation: operation, reason: reason(for: error)) }
    }
}
