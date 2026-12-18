import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Picnic
import PicnicCore

@MainActor
@Test func outgoingAnnotationsSurviveSourceChange() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let camera = SimulatedCamera()
    let device = CameraOption(id: "mock", name: "Aurora")
    camera.devices = [device]
    let reader = Reader(defaults: defaults, camera: camera)
    let rows = Annotation.located(reader.lines)
    await reader.connect(device)
    #expect(Annotation.located(reader.lines).isEmpty)
    #expect(rows.filter(\.left).map(\.id) == [4, 5, 6])
    // Visible order numbers are identifiers, never offsets into the current array.
    let excerpt = Annotation.located(Array(Example.lines.dropFirst(3)))
    #expect(excerpt.map(\.id) == [4, 5, 6])
}

@MainActor
@Test func onlySelectedLineExpandsUntilDeselectedOrPageChanges() throws {
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let reader = Reader(defaults: defaults, speechEngine: SimulatedSpeech())
    let initial = reader.lineFocus
    #expect(initial.selectedID == nil)
    reader.toggleLine(1)
    #expect(initial.selectedID == 1)
    reader.toggleLine(2)
    #expect(initial.selectedID == 2)
    reader.toggleLine(2)
    #expect(initial.selectedID == nil && initial.anchorID == 2)
    reader.stepLine(forward: false)
    #expect(initial.selectedID == 1)
    reader.end()
    #expect(reader.isSettingsPage && reader.visible === Example.image)
    #expect(reader.lineFocus.selectedID == nil && reader.lineFocus.anchorID == nil)
    #expect(reader.lineFocus !== initial)
}

