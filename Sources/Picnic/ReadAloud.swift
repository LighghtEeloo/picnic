import Foundation
import Observation
import PicnicCore

/// Persist the pause in seconds, not the position of the slider. The first
/// second gets 20 steps of 50 ms; the second gets 10 steps of 100 ms.
struct SentenceGap: Equatable, Codable {
    static let ticks = 0.0...30.0
    let seconds: Double

    init(seconds: Double) {
        self.seconds = min(2, max(0, seconds))
    }

    var tick: Double {
        get { (seconds <= 1 ? seconds * 20 : 20 + (seconds - 1) * 10).rounded() }
        set {
            let tick = newValue.rounded()
            self = Self(seconds: tick <= 20 ? tick / 20 : 1 + (tick - 20) / 10)
        }
    }

    init(from decoder: Decoder) throws { self.init(seconds: try Double(from: decoder)) }
    func encode(to encoder: Encoder) throws { try seconds.encode(to: encoder) }
}

struct SpeechSettings: Equatable, Codable {
    enum Source: String, Codable { case system, voicevox }
    // Optional so existing settings continue to decode as system speech.
    var source: Source?
    var voicevoxID: String?
    var voiceID = ""
    var rate = 1.0
    var gap = SentenceGap(seconds: 1)
    var preferKana = true
    var autoRead = false
    var includeSounds = false
    var repeatLines = false

    var selectedVoiceID: String {
        get { source == .voicevox ? voicevoxID ?? "" : voiceID }
        set {
            if source == .voicevox { voicevoxID = newValue }
            else { voiceID = newValue }
        }
    }

    func request(for line: Line, slow: Bool = false) -> SpeechRequest {
        SpeechRequest(text: line.speechText(preferKana: preferKana), voiceID: selectedVoiceID,
                      rate: rate * (slow ? 0.75 : 1))
    }
}

/// Schedule one utterance at a time. Preparing audio does not authorize playback:
/// the reader can change filters even in the gap between lines.
@MainActor @Observable
final class SpeechPlayer {
    enum Target: Equatable {
        case sample, single(Int), page(Int)

        var lineID: Int? {
            switch self {
            case .single(let id), .page(let id): id
            case .sample: nil
            }
        }
    }

    private let system: any SpeechEngine
    let voicevox: VoicevoxEngine
    private(set) var usingVoicevox: Bool
    private var engine: any SpeechEngine { usingVoicevox ? voicevox : system }
    private(set) var target: Target?
    private(set) var paused = false
    private(set) var unavailable = false
    private var ticket = UUID()
    private var wait: Task<Void, Never>?
    private var continuation: (@MainActor () -> Void)?
    private var pending: SpeechRequest?

    init(engine: any SpeechEngine, voicevox: VoicevoxEngine, source: SpeechSettings.Source?) {
        system = engine
        self.voicevox = voicevox
        usingVoicevox = source == .voicevox
    }

    func switchTo(_ source: SpeechSettings.Source?) {
        stop()
        usingVoicevox = source == .voicevox
        if !usingVoicevox { voicevox.shutdown() }
    }

    var errorMessage: String? {
        guard unavailable else { return nil }
        if usingVoicevox { return (voicevox.failure ?? .synthesis).rawValue }
        return "没有可用的日语语音，请在系统设置的「辅助功能」中下载。"
    }

    var voices: [SpeechVoice] { engine.voices }
    var continuous: Bool { if case .page = target { true } else { false } }
    var pageReadingTitle: String {
        guard continuous else { return "朗读本页" }
        return paused ? "继续朗读" : "暂停朗读"
    }

    func stop() {
        resetTransport()
        engine.stop()
    }

    private func resetTransport() {
        ticket = UUID()
        wait?.cancel()
        wait = nil
        continuation = nil
        pending = nil
        paused = false
        unavailable = false
        target = nil
    }

    func play(_ request: SpeechRequest, target: Target, paused: Bool = false,
              finished: (@MainActor () -> Void)? = nil) {
        // VOICEVOX replaces playback in speak(), retaining the next WAV across the gap.
        if usingVoicevox, continuous, case .page = target, !paused {
            resetTransport()
        } else {
            stop()
        }
        self.target = target
        self.paused = paused
        pending = request
        continuation = finished
        if !paused { start() }
    }

    // Keep the request, completion and ticket. Only what comes after this line changes.
    func continueAsPage(_ id: Int) -> Bool {
        guard target == .single(id), pending != nil, continuation != nil else { return false }
        target = .page(id)
        return true
    }

    private func start() {
        guard let pending else { return }
        let token = ticket
        engine.speak(pending) { [weak self] result in
            guard let self, token == self.ticket else { return }
            self.pending = nil
            if result == .finished, let advance = self.continuation {
                if !self.paused { advance() }
            } else {
                self.stop()
                self.unavailable = result == .unavailable
            }
        }
    }

    func afterGap(_ seconds: Double, perform action: @escaping @MainActor () -> Void) {
        guard seconds > 0 else { action(); return }
        continuation = action
        let token = ticket
        wait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, token == self.ticket else { return }
            self.wait = nil
            if !self.paused { action() }
        }
    }

    func togglePause() {
        guard continuous else { return }
        if paused {
            paused = false
            if pending != nil {
                if !engine.resume() { start() }
            } else {
                continuation?()
            }
        } else {
            paused = true
            wait?.cancel()
            wait = nil
            if pending != nil, !engine.pause() {
                // A voice may still be starting. Resume from the beginning of this line.
                ticket = UUID()
                engine.stop()
            }
        }
    }
}

