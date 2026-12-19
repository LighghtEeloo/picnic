import AVFoundation
import AppKit
import Observation
import PicnicCore

@MainActor @Observable
final class LineFocus {
    // Deselecting collapses the translation without losing the reading position.
    private enum State { case collapsed, selected, repeatPending, finished }
    private var state = State.collapsed
    private(set) var anchorID: Int?
    var selectedID: Int? { state == .collapsed ? nil : anchorID }
    var repeatPending: Bool { state == .repeatPending }
    var hasPlayed: Bool { repeatPending || state == .finished }

    func select(_ id: Int) {
        anchorID = id
        state = .selected
    }

    func toggle(_ id: Int) {
        if selectedID == id { state = .collapsed }
        else { select(id) }
    }

    func didRead(_ id: Int, repeatPending: Bool) {
        guard selectedID == id else { return }
        state = repeatPending ? .repeatPending : .finished
    }

    func resetCompletion() {
        if selectedID != nil { state = .selected }
    }

    // Keep a filtered-out sentence as a position, not an actionable selection.
    func neighbor(in ordered: [Line], kinds: Set<Line.Kind>, forward: Bool) -> Line? {
        let step = forward ? 1 : -1
        var index = ordered.firstIndex { $0.order == anchorID } ?? (forward ? -1 : ordered.count)
        index += step
        while ordered.indices.contains(index) {
            let line = ordered[index]
            if kinds.contains(line.kind) { return line }
            index += step
        }
        return nil
    }
}

@MainActor @Observable
final class Reader {
    private enum Source { case settingsPage, still, camera(CameraOption) }
    enum NextPage {
        case reframe, resumeCamera, chooseImage

        var title: String { self == .chooseImage ? "继续翻译下一页…" : "继续翻译下一页" }
    }
    enum SpaceAction: String {
        case configure = "设置翻译服务"
        case preview = "送译预览"
        case confirm = "确认送译"
        case send = "直接送译"
        case readFromStart = "从头朗读"
        case readFromFocus = "从本句连读"
        case joinReading = "接着连读"
        case repeatFocus = "再读一遍"
        case readFromNext = "从下句连读"
        case pause = "暂停朗读"
        case resume = "继续朗读"
        case nextPage = "下一页"
    }
    enum Sheet: String, Identifiable {
        case inspect, previous, settings, speech
        var id: String { rawValue }
    }

    var sheet: Sheet? { didSet { if sheet != oldValue { speech.stop() } } }
    var importing = false { didSet { if importing { speech.stop() } } }
    var notice: String?
    var showNotes = true { didSet { if !showNotes { speech.stop() } } }
    let speech: SpeechPlayer
    var speechSettings: SpeechSettings {
        didSet {
            defaults.set(try? JSONEncoder().encode(speechSettings), forKey: "speechSettings")
            if oldValue.source != speechSettings.source { speech.switchTo(speechSettings.source) }
            if oldValue.includeSounds != speechSettings.includeSounds { lineFocus.resetCompletion() }
            recheckSpeech()
        }
    }
    private(set) var immersive = false
    var visibleKinds: Set<Line.Kind> {
        didSet {
            defaults.set(visibleKinds.map(\.rawValue), forKey: "visibleKinds")
            if visibleKinds != oldValue { lineFocus.resetCompletion() }
            recheckSpeech()
        }
    }
    private(set) var devices: [CameraOption] = []
    private(set) var requestingCamera = false
    private(set) var cameraMessage: String?
    var autoPreview: Bool {
        didSet { defaults.set(autoPreview, forKey: "autoPreview") }
    }
    var selection = Frame.full { didSet { if selection != oldValue { revokeApproval() } } }
    var region = Region.spread { didSet { if region != oldValue { revokeApproval() } } }
    private var source: Source = .settingsPage
    private(set) var frame: CGImage? = Example.image
    private(set) var pending: CGImage?
    private(set) var shot: CGImage?
    private(set) var lastImage: CGImage?
    private(set) var lines: [Line] = Example.lines
    private(set) var silent = false
    private(set) var failure: String?
    private(set) var lineFocus = LineFocus()
    private(set) var busy = false
    private(set) var previous = false
    private(set) var timings = ""
    private(set) var entries: [PageStore.Entry] = []
    private(set) var selectedEntry: PageStore.Entry?
    private(set) var savedRegion: Region?
    private var pagePNG: Data?
    private var pendingPNG: Data?
    private(set) var changingPage = false
    private(set) var settings: TranslationSettings
    private(set) var translatedBy: TranslationProvider?
    var readingOrder: ReadingOrder {
        didSet {
            defaults.set(try? JSONEncoder().encode(readingOrder), forKey: "readingOrder")
            if readingOrder != oldValue { lineFocus.resetCompletion() }
            recheckSpeech()
        }
    }

