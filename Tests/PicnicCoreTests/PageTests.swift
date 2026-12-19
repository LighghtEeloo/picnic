import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Picnic
import PicnicCore

@MainActor
func readingKey(_ code: Int, modifiers: NSEvent.ModifierFlags = [], repeating: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                  windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                  isARepeat: repeating, keyCode: UInt16(code)))
}

private actor SampleTranslator: Translator {
    var received: [Data] = []
    var regions: [Region] = []
    let lines: [Line]
    let fail: Bool

    init(lines: [Line], fail: Bool = false) {
        self.lines = lines
        self.fail = fail
    }

    func translate(png: Data, region: Region, onLine: @Sendable (Line) async -> Void) async throws -> Page {
        received.append(png)
        regions.append(region)
        for line in lines { await onLine(line) }
        if fail { throw TranslationError.incomplete }
        return lines.isEmpty ? .silent : .lines(lines)
    }
}

@MainActor
struct PageTests {
    private let suite = UUID().uuidString
    private var directory: URL { FileManager.default.temporaryDirectory.appending(path: suite) }
    private let lines = [
        Line(1, .right, "格一", "今日、今日。", "今天，今天。", kind: .thought,
             box: CGRect(x: 0.7, y: 0.1, width: 0.1, height: 0.2),
             kana: [["今日",nil], ["今日","きょう"]], romaji: [["今日","kyō"], ["今日",nil]], panelRow: 1),
        Line(2, .right, nil, "うん。", "嗯。", box: CGRect(x: 0.6, y: 0.5, width: 0.1, height: 0.1)),
        Line(3, .left, nil, "夏。", "夏天。", kind: .narration, unclear: true),
        Line(4, .left, nil, "ドン", "咚", kind: .sound)
    ]

    private func waitForReply(_ reader: Reader) async throws {
        for _ in 0..<500 where reader.busy { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!reader.busy)
    }

    @Test func stepThroughOnlyVisibleLinesInCurrentReadingOrder() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = PageStore(directory: directory)
        let entry = try await store.save(png: #require(Frame.png(Example.image)), page: .lines(lines), region: .spread)
        let reader = Reader(defaults: defaults, store: store)
        await reader.openPage(entry)
        let up = try readingKey(kVK_UpArrow)
        let down = try readingKey(kVK_DownArrow, modifiers: [.numericPad, .function])
        let enter = try readingKey(kVK_Return)
        reader.visibleKinds = [.thought, .sound]
        #expect(reader.handleReadingKey(down))
        #expect(reader.lineFocus.selectedID == 1)
        #expect(reader.handleReadingKey(up))
        #expect(reader.lineFocus.selectedID == 1)
        #expect(reader.handleReadingKey(down))
        #expect(reader.lineFocus.selectedID == 4) // Unlocated, after two hidden lines.
        #expect(reader.handleReadingKey(enter))
        #expect(reader.lineFocus.selectedID == nil && reader.lineFocus.anchorID == 4)
        #expect(reader.handleReadingKey(try readingKey(kVK_Return, repeating: true)))
        #expect(reader.lineFocus.selectedID == nil)
        #expect(reader.handleReadingKey(enter))
        #expect(reader.lineFocus.selectedID == 4)

        reader.visibleKinds = [.dialogue, .narration]
        #expect(reader.handleReadingKey(enter))
        #expect(reader.lineFocus.selectedID == 4) // Hidden selection is never acted on.
        #expect(reader.handleReadingKey(up))
        #expect(reader.lineFocus.selectedID == 3)
        reader.readingOrder.pages = .leftToRight
        #expect(reader.lineFocus.selectedID == 3)
        #expect(reader.handleReadingKey(down))
        #expect(reader.lineFocus.selectedID == 2)
        #expect(reader.handleReadingKey(down))
        #expect(reader.lineFocus.selectedID == 2) // Last visible line; no wrap.
        #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_KeypadEnter)))
        #expect(reader.lineFocus.selectedID == nil)
        #expect(reader.handleReadingKey(enter))
        reader.visibleKinds = Set(Line.Kind.allCases)
        #expect(reader.lineFocus.selectedID == 2)
        reader.visibleKinds = []
        #expect(reader.handleReadingKey(up))
        #expect(reader.handleReadingKey(enter))
        reader.toggleLine(3)
        #expect(reader.lineFocus.selectedID == 2)
        #expect(!reader.busy && reader.canPerformTranslation)
    }

