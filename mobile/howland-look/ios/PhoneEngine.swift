// Copyright Ayers Electronics Inc. All rights reserved.
import Foundation

/// Something on this phone that can write an answer. It is given text and returns text, nothing else.
protocol PhoneEngine {
    var state: EngineState { get }
    /// Everything that fits in one request, in tokens.
    var room: Int { get }
    func write(_ instructions: String, _ prompt: String) async throws -> String
}

/// Whether an engine can be used on this phone now. The phone is asked every time; its model name is never used.
enum EngineState: CaseIterable {
    case ready, oldSystem, notEligible, turnedOff, preparing, language, unavailable

    var sentence: String {
        switch self {
        case .ready: return "Apple's model on this phone writes the answers."
        case .oldSystem: return "This version of iOS has no model for written answers. You can still search."
        case .notEligible: return "This phone cannot run Apple's model, so there are no written answers. You can still search."
        case .turnedOff: return "Apple Intelligence is off. Turn it on in Settings for written answers. You can still search."
        case .preparing: return "Apple's model is not ready on this phone yet. Try again later. You can still search."
        case .language: return "Apple's model does not know this phone's language yet. You can still search."
        case .unavailable: return "Apple's model is not available now. You can still search."
        }
    }
}

enum EngineError: LocalizedError {
    case refused, language, busy

    var errorDescription: String? {
        switch self {
        case .refused: return "Apple's model would not answer this."
        case .language: return "Apple's model does not know this language yet."
        case .busy: return "Apple's model is busy. Try again soon."
        }
    }
}