    var orderedLines: [Line] { readingOrder.arrange(lines) }

    private let store: PageStore
    let catalogs: ModelCatalogStore
    private let makeTranslator: (TranslationSettings, ReadingOrder) -> any Translator
    private let camera: any CameraInput
    let cameraPreferences: CameraPreferences
    private(set) var recentCameraName: String?
    private var didStart = false
    private var connection = UUID()
    private var turns = 0
    private var confirmed = false
    private var request: Task<Void, Never>?
    private var ticket = UUID()
    let defaults: UserDefaults

    init(defaults: UserDefaults, camera: any CameraInput = Camera(),
         store: PageStore = PageStore(),
         catalogs: ModelCatalogStore = ModelCatalogStore(),
         speechEngine: any SpeechEngine = SystemSpeechEngine(),
         voicevox: VoicevoxEngine = VoicevoxEngine(),
         makeTranslator: @escaping (TranslationSettings, ReadingOrder) -> any Translator = {
             AgentTranslator(settings: $0, readingOrder: $1)
         }) {
        self.defaults = defaults
        self.camera = camera
        self.store = store
        self.catalogs = catalogs
        var preferences = defaults.data(forKey: "speechSettings")
            .flatMap { try? JSONDecoder().decode(SpeechSettings.self, from: $0) } ?? SpeechSettings()
        if preferences.source == .voicevox && !voicevox.installed {
            voicevox.refresh(requested: true)
            preferences.source = nil
        }
        speechSettings = preferences
        speech = SpeechPlayer(engine: speechEngine, voicevox: voicevox, source: preferences.source)
        self.makeTranslator = makeTranslator
        visibleKinds = Set(defaults.stringArray(forKey: "visibleKinds")?.compactMap(Line.Kind.init(rawValue:))
                           ?? Line.Kind.allCases)
        autoPreview = defaults.object(forKey: "autoPreview") as? Bool ?? true
        cameraPreferences = CameraPreferences(defaults: defaults)
        recentCameraName = cameraPreferences.name
        if let data = defaults.data(forKey: "translationSettings"),
           let decoded = try? JSONDecoder().decode(TranslationSettings.self, from: data),
           (try? decoded.arguments()) != nil {
            settings = decoded
        } else if let data = defaults.data(forKey: "agySettings"),
                  let migrated = TranslationSettings.decodeLegacyAgy(data) {
            settings = migrated
        } else {
            settings = TranslationSettings()
        }
        readingOrder = defaults.data(forKey: "readingOrder")
            .flatMap { try? JSONDecoder().decode(ReadingOrder.self, from: $0) } ?? ReadingOrder()
    }

    func saveSettings(_ value: TranslationSettings) {
        guard !busy, (try? value.arguments()) != nil else { return }
        if value != settings {
            defaults.set(try? JSONEncoder().encode(value), forKey: "translationSettings")
            settings = value
            revokeApproval()
        }
        sheet = nil
    }

    var isSettingsPage: Bool { if case .settingsPage = source { true } else { false } }
    var device: CameraOption? { if case let .camera(device) = source { device } else { nil } }
    var translationRegion: Region { savedRegion ?? region }
    var framing: Bool { !isSettingsPage && shot == nil && pending == nil && frame != nil }
    var visible: CGImage? { pending ?? shot ?? frame }
    var readingPageVisible: Bool { pending == nil && (isSettingsPage || shot != nil) }
    var canToggleImmersion: Bool { readingPageVisible && canSwitch && failure == nil }
    private var idle: Bool { !busy && !changingPage && !importing && !requestingCamera && sheet == nil && notice == nil }
    var canSwitch: Bool { idle && pending == nil }
    var canPerformTranslation: Bool { idle && !isSettingsPage && visible != nil }
    var canTranslate: Bool { canPerformTranslation && pending == nil }
    var hasText: Bool { !lines.isEmpty || silent }
    var nextPage: NextPage? {
        guard shot != nil, pending == nil, !busy, failure == nil else { return nil }
        guard device != nil else { return .chooseImage }
        return savedRegion == nil ? .reframe : .resumeCamera
    }

