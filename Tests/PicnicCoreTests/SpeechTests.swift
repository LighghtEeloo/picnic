import Carbon.HIToolbox
import Foundation
import Testing
import PicnicCore
@testable import Picnic

@MainActor
final class SimulatedSpeech: SpeechEngine {
    let voices = [SpeechVoice(id: "ja", name: "Kyoko")]
    private(set) var requests: [SpeechRequest] = []
    private(set) var paused = false
    var canPause = true
    private(set) var current: (@MainActor (SpeechResult) -> Void)?

    func speak(_ request: SpeechRequest, completion: @escaping @MainActor (SpeechResult) -> Void) {
        #expect(current == nil)
        requests.append(request)
        current = completion
    }

    func finish(_ result: SpeechResult = .finished) {
        let done = current
        current = nil
        done?(result)
    }

    func pause() -> Bool {
        paused = canPause && current != nil
        return paused
    }

    func resume() -> Bool {
        defer { paused = false }
        return paused
    }

    func stop() {
        current = nil
        paused = false
    }
}

@MainActor
struct SpeechTests {
    private let name = UUID().uuidString
    private let engine = SimulatedSpeech()

    private func withReader(_ store: PageStore? = nil,
                            _ run: @MainActor (Reader, UserDefaults) async throws -> Void) async throws {
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let reader = Reader(defaults: defaults, store: store ?? PageStore(), speechEngine: engine)
        reader.speechSettings.gap = SentenceGap(seconds: 0)
        try await run(reader, defaults)
    }

    @Test func shortGapsGetTwiceTheSliderTravel() throws {
        var gap = SpeechSettings().gap
        #expect(gap.seconds == 1 && gap.tick == 20)
        for tick in 0...30 {
            gap.tick = Double(tick)
            let milliseconds = tick <= 20 ? tick * 50 : 1000 + (tick - 20) * 100
            #expect(abs(gap.seconds * 1000 - Double(milliseconds)) < 0.001)
            #expect(gap.tick == Double(tick))
            let data = try JSONEncoder().encode(gap)
            #expect(try JSONDecoder().decode(Double.self, from: data) == gap.seconds)
            #expect(try JSONDecoder().decode(SentenceGap.self, from: data) == gap)
        }
        gap.tick = -1
        #expect(gap.seconds == 0)
        gap.tick = 31
        #expect(gap.seconds == 2)
    }

    @Test func speechRequestsUseEnglishKatakanaReadings() {
        let line = Line(1, .single, nil, "NIRVANA大好き!!", "最喜欢NIRVANA!!",
                        english: [["NIRVANA", "ニルヴァーナ"]])
        var settings = SpeechSettings()
        settings.rate = 1.2
        #expect(settings.request(for: line) == SpeechRequest(text: "ニルヴァーナ大好き!!", voiceID: "", rate: 1.2))
        settings.preferKana = false
        #expect(settings.request(for: line).text == line.ja)
    }

    @Test func boundSavedGapsWithoutResettingSpeechPreferences() async throws {
        try await withReader { reader, defaults in
            for (value, expected) in [(-1.0, 0.0), (0.35, 0.35), (1.5, 1.5), (2.5, 2.0), (3.0, 2.0)] {
                let json = """
                {"voiceID":"ja","rate":1.2,"gap":\(value),"preferKana":true,"autoRead":false,"includeSounds":true,"repeatLines":false}
                """
                defaults.set(Data(json.utf8), forKey: "speechSettings")
                let restored = Reader(defaults: defaults, speechEngine: engine).speechSettings
                #expect(restored.gap.seconds == expected)
                #expect(restored.voiceID == "ja" && restored.rate == 1.2 && restored.includeSounds)
            }
            reader.speechSettings.gap.tick = 7
            let reopened = Reader(defaults: defaults, speechEngine: engine)
            #expect(reopened.speechSettings.gap.seconds == 0.35)
        }
    }

