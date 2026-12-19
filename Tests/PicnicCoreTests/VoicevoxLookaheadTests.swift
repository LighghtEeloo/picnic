import Carbon.HIToolbox
import Foundation
import Testing
import PicnicCore
@testable import Picnic

/// A WAV is just its request index. Playback ends only when the test advances it.
@MainActor
private final class SimulatedVoicevox: VoicevoxServing, VoicevoxPlayback {
    let package = VoicevoxPackage(cache: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    var stopping: Task<Bool, Never>? { nil }
    var held: Set<Int> = []
    var failures: Set<Int> = []
    private(set) var cancelled: Set<Int> = []
    private(set) var requests: [SpeechRequest] = []
    private(set) var duringPlayback: [Bool] = []
    private(set) var played: [Int] = []
    private var completion: (@MainActor (SpeechResult) -> Void)?

    func voices() async throws -> [SpeechVoice] { [.init(id: "1", name: "声")] }
    func shutdown() {}

    func audio(for request: SpeechRequest) async throws -> Data {
        let index = requests.count
        requests.append(request)
        duringPlayback.append(completion != nil)
        defer { if Task.isCancelled { cancelled.insert(index) } }
        while held.contains(index) { try await Task.sleep(for: .milliseconds(5)) }
        if failures.contains(index) { throw VoicevoxFailure.synthesis }
        return Data([UInt8(index)])
    }

    func play(_ data: Data, completion: @escaping @MainActor (SpeechResult) -> Void) throws {
        #expect(self.completion == nil)
        played.append(Int(try #require(data.first)))
        self.completion = completion
    }

    func finish() {
        let done = completion
        completion = nil
        done?(.finished)
    }

    func pause() -> Bool { completion != nil }
    func resume() -> Bool { completion != nil }
    func stop() { completion = nil }
}

@MainActor
struct VoicevoxLookaheadTests {
    private let vox = SimulatedVoicevox()

    private func withReader(_ store: PageStore? = nil,
                            _ run: @MainActor (Reader) async throws -> Void) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let engine = VoicevoxEngine(server: vox, output: vox)
        let reader = Reader(defaults: defaults, camera: SimulatedCamera(), store: store ?? PageStore(),
                            speechEngine: SimulatedSpeech(), voicevox: engine)
        defer {
            reader.end()
            defaults.removePersistentDomain(forName: suite)
        }
        reader.speechSettings.source = .voicevox
        reader.speechSettings.gap = SentenceGap(seconds: 0)
        try await run(reader)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    @Test func spaceKeepsPendingAutoReadSynthesisAndStartsLookahead() async throws {
        try await withReader { reader in
            vox.held = [0]
            reader.speechSettings.autoRead = true
            reader.toggleLine(1)
            try await waitFor { vox.requests.count == 1 }
            #expect(reader.handleReadingKey(try readingKey(kVK_Space)))
            #expect(reader.speech.target == .page(1) && reader.speech.voicevox.preparing)
            vox.held.remove(0)
            try await waitFor { !vox.played.isEmpty && vox.requests.count >= 2 }
            #expect(vox.played == [0] && vox.cancelled.isEmpty)
            #expect(vox.duringPlayback == [false, true] && reader.lineFocus.selectedID == 1)
            vox.finish()
            try await waitFor { vox.played.count == 2 }
            #expect(vox.played == [0, 1] && reader.speech.target == .page(2))
        }
    }

    @Test func spaceAfterFinishedAutoReadSynthesizesOnlyTheNextLineAndItsLookahead() async throws {
        try await withReader { reader in
            reader.speechSettings.autoRead = true
            reader.toggleLine(1)
            try await waitFor { vox.played == [0] }
            vox.finish()
            #expect(reader.spaceAction == .readFromNext && reader.lineFocus.selectedID == 1)
            #expect(reader.handleReadingKey(try readingKey(kVK_Space)))
            try await waitFor { vox.requests.count >= 3 }
            #expect(vox.requests.map(\.text) == Example.lines.prefix(3).map { $0.speechText(preferKana: true) })
            #expect(vox.played == [0, 1] && vox.duringPlayback == [false, false, true])
            #expect(reader.speech.target == .page(2) && reader.lineFocus.selectedID == 2)
        }
    }

    @Test func prepareOnlyNextReadableLineAndReuseBothWavesOnRepeat() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PageStore(directory: directory)
        let entry = try await store.save(
            png: #require(Frame.png(Example.image)), page: .lines([
                Line(1, .single, nil, "今日", "今天", kana: [["今日", "きょう"]]),
                Line(2, .single, nil, "ん？", "嗯？", kind: .thought),
                Line(3, .single, nil, "ドン", "咚", kind: .sound),
                Line(4, .single, nil, "またね", "再见")
            ]), region: .single)
        try await withReader(store) { reader in
            await reader.openPage(entry)
            reader.visibleKinds = [.dialogue, .sound]
            reader.speechSettings.repeatLines = true
            reader.togglePageReading()
            try await waitFor { vox.requests.count == 2 }
            #expect(vox.requests.map(\.text) == ["きょう", "またね"])
            #expect(vox.duringPlayback == [false, true] && vox.played == [0])
            #expect(!reader.speech.voicevox.preparing && reader.lineFocus.selectedID == 1)

            vox.held = [2]
            reader.speechSettings.includeSounds = true
            try await waitFor { vox.requests.last?.text == "ドン" }
            reader.visibleKinds = [.dialogue]
            try await waitFor { vox.cancelled.contains(2) && vox.requests.count == 4 }
            #expect(vox.requests.last?.text == "またね" && reader.lineFocus.selectedID == 1)
            vox.finish()
            try await waitFor { vox.played == [0, 0] }
            #expect(reader.lineFocus.selectedID == 1)
            vox.finish()
            try await waitFor { vox.played == [0, 0, 3] }
            #expect(reader.lineFocus.selectedID == 4)
            vox.finish()
            try await waitFor { vox.played == [0, 0, 3, 3] }
            #expect(reader.spaceAction == .pause)
            vox.finish()
            #expect(vox.requests.count == 4 && reader.speech.target == nil)
            #expect(reader.spaceAction == .nextPage)
            reader.toggleLine(1)
            #expect(reader.spaceAction == .readFromFocus)
        }
    }