    private var needsCommand: Bool {
        settings.provider == .custom && settings.active.trimmedExecutablePath.isEmpty
    }

    // The footer and the keyboard use the same decision. A page never falls
    // through to translation just because a speech request has stopped.
    var spaceAction: SpaceAction? {
        guard idle else { return nil }
        if pending != nil { return .confirm }
        if framing {
            if needsCommand { return .configure }
            return confirmed ? .send : .preview
        }
        guard readingPageVisible, !previous, failure == nil else { return nil }
        if nextPage != nil && silent { return .nextPage }
        return readingSpaceAction
    }

    var translationTitle: String {
        if pending != nil { return "确认并送译" }
        if needsCommand { return "设置翻译服务…" }
        if shot == nil { return "翻译选区" }
        return failure == nil ? "重译本页" : "重试本页"
    }

    func performTranslation() {
        guard canPerformTranslation else { return }
        if pending != nil { approve() }
        else { translate() }
    }

    func toggleImmersion() {
        guard canToggleImmersion else { return }
        immersive.toggle()
    }

    func startPreviewIfNeeded() {
        guard !didStart else { return }
        didStart = true
        // Startup can reuse a grant, but only a manual connection may ask for one.
        guard camera.authorization == .authorized else { return }
        if autoPreview && isSettingsPage && canSwitch { startAuthorizedPreview(nil) }
        else { refreshCameras() }
    }

    // Refreshing the menu must never prompt for access or start a session.
    func refreshCameras() {
        devices = camera.authorization == .authorized ? camera.discover(preferredID: cameraPreferences.id) : []
    }

    func connect(_ selection: CameraOption? = nil) async {
        guard !Task.isCancelled, canSwitch else { return }
        guard let status = camera.authorization else {
            cameraMessage = "当前程序缺少相机用途说明，请打开打包好的 Picnic.app。"
            return
        }
        let prior = connection
        let allowed: Bool
        switch status {
        case .authorized: allowed = true
        case .notDetermined:
            requestingCamera = true
            allowed = await camera.requestAccess()
            requestingCamera = false
        default: allowed = false
        }
        // A late permission reply must not reopen a closed window or replace a new source.
        guard !Task.isCancelled, connection == prior, canSwitch else { return }
        guard allowed else {
            devices = []
            cameraMessage = "请在「系统设置 → 隐私与安全性 → 相机」中允许 Picnic 使用相机。"
            return
        }
        startAuthorizedPreview(selection)
    }

    private func startAuthorizedPreview(_ selection: CameraOption?) {
        devices = camera.discover(preferredID: cameraPreferences.id)
        let chosen: CameraOption?
        if let selection {
            chosen = devices.first { $0.id == selection.id }
        } else {
            chosen = cameraPreferences.preferred(in: devices)
        }
        guard let device = chosen else {
            if devices.isEmpty {
                cameraMessage = "未找到相机。请检查设备后重新连接。"
            } else if cameraPreferences.id != nil || selection != nil {
                cameraMessage = "相机离线或无法唯一识别。请重试，或从下拉菜单中切换设备。"
            } else {
                cameraMessage = "有多台可用相机，请从下拉菜单中选择一台。"
            }
            return
        }
        replaceSource(.camera(device))
        turns = cameraPreferences.turns(for: device.id)
        let key = connection
        camera.start(id: device.id, initialTurns: turns) { [weak self] image, angle in
            Task { @MainActor in
                guard let self, key == self.connection else { return }
                guard let image else { self.disconnect(); return }
                guard angle == self.turns else { return }
                if self.frame == nil {
                    self.cameraPreferences.remember(device)
                    self.recentCameraName = device.name
                }
                if let old = self.frame, old.width != image.width || old.height != image.height {
                    self.revokeApproval()
                }
                self.frame = image
            }
        }
    }

