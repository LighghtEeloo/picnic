import AVFoundation

struct SpeechVoice: Identifiable, Equatable {
    let id: String
    let name: String
}

struct SpeechRequest: Equatable {
    let text: String
    let voiceID: String
    let rate: Double
}

enum SpeechResult { case finished, cancelled, unavailable }

/// One Japanese utterance at a time. A local engine such as VOICEVOX can supply
/// its own voices, synthesis and audio transport without knowing about pages.
@MainActor
protocol SpeechEngine: AnyObject {
    var voices: [SpeechVoice] { get }
    func speak(_ request: SpeechRequest, completion: @escaping @MainActor (SpeechResult) -> Void)
    func pause() -> Bool
    func resume() -> Bool
    func stop()
}

@MainActor
final class SystemSpeechEngine: NSObject, SpeechEngine, AVSpeechSynthesizerDelegate {
    private lazy var synth: AVSpeechSynthesizer = {
        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        return synth
    }()
    private var current: AVSpeechUtterance?
    private var completion: (@MainActor (SpeechResult) -> Void)?

    private static func japanese(_ voice: AVSpeechSynthesisVoice) -> Bool {
        voice.language == "ja" || voice.language.hasPrefix("ja-")
    }

    var voices: [SpeechVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter(Self.japanese).map { voice in
            // macOS can list both compact and super-compact Kyoko as the default quality.
            let quality = switch voice.quality {
            case .premium: " · 优质"
            case .enhanced: " · 增强"
            default: voice.identifier.contains(".super-compact.") ? " · 轻量" : ""
            }
            return SpeechVoice(id: voice.identifier, name: voice.name + quality)
        }.sorted { $0.name < $1.name }
    }

    func speak(_ request: SpeechRequest, completion: @escaping @MainActor (SpeechResult) -> Void) {
        stop()
        let chosen = request.voiceID.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: request.voiceID)
        guard let voice = chosen ?? AVSpeechSynthesisVoice(language: "ja-JP"), Self.japanese(voice) else {
            completion(.unavailable)
            return
        }
        let utterance = AVSpeechUtterance(string: request.text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(request.rate)
        self.completion = completion
        current = utterance
        synth.speak(utterance)
    }

    func pause() -> Bool { current != nil && synth.pauseSpeaking(at: .immediate) }
    func resume() -> Bool { current != nil && synth.continueSpeaking() }

    func stop() {
        guard current != nil else { return }
        current = nil
        completion = nil
        synth.stopSpeaking(at: .immediate)
    }

    private func complete(_ id: ObjectIdentifier, result: SpeechResult) {
        guard let current, ObjectIdentifier(current) == id else { return }
        let callback = completion
        self.current = nil
        completion = nil
        callback?(result)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.complete(id, result: .finished) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.complete(id, result: .cancelled) }
    }
}