@MainActor
@Test func previewRequiresConsent() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = Reader(defaults: defaults)
    #expect(!model.canPerformTranslation && !model.canTranslate)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: url) }
    try #require(Frame.png(Example.image)).write(to: url)
    await model.openPhoto(url)
    #expect(model.framing)
    model.selection = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    #expect(model.settings.provider == .custom && model.spaceAction == .configure)
    #expect(model.translationTitle == "设置翻译服务…")
    #expect(model.handleReadingKey(try readingKey(kVK_Space)))
    #expect(model.sheet == .settings && model.pending == nil && !model.busy && model.framing)
    model.saveSettings(TranslationSettings(provider: .agy))
    model.region = .single
    model.performTranslation()
    #expect(model.pending?.width == 960)
    #expect(model.sheet == nil && model.visible === model.pending)
    #expect(!model.framing && !model.canTranslate && !model.busy)
    #expect(model.canPerformTranslation && model.translationTitle == "确认并送译")
    model.translate() // A second crop request must not bypass the confirmation action.
    #expect(!model.busy && model.shot == nil && model.pending?.width == 960)
    model.cancelPreview()
    #expect(model.translationTitle == "翻译选区" && model.framing && model.visible?.width == 1920 && model.selection.width == 0.5)
    model.translate()
    model.region = .detail
    #expect(model.pending == nil)
    model.translate()
    model.end()
    #expect(model.pending == nil && model.shot == nil && model.lastImage == nil)
    #expect(model.isSettingsPage && model.visible === Example.image && model.lines == Example.lines)
    #expect(!model.canTranslate && !model.framing && model.selection == Frame.full)
}

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["PICNIC_RENDER"] == "1"))
func exampleWindow() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let camera = SimulatedCamera()
    let directory = FileManager.default.temporaryDirectory.appending(path: suite)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = PageStore(directory: directory)
    let vox = VoicevoxEngine(server: VoicevoxServer(package: VoicevoxPackage(cache: directory)))
    let speech = SimulatedSpeech()
    let reader = Reader(defaults: defaults, camera: camera, store: store,
                        catalogs: ModelCatalogStore(cache: directory), speechEngine: speech, voicevox: vox)
    func desk(_ width: CGFloat, _ height: CGFloat) -> some View {
        Desk(reader: reader).frame(width: width, height: height)
            .environment(\.colorScheme, .light)
    }
    let host = NSHostingView(rootView: desk(1220, 760))
    host.frame = NSRect(x: 0, y: 0, width: 1220, height: 760)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/Example.png")
    try #require(rep.representation(using: .png, properties: [:])).write(to: url)

    try #require(reader.handleReadingKey(try readingKey(kVK_ANSI_E)))
    reader.stepLine(forward: true)
    reader.stepLine(forward: true)
    #expect(reader.lineFocus.selectedID == 3)
    await Task.yield()
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("ReadAloud.png"))
    reader.speech.stop()
    reader.toggleLine(1)
    await Task.yield()
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("Reveal.png"))

    defaults.set(Pronunciation.romaji.rawValue, forKey: "pronunciation")
    await Task.yield()
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("Romaji.png"))
    defaults.set(Pronunciation.off.rawValue, forKey: "pronunciation")
    await Task.yield()
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    defaults.set(Pronunciation.kana.rawValue, forKey: "pronunciation")
    #expect(reader.lineFocus.selectedID == 1)
    #expect(!reader.busy)

    for pages in ReadingOrder.Direction.allCases {
        for dialogue in ReadingOrder.Direction.allCases {
            reader.readingOrder = ReadingOrder(pages: pages, dialogue: dialogue)
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: rep)
            #expect(reader.lineFocus.selectedID == 1)
        }
    }
    reader.readingOrder = .init()
    reader.visibleKinds = [.dialogue]
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("Filter.png"))
    reader.visibleKinds = Set(Line.Kind.allCases)

    // Exercise removed SwiftUI annotations when entering and leaving camera preview.
    camera.devices = [CameraOption(id: "preview", name: "Aurora")]
    for _ in 0..<3 {
        await reader.connect()
        host.layoutSubtreeIfNeeded()
        host.cacheDisplay(in: host.bounds, to: rep)
        reader.end()
        host.layoutSubtreeIfNeeded()
        host.cacheDisplay(in: host.bounds, to: rep)
    }

    let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: local) }
    try #require(Frame.png(Example.image)).write(to: local)
    await reader.openPhoto(local)
    reader.selection = CGRect(x: 0.04, y: 0.04, width: 0.92, height: 0.92)
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("Guides.png"))
    reader.saveSettings(TranslationSettings(provider: .agy))
    reader.translate()
    #expect(reader.pending != nil && reader.sheet == nil)
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("Confirm.png"))
    reader.cancelPreview()

    await reader.connect()
    camera.output?(Example.image, 0)
    for _ in 0..<100 where reader.frame == nil { await Task.yield() }
    #expect(reader.framing && reader.sheet == nil)
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("Preview.png"))
    let entry = try await store.save(png: #require(Frame.png(Example.image)), page: .lines(Example.lines), region: .spread)
    await reader.refreshPages()
    await reader.openPage(entry)
    #expect(reader.nextPage == .resumeCamera)
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("Saved.png"))
    let down = try readingKey(kVK_DownArrow)
    let tab = try readingKey(kVK_Tab)
    #expect(reader.handleReadingKey(down))
    #expect(reader.handleReadingKey(down))
    #expect(reader.handleReadingKey(tab))
    await Task.yield()
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("Immersive.png"))
    #expect(reader.handleReadingKey(tab))
    #expect(reader.lineFocus.selectedID == 2 && !reader.immersive)
    host.rootView = desk(960, 620)
    window.setContentSize(NSSize(width: 960, height: 620))
    await Task.yield()
    host.layoutSubtreeIfNeeded()
    let compact = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: compact)
    try #require(compact.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("CompactKeys.png"))
    host.rootView = desk(1220, 760)
    window.setContentSize(NSSize(width: 1220, height: 760))
    #expect(reader.handleReadingKey(try readingKey(kVK_ANSI_N)))
    #expect(reader.framing && reader.entries.count == 1)
    reader.end()
    #expect(reader.isSettingsPage && reader.entries.count == 1 && camera.output == nil)
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("SettingsPage.png"))

    await reader.openPage(entry)
    reader.toggleLine(1)
    #expect(reader.nextPage == .chooseImage)
    await Task.yield()
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("SavedImage.png"))
    reader.toggleLine(6)
    #expect(reader.handleReadingKey(try readingKey(kVK_Space)))
    speech.finish()
    #expect(reader.spaceAction == .nextPage)
    await Task.yield()
    host.layoutSubtreeIfNeeded()
    host.cacheDisplay(in: host.bounds, to: rep)
    try #require(rep.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent("ReadToEnd.png"))
    reader.end()

    for provider in TranslationProvider.allCases {
        var previewSettings = TranslationSettings(provider: provider)
        if provider == .codex { previewSettings.codex.modelID = "gpt-5.4"; previewSettings.codex.effort = "low" }
        if provider == .claude { previewSettings.claude.modelID = "sonnet"; previewSettings.claude.effort = "low" }
        reader.saveSettings(previewSettings)
        let config = NSHostingView(rootView: AgentSettings(reader: reader).buttonStyle(ActionStyle())
            .foregroundStyle(Color.ink).background(Color.paper).environment(\.colorScheme, .light))
        config.frame.size = config.fittingSize
        window.contentView = config
        window.setContentSize(config.fittingSize)
        config.layoutSubtreeIfNeeded()
        let settings = try #require(config.bitmapImageRepForCachingDisplay(in: config.bounds))
        config.cacheDisplay(in: config.bounds, to: settings)
        let file = provider == .agy ? "Settings.png" : "Settings-\(provider.rawValue).png"
        try #require(settings.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent(file))
    }
    reader.saveSettings(TranslationSettings())

    for managing in [false, true] {
        let speech = NSHostingView(rootView: SpeechSettingsView(reader: reader, managing: managing)
            .environment(\.colorScheme, .light))
        speech.frame.size = speech.fittingSize
        window.contentView = speech
        await Task.yield()
        window.setContentSize(speech.fittingSize)
        speech.layoutSubtreeIfNeeded()
        let panel = try #require(speech.bitmapImageRepForCachingDisplay(in: speech.bounds))
        speech.cacheDisplay(in: speech.bounds, to: panel)
        let name = managing ? "VoicevoxSetup.png" : "SpeechSettings.png"
        try #require(panel.representation(using: .png, properties: [:])).write(to: url.deletingLastPathComponent().appendingPathComponent(name))
    }
}