    private func disconnect() {
        if shot == nil {
            end()
        } else {
            // Keep a readable frozen page even if its camera disappears.
            releaseSource()
            source = .still
        }
        cameraMessage = "相机已断开或不可用。请重新连接，或从相机下拉菜单中切换设备。"
    }

    func openPhoto(_ url: URL) async {
        let key = connection
        let image = await Task.detached {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return Frame.load(url)
        }.value
        guard key == connection, canSwitch else { return }
        guard let image else { notice = "无法读取图片，请换一张试试。"; return }
        replaceSource(.still, frame: image)
    }

    func rotate() {
        guard framing, let image = frame else { return }
        selection = Frame.full
        confirmed = false
        turns = (turns + 1) % 4
        if let device {
            cameraPreferences.save(turns: turns, for: device.id)
            frame = nil
            camera.rotate(turns)
        } else {
            let key = connection
            frame = nil
            Task {
                let rotated = await Task.detached { Frame.rotate(image, turns: 1) }.value
                if key == connection { frame = rotated }
            }
        }
    }

    func reframe() {
        guard canSwitch, savedRegion == nil, frame != nil else { return }
        speech.stop()
        immersive = false
        previous = hasText
        selectedEntry = nil
        shot = nil
        pagePNG = nil
        failure = nil
        timings = ""
    }

    func translate() {
        guard canTranslate else { return }
        if settings.provider == .custom && settings.resolvedExecutable() == nil {
            sheet = .settings
            return
        }
        speech.stop()
        immersive = false
        guard let crop = shot ?? frame.flatMap({ Frame.crop($0, to: selection) }) else {
            notice = "选区太小，请重新框选。"; return
        }
        if savedRegion != nil || !confirmed {
            pending = crop
            pendingPNG = shot == nil ? nil : pagePNG
        } else {
            send(crop, png: pagePNG)
        }
    }

    func cancelPreview() {
        pending = nil
        pendingPNG = nil
    }

    private func revokeApproval() {
        confirmed = false
        pending = nil
        pendingPNG = nil
    }

    private func approve() {
        guard let pending else { return }
        confirmed = true
        let png = pendingPNG
        self.pending = nil
        pendingPNG = nil
        send(pending, png: png)
    }

    private func send(_ image: CGImage, png: Data? = nil) {
        shot = image
        pagePNG = png
        selectedEntry = nil
        previous = hasText
        failure = nil
        timings = ""
        busy = true
        ticket = UUID()
        let id = ticket, mode = translationRegion, provider = settings.provider
        translatedBy = provider
        let translator = makeTranslator(settings, readingOrder)
        let start = ContinuousClock.now
        request = Task { [weak self] in
            do {
                let data: Data
                if let png {
                    data = png
                } else {
                    guard let encoded = await Task.detached(priority: .userInitiated,
                                                            operation: { Frame.png(image) }).value
                    else { throw TranslationError.incomplete }
                    data = encoded
                }
                try Task.checkCancellation()
                guard let self, self.ticket == id else { return }
                self.pagePNG = data
                let page = try await translator.translate(png: data, region: mode) { [weak self] line in
                    await self?.append(line, id: id, start: start)
                }
                guard self.ticket == id else { return }
                if page == .silent {
                    self.lastImage = image
                    self.lines = []
                    self.previous = false
                    self.silent = true
                    self.lineFocus = LineFocus()
                }
                self.timings += "完成 " + Self.elapsed(start)
                // Persist only a complete reply, using the exact uploaded PNG, never the live frame.
                let entry = try? await self.store.save(png: data, page: page, region: mode)
                guard self.ticket == id else { return }
                if let entry {
                    self.selectedEntry = entry
                    self.entries.removeAll { $0.id == entry.id }
                    self.entries.insert(entry, at: 0)
                } else {
                    self.timings += "  ·  未能保存到本机"
                }
                self.busy = false
                self.request = nil
            } catch {
                guard let self, self.ticket == id else { return }
                self.failure = (error as? TranslationError)?.message(for: provider) ?? "请求中断。"
                self.busy = false
                self.request = nil
            }
        }
    }

