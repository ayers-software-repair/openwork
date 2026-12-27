// Copyright Ayers Electronics Inc. All rights reserved.
import Foundation
import FoundationModels

/// The engines in the order they are tried. A small downloaded model belongs here, after Apple's,
/// as one more PhoneEngine for phones without it.
enum PhoneEngines {
    static func current() -> (engine: PhoneEngine?, state: EngineState) {
        guard #available(iOS 26.0, *) else { return (nil, .oldSystem) }
        let apple = AppleEngine()
        let state = apple.state
        let engine: PhoneEngine? = state == .ready ? apple : nil
        return (engine, state)
    }
}

@available(iOS 26.0, *)
struct AppleEngine: PhoneEngine {
    private let model = SystemLanguageModel.default

    var state: EngineState {
        switch model.availability {
        case .available:
            return model.supportsLocale() ? .ready : .language
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return .notEligible
            case .appleIntelligenceNotEnabled: return .turnedOff
            case .modelNotReady: return .preparing
            @unknown default: return .unavailable
            }
        }
    }

    var room: Int { model.contextSize }

    /// Each question starts a new session, so nothing is carried from one to the next.
    func write(_ instructions: String, _ prompt: String) async throws -> String {
        let session = LanguageModelSession(model: model, tools: [], instructions: instructions)
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: PhonePrompt.longestAnswer)
        do {
            return try await session.respond(to: prompt, options: options).content
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal: throw EngineError.refused
            case .unsupportedLanguageOrLocale: throw EngineError.language
            default: throw EngineError.busy
            }
        }
    }
}