    @Test func localArrowsPreserveImmersionAndNeverSend() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = PageStore(directory: directory)
        let translator = SampleTranslator(lines: lines)
        let reader = Reader(defaults: defaults, store: store) { _, _ in translator }
        let png = try #require(Frame.png(Example.image))
        let earlier = try await store.save(png: png, page: .silent, region: .single, date: .now.addingTimeInterval(-60))
        let later = try await store.save(png: png, page: .lines(lines), region: .spread)
        await reader.refreshPages()
        let left = try readingKey(kVK_LeftArrow)
        let right = try readingKey(kVK_RightArrow)
        let tab = try readingKey(kVK_Tab)
        func turn(_ key: NSEvent, to entry: PageStore.Entry) async throws {
            try #require(reader.handleReadingKey(key))
            for _ in 0..<300 where reader.selectedEntry?.id != entry.id {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(reader.selectedEntry?.id == entry.id)
            #expect(reader.canPerformTranslation && reader.lineFocus.selectedID == nil)
        }
        try await turn(left, to: later)
        #expect(!reader.handleReadingKey(right))
        #expect(reader.handleReadingKey(try readingKey(kVK_UpArrow)))
        #expect(reader.lineFocus.selectedID == 4)
        #expect(reader.handleReadingKey(tab))
        #expect(reader.handleReadingKey(try readingKey(kVK_Tab, repeating: true)))
        #expect(reader.immersive && reader.lineFocus.selectedID == 4)
        reader.readingOrder.pages = .leftToRight
        try await turn(left, to: earlier)
        #expect(!reader.handleReadingKey(left))
        #expect(reader.immersive && reader.silent && reader.lineFocus.anchorID == nil)
        try await turn(right, to: later)
        #expect(reader.immersive && reader.lineFocus.anchorID == nil)
        let escape = try readingKey(kVK_Escape)
        #expect(reader.handleReadingKey(escape))
        #expect(!reader.immersive && !reader.handleReadingKey(escape))
        #expect(reader.handleReadingKey(tab))
        reader.end()
        #expect(!reader.immersive && reader.isSettingsPage)
        #expect(await translator.received.isEmpty)
    }