    private static func elapsed(_ start: ContinuousClock.Instant) -> String {
        let duration = start.duration(to: .now).components
        return String(format: "%.1f 秒", Double(duration.seconds) + Double(duration.attoseconds) / 1e18)
    }

    private func append(_ line: Line, id: UUID, start: ContinuousClock.Instant) {
        guard id == ticket else { return }
        if line.order == 1 {
            lastImage = shot
            lineFocus = LineFocus()
            previous = false
            lines = []
            silent = false
            timings = "首句 " + Self.elapsed(start) + "  ·  "
        }
        lines.append(line)
    }

    func stop() {
        guard busy else { return }
        ticket = UUID()
        request?.cancel()
        request = nil
        busy = false
        failure = "已停止，结果未完成。"
    }

    func refreshPages() async {
        do { entries = try await store.entries() }
        catch { notice = "无法读取本地书页，请检查存储位置。" }
    }

    func openStorage() async {
        guard let folder = try? await store.folder(), NSWorkspace.shared.open(folder) else {
            notice = "无法打开书页存储位置。"
            return
        }
    }

    // The saved-page menu is newest first, independent of the book's page direction.
    func adjacentPage(older: Bool) -> PageStore.Entry? {
        guard canSwitch else { return nil }
        guard let selectedEntry else {
            return older && (isSettingsPage || (device != nil && framing)) ? entries.first : nil
        }
        guard let current = entries.firstIndex(where: { $0.id == selectedEntry.id }) else { return nil }
        let next = current + (older ? 1 : -1)
        return entries.indices.contains(next) ? entries[next] : nil
    }

    func openPage(_ entry: PageStore.Entry) async {
        guard canSwitch else { return }
        speech.stop()
        let key = connection
        changingPage = true
        defer { changingPage = false }
        let result = try? await store.read(entry)
        guard key == connection, !Task.isCancelled else { return }
        guard let stored = result else {
            notice = "书页文件已移动或损坏，无法打开。"
            await refreshPages()
            return
        }
        let keepImmersion = immersive
        if device == nil { replaceSource(.still) }
        else { clearPage() }
        immersive = keepImmersion
        selectedEntry = entry
        savedRegion = stored.content.region
        shot = stored.image
        pagePNG = stored.png
        lines = stored.content.lines
        silent = stored.content.silent
    }

    func trashPage(_ entry: PageStore.Entry) async {
        guard canSwitch, selectedEntry?.id == entry.id else { return }
        let neighbor = adjacentPage(older: true) ?? adjacentPage(older: false)
        changingPage = true
        do {
            try await store.trash(entry)
        } catch {
            await refreshPages()
            changingPage = false
            notice = "无法将本页移到废纸篓，请检查存储位置。"
            return
        }
        entries.removeAll { $0.id == entry.id }
        changingPage = false
        guard selectedEntry?.id == entry.id else { return }
        if let neighbor { await openPage(neighbor) }
        // The last page, or a neighbor moved in Finder while we were reading.
        if selectedEntry?.id == entry.id { returnToSource() }
    }

    func newTranslation() {
        guard canSwitch else { return }
        returnToSource()
    }

    private func returnToSource() {
        // Returning from a saved page can reuse an already open camera, never its consent.
        if device == nil { end() }
        else { clearPage() }
    }

    func end() {
        speech.voicevox.shutdown()
        replaceSource(.settingsPage, frame: Example.image)
        region = .spread
        lines = Example.lines
    }

    private func replaceSource(_ next: Source, frame: CGImage? = nil) {
        releaseSource()
        clearPage()
        source = next
        self.frame = frame
    }

    private func releaseSource() {
        speech.stop()
        stop()
        immersive = false
        connection = UUID()
        camera.stop()
        cameraMessage = nil
        importing = false
        sheet = nil
        revokeApproval()
        selection = Frame.full
        frame = nil
        turns = 0
    }

    private func clearPage() {
        speech.stop()
        revokeApproval()
        immersive = false
        selectedEntry = nil
        savedRegion = nil
        shot = nil
        pagePNG = nil
        pendingPNG = nil
        lastImage = nil
        lines = []
        lineFocus = LineFocus()
        silent = false
        previous = false
        failure = nil
        timings = ""
        translatedBy = nil
        showNotes = true
    }
}