extension Reader {
    private var readingSpeechVisible: Bool {
        sheet == .previous || (readingPageVisible && showNotes && !previous && (sheet == nil || sheet == .speech) && !changingPage)
    }

    var canReadPage: Bool {
        !busy && readingSpeechVisible && lines.contains { pageKinds.contains($0.kind) }
    }

    private var pageKinds: Set<Line.Kind> {
        speechSettings.includeSounds ? visibleKinds : visibleKinds.subtracting([.sound])
    }

    var readingSpaceAction: SpaceAction? {
        if speech.continuous { return speech.paused ? .resume : .pause }
        let needsRepeat = lineFocus.repeatPending && speechSettings.repeatLines
        if speech.target == nil, lineFocus.hasPlayed, !needsRepeat {
            if nextSpokenLine != nil { return canReadPage ? .readFromNext : nil }
            if nextPage != nil { return .nextPage }
            return canReadPage ? .readFromStart : nil
        }
        guard canReadPage else { return nil }
        guard let id = lineFocus.selectedID,
              let line = lines.first(where: { $0.order == id && visibleKinds.contains($0.kind) }) else {
            return .readFromStart
        }
        guard pageKinds.contains(line.kind) else {
            return nextSpokenLine == nil ? .readFromStart : .readFromNext
        }
        if speech.target == .single(id) { return .joinReading }
        return needsRepeat ? .repeatFocus : .readFromFocus
    }

    func listen(to id: Int, slow: Bool = false) {
        guard readingSpeechVisible,
              let line = lines.first(where: { $0.order == id && visibleKinds.contains($0.kind) }) else { return }
        let repeated = lineFocus.selectedID == id && lineFocus.repeatPending
        if !repeated { lineFocus.select(id) }
        speech.play(speechSettings.request(for: line, slow: slow), target: .single(id)) { [weak self] in
            self?.didReadLine(line, repeated: repeated)
        }
    }

    func toggleLine(_ id: Int) {
        guard lines.contains(where: { $0.order == id && visibleKinds.contains($0.kind) }) else { return }
        lineFocus.toggle(id)
        if lineFocus.selectedID == id, speech.target?.lineID != id { didSelect(id) }
    }

    private func didSelect(_ id: Int) {
        if speechSettings.autoRead { listen(to: id) }
        else { speech.stop() }
    }

    func stepLine(forward: Bool) {
        let kinds = speech.continuous ? pageKinds : visibleKinds
        guard let next = lineFocus.neighbor(in: orderedLines, kinds: kinds, forward: forward) else { return }
        if speech.continuous {
            playPageLine(next, paused: speech.paused)
        } else {
            lineFocus.select(next.order)
            didSelect(next.order)
        }
    }

    func togglePageReading(fromStart: Bool = false) {
        if speech.continuous && !fromStart {
            speech.togglePause()
            if !speech.paused { refreshLookahead() }
            return
        }
        guard canReadPage else { return }
        let ordered = orderedLines
        let kinds = pageKinds
        let start = fromStart ? nil : lineFocus.selectedID
        let index = ordered.firstIndex { $0.order == start } ?? 0
        guard let first = ordered[index...].first(where: { kinds.contains($0.kind) })
                ?? ordered.first(where: { kinds.contains($0.kind) }) else { return }
        if first.order == start, speech.continueAsPage(first.order) {
            refreshLookahead()
        } else {
            playPageLine(first, repeated: first.order == start && lineFocus.repeatPending)
        }
    }

    private func playPageLine(_ line: Line, paused: Bool = false, repeated: Bool = false) {
        if !repeated { lineFocus.select(line.order) }
        speech.play(speechSettings.request(for: line), target: .page(line.order), paused: paused) { [weak self] in
            self?.didReadLine(line, repeated: repeated)
        }
        refreshLookahead()
    }

    private func didReadLine(_ line: Line, repeated: Bool) {
        let repeatPending = !repeated && speechSettings.repeatLines && pageKinds.contains(line.kind)
        lineFocus.didRead(line.order, repeatPending: repeatPending)
        guard speech.continuous, repeatPending || nextSpokenLine != nil else {
            speech.stop()
            return
        }
        speech.afterGap(speechSettings.gap.seconds) { [weak self] in
            guard let self else { return }
            if !repeated && self.speechSettings.repeatLines && self.pageKinds.contains(line.kind) {
                self.playPageLine(line, repeated: true)
            } else {
                self.advancePageReading()
            }
        }
    }

    private var nextSpokenLine: Line? {
        lineFocus.neighbor(in: orderedLines, kinds: pageKinds, forward: true)
    }

    func advancePageReading() {
        if let next = nextSpokenLine { playPageLine(next) }
        else { speech.stop() }
    }

    private func refreshLookahead() {
        guard speech.continuous, speech.usingVoicevox else { return }
        let next = speech.paused ? nil : nextSpokenLine.map { speechSettings.request(for: $0) }
        speech.voicevox.prefetch(next)
    }

    func recheckSpeech() {
        guard let id = speech.target?.lineID else { return }
        let kinds = speech.continuous ? pageKinds : visibleKinds
        if lines.contains(where: { $0.order == id && kinds.contains($0.kind) }) { refreshLookahead() }
        else if speech.continuous, let next = nextSpokenLine { playPageLine(next, paused: speech.paused) }
        else { speech.stop() }
    }
}