    @Test func readingKeysRespectModifiersAndSheetFocus() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reader = Reader(defaults: defaults)
        #expect(!reader.handleReadingKey(try readingKey(kVK_Tab, modifiers: .shift)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_DownArrow, modifiers: .command)))
        reader.sheet = .settings
        #expect(!reader.handleReadingKey(try readingKey(kVK_Tab)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_DownArrow)))
        #expect(!reader.immersive && reader.lineFocus.selectedID == nil)
        reader.sheet = nil
        reader.toggleLine(2)
        #expect(reader.handleReadingKey(try readingKey(kVK_DownArrow)))
        #expect(reader.lineFocus.selectedID == 3)
        reader.showNotes = false
        #expect(!reader.handleReadingKey(try readingKey(kVK_Return)))
        #expect(reader.lineFocus.selectedID == 3)
    }

    @Test func kindsFilterCardsAndUnlocatedWithoutMovingFocus() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reader = Reader(defaults: defaults)
        #expect(reader.visibleKinds == Set(Line.Kind.allCases))
        reader.visibleKinds = [.dialogue, .sound]
        reader.lineFocus.toggle(2)
        let page = ReadingPage(reader: reader, image: Example.image, lines: lines, title: "筛选", silent: false,
                               showNotes: .constant(true), visibleKinds: .constant(reader.visibleKinds),
                               lineFocus: reader.lineFocus)
        #expect(page.visibleLines.map(\.order) == [2, 4])
        let notes = Annotation.located(page.visibleLines)
        #expect(notes.map(\.number) == [1] && notes.map(\.id) == [2])
        #expect(page.visibleLines.filter { $0.box == nil }.map(\.kind) == [.sound])
        #expect(Reader(defaults: defaults).visibleKinds == [.dialogue, .sound])
        reader.visibleKinds = Set(Line.Kind.allCases)
        #expect(reader.lineFocus.selectedID == 2 && !reader.busy)
    }

    @Test func secondSpaceSendsOnlyTheFrozenCropAndOpensOffline() async throws {
        let space = try readingKey(kVK_Space)
        let heldSpace = try readingKey(kVK_Space, repeating: true)
        let n = try readingKey(kVK_ANSI_N)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let camera = SimulatedCamera()
        camera.devices = [CameraOption(id: "mock", name: "Aurora")]
        let store = PageStore(directory: directory)
        let translator = SampleTranslator(lines: lines)
        let speech = SimulatedSpeech()
        let reader = Reader(defaults: defaults, camera: camera, store: store, speechEngine: speech) { _, _ in translator }
        reader.saveSettings(TranslationSettings(provider: .agy))
        reader.visibleKinds = [.dialogue]
        await reader.connect()
        camera.output?(Example.image, 0)
        for _ in 0..<100 where reader.frame == nil { await Task.yield() }
        reader.selection = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        #expect(reader.spaceAction == .preview && !reader.handleReadingKey(n))
        #expect(!reader.handleReadingKey(try readingKey(kVK_Space, modifiers: .command)))
        #expect(reader.handleReadingKey(space))
        let frozen = try #require(reader.pending)
        #expect(reader.spaceAction == .confirm && !reader.handleReadingKey(n))
        #expect(!reader.handleReadingKey(try readingKey(kVK_Tab)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_Escape)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_Return)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_R)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_E)))
        #expect(!reader.pageReadingCommand(from: nil))
        #expect(speech.requests.isEmpty)
        let png = try #require(Frame.png(frozen))
        #expect(reader.sheet == nil && frozen.width == 960 && !reader.framing && reader.nextPage == nil)
        #expect(reader.canPerformTranslation && !reader.canSwitch && reader.translationTitle == "确认并送译")
        #expect(reader.handleReadingKey(heldSpace))
        #expect(!reader.busy && reader.pending === frozen && reader.shot == nil)
        reader.sheet = .inspect
        #expect(!reader.canPerformTranslation)
        #expect(reader.spaceAction == nil && !reader.handleReadingKey(space))
        reader.sheet = nil
        #expect(reader.pending === frozen && !reader.busy)
        let other = Frame.rotate(Example.image, turns: 2)
        camera.output?(other, 0)
        for _ in 0..<100 where reader.frame !== other { await Task.yield() }
        #expect(reader.frame === other && reader.visible === frozen)
        #expect(try await store.entries().isEmpty)
        #expect(reader.handleReadingKey(space))
        #expect(reader.pending == nil && reader.shot === frozen && !reader.canPerformTranslation && reader.nextPage == nil)
        #expect(!reader.handleReadingKey(space) && !reader.handleReadingKey(n))
        try await waitForReply(reader)
        #expect(reader.handleReadingKey(heldSpace))
        #expect(reader.nextPage == .reframe && reader.shot === frozen)
        #expect(reader.spaceAction == .readFromStart && speech.requests.isEmpty)
        let entry = try #require(reader.entries.first)
        #expect(await translator.received == [png])
        #expect(try Data(contentsOf: directory.appending(path: entry.imageID).appending(path: "page.png")) == png)
        #expect(reader.lines.count == 4 && reader.failure == nil)

        #expect(reader.handleReadingKey(space))
        #expect(reader.speech.target == .page(2) && reader.lineFocus.selectedID == 2)
        #expect(reader.spaceAction == .pause)
        speech.finish()
        #expect(reader.spaceAction == .nextPage && reader.shot === frozen)
        #expect(reader.handleReadingKey(heldSpace) && reader.shot === frozen)
        #expect(reader.handleReadingKey(space))
        #expect(reader.framing && reader.visible === other && reader.nextPage == nil)
        #expect(reader.spaceAction == .send && reader.handleReadingKey(heldSpace))
        #expect(!reader.busy && reader.pending == nil)
        #expect(await translator.received == [png])
        #expect(reader.speech.target == nil && speech.current == nil && reader.previous)
        reader.sheet = .previous
        reader.listen(to: 2)
        #expect(speech.current != nil)
        reader.sheet = nil
        #expect(speech.current == nil)
        reader.lineFocus.toggle(1)
        await reader.openPage(entry)
        #expect(reader.canPerformTranslation && reader.canTranslate && reader.lineFocus.selectedID == nil)
        #expect(reader.nextPage == .resumeCamera)
        #expect(reader.spaceAction == .readFromStart && reader.handleReadingKey(space))
        #expect(!reader.busy && reader.pending == nil && reader.selectedEntry?.id == entry.id)
        #expect(speech.requests.last?.text == "うん。")
        #expect(reader.handleReadingKey(n))
        #expect(reader.framing && reader.device != nil && reader.visible === other && speech.current == nil)
        #expect(reader.spaceAction == .preview && reader.handleReadingKey(space))
        #expect(reader.pending != nil && !reader.busy)
        reader.end()

        let reopened = Reader(defaults: defaults, store: PageStore(directory: directory)) { _, _ in translator }
        await reopened.refreshPages()
        #expect(reopened.entries.map(\.id) == [entry.id])
        await reopened.openPage(try #require(reopened.entries.first))
        #expect(reopened.savedRegion == .spread && reopened.visible?.width == 960)
        #expect(reopened.lines.map(\.kind) == lines.map(\.kind))
        #expect(reopened.lines.map(\.kana) == lines.map(\.kana))
        #expect(reopened.lines.map(\.romaji) == lines.map(\.romaji))
        #expect(reopened.lines[0].panelRow == 1 && reopened.lines[2].unclear)
        #expect(reopened.lines[0].box == lines[0].box)
        #expect(reopened.canTranslate && reopened.device == nil && reopened.nextPage == .chooseImage)
        #expect(reopened.handleReadingKey(n) && reopened.importing)
        #expect(!reopened.handleReadingKey(n) && !reopened.handleReadingKey(space))
        reopened.importing = false
        #expect(reopened.selectedEntry?.id == entry.id && reopened.spaceAction == .readFromStart)
        reopened.newTranslation()
        #expect(reopened.isSettingsPage && reopened.visible === Example.image && reopened.selectedEntry == nil)
        #expect(!reopened.canTranslate && reopened.entries.count == 1 && reopened.nextPage == nil)
        #expect(await translator.received.count == 1)
    }

    @Test func nextShortcutSkipsReadingButNeverSendsCameraFrames() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let camera = SimulatedCamera()
        camera.devices = [CameraOption(id: "mock", name: "Aurora")]
        let translator = SampleTranslator(lines: lines)
        let speech = SimulatedSpeech()
        let reader = Reader(defaults: defaults, camera: camera, store: PageStore(directory: directory),
                            speechEngine: speech) { _, _ in translator }
        reader.saveSettings(TranslationSettings(provider: .agy))
        let n = try readingKey(kVK_ANSI_N)
        #expect(!reader.handleReadingKey(n))
        await reader.connect()
        camera.output?(Example.image, 0)
        for _ in 0..<100 where reader.frame == nil { await Task.yield() }
        reader.translate()
        reader.performTranslation()
        try await waitForReply(reader)
        reader.toggleImmersion()
        #expect(reader.nextPage == .reframe && reader.immersive)
        #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_N, repeating: true)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_N, modifiers: .command)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_N, modifiers: .shift)))
        reader.sheet = .speech
        #expect(!reader.nextPageCommand() && !reader.handleReadingKey(n))
        reader.sheet = nil
        #expect(reader.immersive && reader.handleReadingKey(n))
        #expect(!reader.immersive && reader.framing && reader.spaceAction == .send)
        #expect(!reader.handleReadingKey(n) && !reader.busy && speech.requests.isEmpty)
        #expect(await translator.received.count == 1)
        reader.end()
    }

    @Test func spaceAfterAutoReadSkipsHiddenLinesAndPreparesNextPageOnlyOnRequest() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = PageStore(directory: directory)
        let entry = try await store.save(png: #require(Frame.png(Example.image)), page: .lines(lines), region: .spread)
        let speech = SimulatedSpeech()
        let reader = Reader(defaults: defaults, store: store, speechEngine: speech)
        let space = try readingKey(kVK_Space)
        reader.speechSettings.autoRead = true
        reader.visibleKinds = [.thought, .narration, .sound]
        await reader.openPage(entry)
        reader.toggleLine(1)
        speech.finish()
        #expect(reader.spaceAction == .readFromNext && reader.lineFocus.selectedID == 1)
        #expect(reader.handleReadingKey(space))
        #expect(reader.speech.target == .page(3) && speech.requests.count == 2)
        speech.finish()
        #expect(reader.spaceAction == .nextPage && !reader.importing)

        // A single read of the last eligible line reaches the same step as page playback.
        #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_R)))
        #expect(reader.spaceAction == .joinReading)
        speech.finish()
        #expect(reader.spaceAction == .nextPage && !reader.importing && !reader.busy)
        reader.showNotes = false
        #expect(reader.spaceAction == .nextPage)
        #expect(reader.handleReadingKey(space) && reader.importing)
        #expect(speech.requests.count == 3 && reader.speech.target == nil && !reader.busy)
        reader.importing = false
        await reader.openPage(entry)
        #expect(reader.lineFocus.selectedID == nil && reader.spaceAction == .readFromStart)
    }

    @Test func spaceWaitsForTheLastRepeatAndIgnoresInterruptedSpeech() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = PageStore(directory: directory)
        let entry = try await store.save(png: #require(Frame.png(Example.image)), page: .lines(lines), region: .spread)
        let speech = SimulatedSpeech()
        let reader = Reader(defaults: defaults, store: store, speechEngine: speech)
        let space = try readingKey(kVK_Space)
        reader.speechSettings.gap = SentenceGap(seconds: 0)
        reader.speechSettings.repeatLines = true
        reader.speechSettings.autoRead = true
        reader.visibleKinds = [.dialogue, .narration, .sound]
        await reader.openPage(entry)
        #expect(reader.spaceAction == .readFromStart && speech.requests.isEmpty)
        #expect(reader.handleReadingKey(space))
        #expect(reader.lineFocus.selectedID == 2 && speech.requests.count == 1)
        #expect(reader.spaceAction == .pause && reader.handleReadingKey(space))
        #expect(reader.spaceAction == .resume && speech.paused)
        #expect(reader.handleReadingKey(try readingKey(kVK_Space, repeating: true)) && speech.paused)
        #expect(reader.handleReadingKey(space) && !speech.paused)
        let stale = try #require(speech.current)
        #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_S)))
        stale(.finished)
        #expect(reader.spaceAction == .readFromFocus && !reader.importing)
        reader.toggleLine(3)
        speech.finish()
        #expect(reader.spaceAction == .repeatFocus)
        #expect(reader.handleReadingKey(space))
        speech.finish(.unavailable)
        #expect(reader.spaceAction == .repeatFocus && reader.speech.unavailable)
        #expect(reader.handleReadingKey(space))
        speech.finish()
        #expect(reader.spaceAction == .nextPage && speech.requests.count == 4)
        reader.toggleLine(3)
        #expect(reader.spaceAction == .readFromStart && reader.lineFocus.selectedID == nil)
        #expect(reader.handleReadingKey(space))
        for _ in 0..<3 { speech.finish() }
        #expect(speech.requests.suffix(4).map(\.text) == ["うん。", "うん。", "夏。", "夏。"])
        #expect(reader.spaceAction == .pause && !reader.importing)
        speech.finish()
        #expect(reader.spaceAction == .nextPage && reader.lineFocus.selectedID == 3)
        #expect(reader.handleReadingKey(space) && reader.importing)
        reader.importing = false
        #expect(reader.selectedEntry?.id == entry.id && reader.spaceAction == .nextPage)
        reader.speechSettings.includeSounds = true
        #expect(reader.spaceAction == .readFromFocus)
        reader.visibleKinds = [.dialogue]
        #expect(reader.lineFocus.selectedID == 3 && reader.spaceAction == .readFromStart)
        reader.visibleKinds = []
        #expect(reader.spaceAction == nil && !reader.handleReadingKey(space))
        #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_N)) && reader.importing)
    }

    @Test func continuingFromAStillPageNeedsANewImageAndFreshConsent() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let image = directory.appending(path: "page.png")
        try #require(Frame.png(Example.image)).write(to: image)
        let translator = SampleTranslator(lines: [])
        let reader = Reader(defaults: defaults, store: PageStore(directory: directory.appending(path: "pages"))) {
            _, _ in translator
        }
        reader.saveSettings(TranslationSettings(provider: .agy))
        await reader.openPhoto(image)
        #expect(reader.nextPage == nil)
        reader.translate()
        reader.performTranslation()
        try await waitForReply(reader)
        #expect(reader.silent && reader.nextPage == .chooseImage && reader.device == nil)
        #expect(reader.spaceAction == .nextPage)
        #expect(reader.handleReadingKey(try readingKey(kVK_Space)) && reader.importing)
        reader.importing = false
        #expect(reader.silent && reader.nextPageCommand() && reader.importing)
        reader.importing = false
        await reader.openPhoto(image)
        #expect(reader.framing && reader.shot == nil && reader.nextPage == nil)
        reader.translate()
        #expect(reader.pending != nil && !reader.busy)
        #expect(await translator.received.count == 1)
    }

    @Test func trashMovesOnlyTheCurrentPageAndKeepsReadingLocally() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let pages = directory.appending(path: "Pages")
        let trash = directory.appending(path: "Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let store = PageStore(directory: pages) { url in
            try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
        }
        let png = try #require(Frame.png(Example.image))
        let older = try await store.save(png: png, page: .silent, region: .single, date: .now.addingTimeInterval(-60))
        let middle = try await store.save(png: png, page: .lines(lines), region: .spread)
        let newer = try await store.save(png: png, page: .silent, region: .detail, date: .now.addingTimeInterval(60))
        #expect(older.imageID == middle.imageID && middle.imageID == newer.imageID)
        let speech = SimulatedSpeech()
        let translator = SampleTranslator(lines: lines)
        let reader = Reader(defaults: defaults, store: store, speechEngine: speech) { _, _ in translator }
        await reader.refreshPages()
        await reader.openPage(middle)
        reader.toggleLine(2)
        reader.listen(to: 2)
        await reader.trashPage(older) // A stale menu action must not delete either page.
        #expect(try await store.entries().count == 3)
        #expect(reader.selectedEntry?.id == middle.id && speech.current != nil)

        await reader.trashPage(middle)
        #expect(reader.selectedEntry?.id == older.id && reader.silent)
        #expect(reader.lineFocus.anchorID == nil && speech.current == nil)
        #expect(reader.entries.map(\.id) == [newer.id, older.id])
        #expect(try await store.entries().map(\.id) == [newer.id, older.id])
        let movedVersion = trash.appending(path: middle.versionID + ".json")
        #expect(try JSONDecoder().decode(PageStore.Content.self, from: Data(contentsOf: movedVersion)).lines == lines)
        let shared = pages.appending(path: middle.imageID)
        #expect(try Data(contentsOf: shared.appending(path: "page.png")) == png)
        await reader.trashPage(older)
        #expect(reader.selectedEntry?.id == newer.id && reader.savedRegion == .detail)
        #expect(FileManager.default.fileExists(atPath: trash.appending(path: older.versionID + ".json").path))
        #expect(FileManager.default.fileExists(atPath: shared.appending(path: "page.png").path))
        #expect(try await store.entries().map(\.id) == [newer.id])
        await reader.trashPage(newer)
        #expect(reader.entries.isEmpty && reader.selectedEntry == nil && reader.isSettingsPage)
        #expect(try await store.entries().isEmpty)
        let movedImage = trash.appending(path: newer.imageID)
        #expect(try Data(contentsOf: movedImage.appending(path: "page.png")) == png)
        #expect(FileManager.default.fileExists(atPath: movedImage.appending(path: "translations")
            .appending(path: newer.versionID + ".json").path))
        #expect(await translator.received.isEmpty)
    }

    @Test func failedTrashKeepsThePageAndRejectsForeignFolders() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = PageStore(directory: directory) { _ in throw CocoaError(.fileWriteNoPermission) }
        let entry = try await store.save(png: #require(Frame.png(Example.image)), page: .lines(lines), region: .spread)
        let other = PageStore(directory: directory.appending(path: "Other")) { _ in Issue.record("Unexpected move") }
        await #expect(throws: CocoaError(.fileNoSuchFile)) { try await other.trash(entry) }
        let reader = Reader(defaults: defaults, store: store)
        await reader.refreshPages()
        await reader.openPage(entry)
        reader.toggleLine(2)
        await reader.trashPage(entry)
        #expect(reader.notice?.contains("废纸篓") == true && !reader.changingPage)
        #expect(reader.selectedEntry?.id == entry.id && reader.lineFocus.selectedID == 2)
        #expect(reader.entries.map(\.id) == [entry.id])
        #expect(try await store.read(entry).content.lines == lines)
    }

    @Test func pagesSortNewestFirstAndCanBeRemovedInFinder() async throws {
        let store = PageStore(directory: directory)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let png = try #require(Frame.png(Example.image))
        let last = try await store.save(png: png, page: .silent, region: .single)
        let first = try await store.save(png: png, page: .lines(lines), region: .spread,
                                         date: Date.now.addingTimeInterval(-86400))
        let reader = Reader(defaults: defaults, store: store)
        await reader.refreshPages()
        #expect(reader.entries.map(\.id) == [last.id, first.id])
        await reader.openPage(last)
        #expect(reader.silent && reader.lines.isEmpty && reader.savedRegion == .single)
        try FileManager.default.removeItem(at: directory.appending(path: first.imageID)
            .appending(path: "translations").appending(path: first.versionID + ".json"))
        await reader.openPage(first)
        #expect(reader.notice != nil && reader.selectedEntry?.id == last.id)
        #expect(reader.entries.map(\.id) == [last.id])
    }

    @Test func incompleteOrStoppedRepliesNeverCreatePages() async throws {
        let store = PageStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let translator = SampleTranslator(lines: lines, fail: true)
        let camera = SimulatedCamera()
        camera.devices = [CameraOption(id: "mock", name: "Test")]
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reader = Reader(defaults: defaults, camera: camera, store: store) { _, _ in translator }
        reader.saveSettings(TranslationSettings(provider: .agy))
        await reader.connect()
        camera.output?(Example.image, 0)
        for _ in 0..<100 where reader.frame == nil { await Task.yield() }
        reader.translate()
        reader.performTranslation()
        try await waitForReply(reader)
        #expect(reader.hasText && reader.failure != nil && reader.nextPage == nil)
        #expect(!reader.handleReadingKey(try readingKey(kVK_Space)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_N)))
        #expect(!reader.busy && reader.failure != nil)
        reader.translate()
        reader.stop()
        #expect(try await store.entries().isEmpty)
        reader.end()
    }

    @Test func sameImageSharesPictureAcrossTranslationVersions() async throws {
        let store = PageStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try #require(Frame.png(Example.image))
        let older = try await store.save(png: png, page: .lines(lines), region: .spread,
                                         date: .now.addingTimeInterval(-60))
        let newer = try await store.save(png: png, page: .silent, region: .detail)
        #expect(older.imageID == newer.imageID && older.id != newer.id)
        let shared = directory.appending(path: older.imageID)
        let files = try FileManager.default.contentsOfDirectory(
            at: shared.appending(path: "translations"), includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        #expect(try Data(contentsOf: shared.appending(path: "page.png")) == png)
        let first = try await store.read(older)
        let second = try await store.read(newer)
        #expect(first.content.lines == lines && first.content.region == .spread && first.png == png)
        #expect(second.content.silent && second.content.lines.isEmpty && second.content.region == .detail)
    }

    @Test func legacyFoldersMigrateIntoSharedVersions() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try #require(Frame.png(Example.image))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let names = ["2026-12-18 19.23.39.123 -0500_aaaa1111", "2026-12-18 19.24.40.456 -0500_bbbb2222"]
        for (index, name) in names.enumerated() {
            let folder = directory.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: folder.appending(path: "page.png"))
            let content = index == 0
                ? PageStore.Content(region: .spread, silent: false, lines: lines)
                : PageStore.Content(region: .single, silent: true, lines: [])
            try JSONEncoder().encode(content).write(to: folder.appending(path: "translation.json"))
            if index == 0 { try Data("note".utf8).write(to: folder.appending(path: "note.txt")) }
        }
        let store = PageStore(directory: directory)
        let entries = try await store.entries()
        #expect(entries.count == 2 && entries[0].imageID == entries[1].imageID)
        #expect(entries.map(\.versionID).sorted() == names.sorted())
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: names[1]).path))
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: names[0]).appending(path: "page.png").path))
        #expect(try Data(contentsOf: directory.appending(path: names[0]).appending(path: "note.txt")) == Data("note".utf8))
        let shared = directory.appending(path: entries[0].imageID)
        let versions = try FileManager.default.contentsOfDirectory(
            at: shared.appending(path: "translations"), includingPropertiesForKeys: nil)
        #expect(versions.count == 2)
        let first = try #require(entries.first { $0.versionID == names[0] })
        #expect(try await store.read(first).content.lines == lines)
    }

    @Test func retranslatingSavedPageConfirmsAndAddsVersion() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = PageStore(directory: directory)
        let png = try #require(Frame.png(Example.image))
        let original = try await store.save(png: png, page: .lines(lines), region: .detail)
        let translator = SampleTranslator(lines: [Line(1, .detail, nil, "新", "新译文")])
        var configured: [(TranslationSettings, ReadingOrder)] = []
        let reader = Reader(defaults: defaults, store: store) { settings, order in
            configured.append((settings, order))
            return translator
        }
        let settings = TranslationSettings(provider: .agy)
        reader.saveSettings(settings)
        reader.readingOrder = ReadingOrder(pages: .leftToRight, dialogue: .leftToRight)
        await reader.refreshPages()
        await reader.openPage(original)
        #expect(reader.canPerformTranslation && reader.canTranslate)
        #expect(reader.translationTitle == "重译本页" && reader.nextPage == .chooseImage)

        reader.translate()
        #expect(reader.pending != nil && !reader.busy && reader.translationTitle == "确认并送译")
        #expect(await translator.received.isEmpty)
        #expect(try await store.entries().count == 1)

        reader.performTranslation()
        try await waitForReply(reader)
        #expect(await translator.received == [png])
        #expect(await translator.regions == [.detail])
        #expect(configured.count == 1)
        #expect(configured.first?.0 == settings)
        #expect(configured.first?.1 == ReadingOrder(pages: .leftToRight, dialogue: .leftToRight))
        let created = try #require(reader.selectedEntry)
        #expect(created.id != original.id && created.imageID == original.imageID)
        let saved = try await store.entries()
        #expect(saved.count == 2 && saved.contains { $0.id == original.id })
        let old = try await store.read(original)
        let new = try await store.read(created)
        #expect(old.content.lines == lines && old.png == png)
        #expect(new.content.lines.map(\.zh) == ["新译文"] && new.content.region == .detail)
        #expect(reader.savedRegion == .detail && reader.lines.map(\.zh) == ["新译文"])
        #expect(reader.entries.map(\.id) == [created.id, original.id])

        reader.translate()
        #expect(reader.pending != nil && !reader.busy)
        #expect(await translator.received.count == 1)
        reader.cancelPreview()
        #expect(reader.pending == nil && reader.translationTitle == "重译本页")
    }

    @Test func failedSavedPageRetranslationKeepsOldVersion() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = PageStore(directory: directory)
        let png = try #require(Frame.png(Example.image))
        let original = try await store.save(png: png, page: .lines(lines), region: .spread)
        let reader = Reader(defaults: defaults, store: store) { _, _ in
            SampleTranslator(lines: lines, fail: true)
        }
        reader.saveSettings(TranslationSettings(provider: .agy))
        await reader.refreshPages()
        await reader.openPage(original)
        reader.translate()
        #expect(reader.pending != nil)
        reader.performTranslation()
        try await waitForReply(reader)
        #expect(reader.failure != nil && reader.translationTitle == "重试本页")
        #expect(reader.canPerformTranslation && reader.nextPage == nil)
        #expect(reader.entries.map(\.id) == [original.id])
        #expect(try await store.entries().map(\.id) == [original.id])
        #expect(try await store.read(original).content.lines == lines)
    }
}