    @Test func autoReadOnlySpeaksNewManualFocusOnce() async throws {
        try await withReader { reader, defaults in
            reader.toggleLine(1)
            #expect(!reader.speechSettings.autoRead && engine.requests.isEmpty)
            reader.speechSettings.autoRead = true
            #expect(Reader(defaults: defaults, speechEngine: engine).speechSettings.autoRead)
            reader.toggleLine(2)
            #expect(reader.speech.target == .single(2) && engine.requests.count == 1)
            engine.finish()
            let enter = try readingKey(kVK_Return)
            #expect(reader.handleReadingKey(enter))
            #expect(reader.lineFocus.selectedID == nil && engine.current == nil)
            #expect(reader.handleReadingKey(enter))
            #expect(reader.speech.target == .single(2) && engine.requests.count == 2)
            #expect(reader.handleReadingKey(try readingKey(kVK_DownArrow)))
            #expect(reader.speech.target == .single(3) && engine.requests.count == 3)
            reader.speechSettings.autoRead = false
            reader.toggleLine(4)
            #expect(engine.current == nil && engine.requests.count == 3)
        }
    }

    @Test func spaceStartsUnheardFocusAndAdvancesAfterManualPlayback() async throws {
        try await withReader { reader, _ in
            let space = try readingKey(kVK_Space)
            reader.toggleLine(2)
            #expect(reader.spaceAction == .readFromFocus && reader.handleReadingKey(space))
            #expect(reader.speech.target == .page(2) && engine.requests.count == 1)
            reader.speech.stop()
            #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_R, modifiers: .shift)))
            #expect(reader.spaceAction == .joinReading && engine.requests.last?.rate == 0.75)
            engine.finish()
            #expect(reader.speech.target == nil && reader.lineFocus.selectedID == 2)
            #expect(reader.spaceAction == .readFromNext)
            #expect(reader.handleReadingKey(try readingKey(kVK_Space, repeating: true)))
            #expect(engine.requests.count == 2 && reader.lineFocus.selectedID == 2)
            #expect(reader.handleReadingKey(space))
            #expect(reader.speech.target == .page(3) && engine.requests.count == 3)
            #expect(engine.requests.last?.rate == 1 && reader.lineFocus.selectedID == 3)
            engine.finish()
            #expect(reader.speech.target == .page(4))
        }
    }

    @Test func onlyTheCurrentSuccessfulPlaybackAdvancesSpace() async throws {
        try await withReader { reader, _ in
            let space = try readingKey(kVK_Space)
            reader.listen(to: 1)
            let stale = try #require(engine.current)
            reader.toggleLine(3)
            stale(.finished)
            #expect(reader.spaceAction == .readFromFocus && reader.lineFocus.selectedID == 3)
            for failure in [SpeechResult.cancelled, .unavailable] {
                reader.listen(to: 3)
                engine.finish(failure)
                #expect(reader.spaceAction == .readFromFocus && reader.speech.target == nil)
            }
            reader.listen(to: 3)
            #expect(reader.handleReadingKey(space))
            #expect(reader.speech.target == .page(3) && engine.requests.count == 4)
            reader.speech.stop()
            reader.listen(to: 3)
            engine.finish()
            #expect(reader.spaceAction == .readFromNext)
            reader.readingOrder.pages = .leftToRight
            #expect(reader.spaceAction == .readFromFocus)
            reader.listen(to: 3)
            engine.finish()
            #expect(reader.spaceAction == .readFromStart) // Last line of the settings page.
            reader.toggleLine(3)
            reader.toggleLine(3)
            #expect(reader.spaceAction == .readFromFocus)
            #expect(reader.handleReadingKey(space) && reader.speech.target == .page(3))
        }
    }

    @Test func spaceContinuesAutoReadWithoutRestartingOrAddingARepeat() async throws {
        try await withReader { reader, _ in
            let space = try readingKey(kVK_Space)
            reader.visibleKinds = [.dialogue]
            reader.speechSettings.autoRead = true
            reader.speechSettings.repeatLines = true
            reader.toggleLine(4)
            #expect(reader.speech.target == .single(4))
            #expect(reader.handleReadingKey(space))
            #expect(reader.speech.target == .page(4) && reader.lineFocus.selectedID == 4)
            #expect(reader.spaceAction == .pause && engine.requests.count == 1)
            #expect(reader.handleReadingKey(space) && engine.paused)
            #expect(reader.handleReadingKey(space) && !engine.paused)
            #expect(engine.requests.count == 1)
            engine.finish()
            #expect(reader.speech.target == .page(4) && engine.requests.count == 2)
            engine.finish()
            #expect(reader.speech.target == .page(5) && engine.requests.count == 3)
            engine.finish()
            #expect(reader.spaceAction == .pause)
            engine.finish()
            #expect(reader.speech.target == nil && reader.spaceAction == .readFromStart)
            #expect(engine.requests.count == 4)
        }
    }

