import AppKit
import AVFoundation

@MainActor final class SpeechEngine: TranslationEngine {
    private let synthesizer = AVSpeechSynthesizer()
    func speak(_ text: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        synthesizer.speak(utterance)
    }
    func events(for request: EngineRequest) async -> AsyncThrowingStream<EngineEvent, Error> {
        speak(request.text)
        return AsyncThrowingStream { $0.yield(.finished); $0.finish() }
    }
}
