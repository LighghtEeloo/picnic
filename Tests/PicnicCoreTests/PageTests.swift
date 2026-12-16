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
    let lines: [Line]
    let fail: Bool

    init(lines: [Line], fail: Bool = false) {
        self.lines = lines
        self.fail = fail
    }

    func translate(png: Data, region: Region, onLine: @Sendable (Line) async -> Void) async throws -> Page {
        received.append(png)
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
        #expect(!reader.busy && !reader.canPerformPrimary)
    }

    @Test func localArrowsPreserveImmersionAndNeverTranslate() async throws {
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
            #expect(!reader.canPerformPrimary && reader.lineFocus.selectedID == nil)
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
        func space(repeating: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                          isARepeat: repeating, keyCode: 49))
        }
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
        reader.visibleKinds = [.dialogue]
        await reader.connect()
        camera.output?(Example.image, 0)
        for _ in 0..<100 where reader.frame == nil { await Task.yield() }
        reader.selection = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        reader.primaryAction(from: try space())
        let frozen = try #require(reader.pending)
        #expect(!reader.handleReadingKey(try readingKey(kVK_Tab)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_Escape)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_Return)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_R)))
        #expect(!reader.handleReadingKey(try readingKey(kVK_ANSI_E)))
        #expect(!reader.pageReadingCommand(from: nil))
        #expect(speech.requests.isEmpty)
        let png = try #require(Frame.png(frozen))
        #expect(reader.sheet == nil && frozen.width == 960 && !reader.framing && reader.nextPage == nil)
        #expect(reader.canPerformPrimary && !reader.canSwitch && reader.primaryTitle == "确认并送译")
        reader.primaryAction(from: try space(repeating: true))
        #expect(!reader.busy && reader.pending === frozen && reader.shot == nil)
        reader.sheet = .inspect
        #expect(!reader.canPerformPrimary)
        reader.primaryAction(from: try space())
        reader.sheet = nil
        #expect(reader.pending === frozen && !reader.busy)
        let other = Frame.rotate(Example.image, turns: 2)
        camera.output?(other, 0)
        for _ in 0..<100 where reader.frame !== other { await Task.yield() }
        #expect(reader.frame === other && reader.visible === frozen)
        #expect(try await store.entries().isEmpty)
        reader.primaryAction(from: try space())
        #expect(reader.pending == nil && reader.shot === frozen && !reader.canPerformPrimary && reader.nextPage == nil)
        reader.primaryAction(from: try space())
        try await waitForReply(reader)
        reader.primaryAction(from: try space(repeating: true))
        #expect(reader.nextPage == .reframe && reader.shot === frozen)
        #expect(reader.primaryTitle == "继续翻译下一页")
        let entry = try #require(reader.entries.first)
        #expect(await translator.received == [png])
        #expect(try Data(contentsOf: entry.folder.appending(path: "page.png")) == png)
        #expect(reader.lines.count == 4 && reader.failure == nil)

        reader.togglePageReading()
        #expect(reader.speech.target == .page(2))
        reader.primaryAction(from: try space())
        #expect(reader.framing && reader.visible === other && reader.nextPage == nil)
        #expect(await translator.received == [png])
        #expect(reader.speech.target == nil && speech.current == nil && reader.previous)
        reader.sheet = .previous
        reader.listen(to: 2)
        #expect(speech.current != nil)
        reader.sheet = nil
        #expect(speech.current == nil)
        reader.lineFocus.toggle(1)
        await reader.openPage(entry)
        #expect(!reader.canPerformPrimary && !reader.canTranslate && reader.lineFocus.selectedID == nil)
        #expect(reader.nextPage == .resumeCamera)
        reader.primaryAction(from: try space())
        #expect(!reader.busy && reader.pending == nil && reader.selectedEntry?.id == entry.id)
        reader.togglePageReading()
        #expect(speech.requests.last?.text == "うん。")
        reader.newTranslation()
        #expect(reader.framing && reader.device != nil && reader.visible === other && speech.current == nil)
        reader.translate()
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
        #expect(!reopened.canTranslate && reopened.device == nil && reopened.nextPage == .chooseImage)
        reopened.newTranslation()
        #expect(reopened.isSettingsPage && reopened.visible === Example.image && reopened.selectedEntry == nil)
        #expect(!reopened.canTranslate && reopened.entries.count == 1 && reopened.nextPage == nil)
        #expect(await translator.received.count == 1)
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
        await reader.openPhoto(image)
        #expect(reader.nextPage == nil)
        reader.translate()
        reader.primaryAction()
        try await waitForReply(reader)
        #expect(reader.silent && reader.nextPage == .chooseImage && reader.device == nil)
        await reader.openPhoto(image)
        #expect(reader.framing && reader.shot == nil && reader.nextPage == nil)
        reader.translate()
        #expect(reader.pending != nil && !reader.busy)
        #expect(await translator.received.count == 1)
    }

    @Test func pagesSortNewestFirstAndCanBeRemovedInFinder() async throws {
        let store = PageStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try #require(Frame.png(Example.image))
        let last = try await store.save(png: png, page: .silent, region: .single)
        let first = try await store.save(png: png, page: .lines(lines), region: .spread,
                                         date: Date.now.addingTimeInterval(-86400))
        let reader = Reader(store: store)
        await reader.refreshPages()
        #expect(reader.entries.map(\.id) == [last.id, first.id])
        await reader.openPage(last)
        #expect(reader.silent && reader.lines.isEmpty && reader.savedRegion == .single)
        try FileManager.default.removeItem(at: first.folder)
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
        await reader.connect()
        camera.output?(Example.image, 0)
        for _ in 0..<100 where reader.frame == nil { await Task.yield() }
        reader.translate()
        reader.primaryAction()
        try await waitForReply(reader)
        #expect(reader.hasText && reader.failure != nil && reader.nextPage == nil)
        reader.translate()
        reader.stop()
        #expect(try await store.entries().isEmpty)
        reader.end()
    }
}