    @Test func explicitRestartAndCancelledAutoReadNeverAdvanceFromAnOldCallback() async throws {
        try await withReader { reader, _ in
            reader.speechSettings.autoRead = true
            reader.toggleLine(1)
            let original = try #require(engine.current)
            reader.togglePageReading(fromStart: true)
            original(.finished)
            #expect(reader.speech.target == .page(1) && engine.requests.count == 2)
            reader.speech.stop()
            reader.toggleLine(2)
            let stale = try #require(engine.current)
            #expect(reader.handleReadingKey(try readingKey(kVK_Space)))
            #expect(reader.speech.target == .page(2) && engine.requests.count == 3)
            #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_S)))
            stale(.finished)
            #expect(reader.speech.target == nil && reader.spaceAction == .readFromFocus)
            #expect(engine.requests.count == 3)
        }
    }

    @Test func repeatAndSlowReadFollowSingleFocus() async throws {
        try await withReader { reader, defaults in
            let r = try readingKey(kVK_ANSI_R)
            #expect(!reader.handleReadingKey(r))
            reader.speechSettings.voiceID = "ja"
            reader.speechSettings.rate = 1.2
            reader.speechSettings.autoRead = true
            reader.stepLine(forward: true)
            #expect(engine.requests.first == SpeechRequest(text: "うみがみえてきたよ。", voiceID: "ja", rate: 1.2))
            reader.listen(to: 3)
            let stale = try #require(engine.current)
            #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_R, modifiers: .shift)))
            stale(.finished)
            #expect(reader.speech.target == .single(3))
            #expect(engine.requests.last?.text == "つぎのえきでおりようか。")
            #expect(engine.requests.last?.rate == 1.2 * 0.75)
            #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_R, repeating: true)))
            #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_E, modifiers: .command)))
            #expect(engine.requests.count == 3)
            #expect(reader.lineFocus.selectedID == 3)
            #expect(reader.handleReadingKey(try readingKey(kVK_Return)))
            #expect(reader.lineFocus.selectedID == nil && !reader.handleReadingKey(r))
            #expect(reader.handleReadingKey(try readingKey(kVK_Return)))
            #expect(reader.lineFocus.selectedID == 3 && engine.requests.count == 3)
            reader.speechSettings.preferKana = false
            #expect(reader.handleReadingKey(r))
            #expect(engine.requests.last?.text == Example.lines[2].ja)
            #expect(engine.requests.last?.rate == 1.2)
            reader.visibleKinds = [.narration]
            #expect(engine.current == nil)
            #expect(reader.handleReadingKey(r))
            #expect(engine.requests.count == 4)
            let reopened = Reader(defaults: defaults, speechEngine: engine)
            #expect(reopened.speechSettings == reader.speechSettings && reopened.speech.target == nil)
        }
    }

    @Test func pageReadingKeyAndMenuShareOneAction() async throws {
        try await withReader { reader, _ in
            let e = try readingKey(kVK_ANSI_E)
            reader.toggleLine(3)
            reader.toggleImmersion()
            #expect(reader.canUsePageReadingShortcut && reader.speech.pageReadingTitle == "朗读本页")
            #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_P)))
            #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_E, modifiers: .shift)))
            #expect(reader.handleReadingKey(e))
            #expect(reader.speech.target == .page(3) && reader.speech.pageReadingTitle == "暂停朗读")
            #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_E, repeating: true)))
            #expect(!engine.paused && engine.requests.count == 1)
            #expect(reader.pageReadingCommand(from: nil))
            #expect(engine.paused && reader.speech.pageReadingTitle == "继续朗读")
            #expect(reader.handleReadingKey(e))
            #expect(!engine.paused && engine.requests.count == 1)
            #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_S)))
            #expect(reader.speech.target == nil && reader.speech.pageReadingTitle == "朗读本页")
            reader.sheet = .speech
            #expect(!reader.handleReadingKey(e) && !reader.pageReadingCommand(from: nil))
            reader.sheet = nil
            reader.showNotes = false
            #expect(!reader.handleReadingKey(e) && !reader.pageReadingCommand(from: nil))
            #expect(engine.requests.count == 1)
        }
    }