    @Test func adoptUnfinishedSynthesisOnceAndCancelItOnStop() async throws {
        try await withReader { reader in
            vox.held = [1, 2]
            reader.togglePageReading()
            try await waitFor { vox.requests.count == 2 }
            vox.finish()
            #expect(reader.speech.target == .page(2) && reader.speech.voicevox.preparing)
            vox.held.remove(1)
            try await waitFor { vox.played == [0, 1] && vox.requests.count == 3 }
            #expect(vox.requests.map(\.text) == Example.lines.prefix(3).map { $0.speechText(preferKana: true) })
            vox.finish()
            #expect(reader.speech.target == .page(3))
            reader.speech.stop()
            try await waitFor { vox.cancelled.contains(2) }
            #expect(vox.played == [0, 1] && vox.requests.count == 3)
            #expect(reader.speech.target == nil && !reader.speech.voicevox.preparing)
        }
    }

    @Test func recheckOrderAndVoiceDuringGapWithoutMovingFocusEarly() async throws {
        try await withReader { reader in
            reader.speechSettings.gap = SentenceGap(seconds: 0.05)
            reader.togglePageReading()
            try await waitFor { vox.requests.count == 2 }
            vox.finish()
            reader.readingOrder.dialogue = .leftToRight
            reader.speechSettings.preferKana = false
            reader.speechSettings.selectedVoiceID = "7"
            reader.speechSettings.rate = 1.2
            #expect(reader.lineFocus.selectedID == 1 && vox.played == [0])
            try await waitFor { vox.played.count == 2 }
            let second = try #require(vox.played.last)
            #expect(vox.requests[second] == SpeechRequest(text: Example.lines[2].ja, voiceID: "7", rate: 1.2))
            #expect(reader.lineFocus.selectedID == 3)
            reader.end()
            #expect(reader.lineFocus.selectedID == nil && reader.speech.target == nil)
        }
    }

    @Test func retrySpeculativeFailureOnlyOnDemandAndDiscardLookaheadForSingleRead() async throws {
        try await withReader { reader in
            vox.failures = [1]
            vox.held = [3]
            reader.togglePageReading()
            try await waitFor { vox.requests.count == 2 }
            #expect(reader.speech.errorMessage == nil && reader.speech.voicevox.failure == nil)
            vox.finish()
            try await waitFor { vox.requests.count == 4 }
            #expect(vox.requests[1] == vox.requests[2] && vox.played == [0, 2])
            reader.listen(to: 4)
            try await waitFor { vox.cancelled.contains(3) && vox.played.last == 4 }
            #expect(reader.lineFocus.selectedID == 4 && vox.requests.count == 5)
            vox.finish()
            #expect(reader.speech.target == nil && reader.speech.errorMessage == nil)
        }
    }

    @Test func pauseAndFilterOutCurrentLineThenEndWhilePreparingAnother() async throws {
        try await withReader { reader in
            vox.held = [1, 3]
            reader.togglePageReading()
            try await waitFor { vox.requests.count == 2 }
            reader.togglePageReading()
            reader.visibleKinds = [.narration]
            try await waitFor { vox.cancelled.contains(1) }
            #expect(reader.speech.paused && reader.lineFocus.selectedID == 6)
            #expect(vox.played == [0] && vox.requests.count == 2)
            reader.togglePageReading()
            try await waitFor { vox.played == [0, 2] }
            #expect(vox.requests.last == reader.speechSettings.request(for: Example.lines[5]))
            reader.visibleKinds = Set(Line.Kind.allCases)
            reader.readingOrder.pages = .leftToRight
            try await waitFor { vox.requests.count == 4 }
            #expect(vox.requests.last == reader.speechSettings.request(for: Example.lines[0]))
            reader.end()
            try await waitFor { vox.cancelled.contains(3) }
            #expect(reader.lineFocus.selectedID == nil && reader.speech.target == nil)
            #expect(vox.played == [0, 2])
        }
    }

    @Test func failedRetryStopsBeforeSchedulingAnyFurtherAudio() async throws {
        try await withReader { reader in
            vox.failures = [1, 2]
            reader.togglePageReading()
            try await waitFor { vox.requests.count == 2 }
            #expect(reader.speech.errorMessage == nil)
            vox.finish()
            try await waitFor { reader.speech.unavailable }
            #expect(reader.speech.voicevox.failure == .synthesis && reader.speech.target == nil)
            #expect(vox.requests.count == 3 && vox.played == [0])
        }
    }
}