@Test func packDenseDialogue() {
    let heights: [CGFloat] = [55,86,70,72,80]
    let height = MarginLayout.extent(heights)
    let placements = MarginLayout.origins(heights.map { (center: 25, height: $0) }, height: height)
    #expect(placements.first == 0)
    for i in 1..<heights.count {
        #expect(placements[i] >= placements[i-1] + heights[i-1] + MarginLayout.gap)
    }
    #expect(placements[4] + heights[4] <= height)
}

@MainActor
@Test func cameraAndAgentPersistence() throws {
    let name = UUID().uuidString
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    let camera = CameraOption(id: "test1", name: "Aurora")
    let other = CameraOption(id: "test2", name: "Aurora")
    let model = Reader(defaults: store)
    model.cameraPreferences.remember(camera)
    model.cameraPreferences.save(turns: 3, for: camera.id)
    model.cameraPreferences.save(turns: 1, for: other.id)
    var settings = TranslationSettings(provider: .codex)
    settings.agy.modelID = "gemini-4-hydrogen-low"
    settings.agy.flags = "--stdio"
    settings.codex.modelID = "gpt-5.4"
    settings.codex.effort = "low"
    settings.claude.modelID = "sonnet"
    model.saveSettings(settings)
    model.end()
    let reopened = Reader(defaults: store)
    #expect(reopened.settings == settings)
    #expect(reopened.settings.provider == .codex)
    #expect(reopened.settings.agy.modelID == "gemini-4-hydrogen-low" && reopened.settings.claude.modelID == "sonnet")
    #expect(reopened.isSettingsPage && reopened.device == nil)
    #expect(reopened.recentCameraName == camera.name)
    let prefs = reopened.cameraPreferences
    #expect(prefs.turns(for: camera.id) == 3)
    #expect(prefs.turns(for: other.id) == 1)
    #expect(prefs.turns(for: "unknown") == 0)
    #expect(prefs.match(in: [camera])?.id == camera.id)
    #expect(prefs.match(in: [other]) == nil)
    #expect(prefs.match(in: [camera, other]) == nil)
}