    @Test func followLiveOrderAndKeepPauseAcrossSelectionChanges() async throws {
        try await withReader { reader, _ in
            reader.readingOrder.pages = .leftToRight
            let play = try readingKey(kVK_ANSI_E)
            #expect(reader.handleReadingKey(play))
            #expect(reader.speech.target == .page(4))
            engine.finish()
            #expect(reader.speech.target == .page(5))
            #expect(reader.handleReadingKey(play))
            #expect(reader.speech.paused && engine.paused)
            #expect(reader.handleReadingKey(play))
            #expect(!engine.paused && engine.requests.count == 2)
            #expect(reader.handleReadingKey(play))
            reader.visibleKinds = [.narration]
            #expect(reader.speech.paused && reader.lineFocus.selectedID == 6)
            #expect(engine.current == nil && engine.requests.count == 2)
            #expect(reader.handleReadingKey(play))
            #expect(reader.speech.target == .page(6) && engine.requests.count == 3)
            reader.visibleKinds = [.dialogue, .narration]
            engine.finish()
            #expect(reader.speech.target == .page(1))
            #expect(reader.handleReadingKey(try readingKey(kVK_DownArrow)))
            #expect(reader.speech.target == .page(2))
            reader.readingOrder.pages = .rightToLeft
            engine.finish()
            #expect(reader.speech.target == .page(3))
            reader.visibleKinds = []
            #expect(engine.current == nil && reader.speech.target == nil && !reader.canReadPage)
            #expect(!reader.handleReadingKey(play))
            #expect(reader.lineFocus.selectedID == 3) // Retain the last position while hidden.
        }
    }

    @Test func spokenPageSkipsFilteredLinesAndOptionalSounds() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lines = [
            Line(1, .single, nil, "今日", "今天", kana: [["今日","きょう"]]),
            Line(2, .single, nil, "ん？", "嗯？", kind: .thought),
            Line(3, .single, nil, "ドン", "咚", kind: .sound),
            Line(4, .single, nil, "またね", "再见")
        ]
        let store = PageStore(directory: folder)
        let entry = try await store.save(
            png: #require(Frame.png(Example.image)), page: .lines(lines), region: .single)
        try await withReader(store) { reader, _ in
            reader.togglePageReading()
            let stale = try #require(engine.current)
            await reader.openPage(entry)
            stale(.finished)
            #expect(reader.speech.target == nil && engine.current == nil)
            reader.speechSettings.repeatLines = true
            reader.visibleKinds = [.sound,.dialogue]
            reader.togglePageReading()
            for _ in 0..<4 { engine.finish() }
            #expect(engine.requests.dropFirst().map(\.text) == ["きょう","きょう","またね","またね"])
            #expect(reader.speech.target == nil && !reader.busy && reader.canPerformTranslation)
            reader.listen(to: 3)
            #expect(engine.requests.last?.text == "ドン")
            reader.speechSettings.includeSounds = true
            reader.speechSettings.repeatLines = false
            reader.togglePageReading()
            #expect(reader.speech.target == .page(3))
            let previous = try #require(engine.current)
            reader.visibleKinds = [.dialogue]
            #expect(reader.speech.target == .page(4))
            previous(.finished)
            #expect(reader.speech.target == .page(4))
            reader.togglePageReading(fromStart: true)
            engine.finish()
            #expect(reader.speech.target == .page(4))
            reader.end()
            #expect(reader.speech.target == nil && engine.current == nil)
        }
    }

    @Test func pauseAndCancelBetweenUtterances() async throws {
        try await withReader { reader, _ in
            reader.speechSettings.gap = SentenceGap(seconds: 0.03)
            reader.togglePageReading()
            engine.finish()
            reader.togglePageReading()
            try await Task.sleep(for: .milliseconds(60))
            #expect(engine.requests.count == 1 && reader.speech.paused)
            reader.togglePageReading()
            #expect(reader.speech.target == .page(2))
            engine.finish()
            #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_S)))
            try await Task.sleep(for: .milliseconds(60))
            #expect(engine.requests.count == 2 && reader.speech.target == nil)
            engine.canPause = false
            reader.togglePageReading()
            reader.togglePageReading()
            #expect(engine.current == nil)
            reader.togglePageReading()
            #expect(engine.current != nil)
            engine.finish(.unavailable)
            #expect(reader.speech.unavailable && reader.speech.target == nil)
            reader.listen(to: 1)
            #expect(!reader.speech.unavailable)
            reader.showNotes = false
            #expect(engine.current == nil)
        }
    }
}
