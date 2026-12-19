import Foundation
import Testing
@testable import PicnicCore
@testable import Picnic
import ImageIO

private let first = #"{"order":1,"side":"右页","panel":"右上","kind":"对白","ja":"海だ","zh":"是海","unclear":false}"#
private let second = #"{"order":2,"side":"左页","kind":"音效","ja":"□","zh":"□","unclear":true}"#

@Test func splitRecords() throws {
    var parser = LineDecoder(region: .spread)
    var lines: [Line] = []
    for char in first { try parser.append(String(char)) { lines.append($0) } }
    #expect(lines.isEmpty)
    try parser.append("\r\n\n" + second) { lines.append($0) }
    #expect(lines.count == 1)
    let page = try parser.finish { lines.append($0) }
    #expect(page == .lines(lines))
    #expect(lines.last?.unclear == true)
    #expect(lines.last?.kind == .sound)
}

@Test func fencedRecordsAndRejections() throws {
    var fenced = LineDecoder(region: .spread)
    var lines: [Line] = []
    try fenced.append("```json\n" + first + "\n" + second + "\n```\n") { lines.append($0) }
    #expect(try fenced.finish { lines.append($0) } == .lines(lines))
    #expect(lines.count == 2)

    var fencedSilent = LineDecoder(region: .spread)
    try fencedSilent.append("```\n" + #"{"silent":true}"# + "\n```") { _ in Issue.record("Unexpected line") }
    #expect(try fencedSilent.finish { _ in } == .silent)

    var emptyFence = LineDecoder(region: .spread)
    try emptyFence.append("```jsonl\n```") { _ in }
    #expect(throws: TranslationError.incomplete) { try emptyFence.finish { _ in } }

    for bad in [
        "```json\n" + first + "\n```\n" + second,
        first + "\n```json\n" + second,
        "```python\n" + first + "\n```"
    ] {
        var parser = LineDecoder(region: .spread)
        #expect(throws: TranslationError.invalidLine) {
            try parser.append(bad) { _ in }
            _ = try parser.finish { _ in }
        }
    }
}

@Test func silentRequiresExplicitRecord() throws {
    var parser = LineDecoder(region: .spread)
    #expect(throws: TranslationError.incomplete) { try parser.finish { _ in } }
    try parser.append(#"{"silent":true}"# + "\n") { _ in Issue.record("Unexpected line") }
    #expect(try parser.finish { _ in } == .silent)
    #expect(throws: TranslationError.invalidLine) { try parser.append(first + "\n") { _ in } }
}

@Test(arguments: [first + "\n" + first, second, first + "\n{", "null", first + "\n" + #"{"silent":true}"#])
func malformed(_ text: String) {
    var parser = LineDecoder(region: .spread)
    #expect(throws: TranslationError.invalidLine) {
        try parser.append(text) { _ in }
        _ = try parser.finish { _ in }
    }
}

@Test func selectionAndRotation() throws {
    let bitmap = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    bitmap.setFillColor(gray: 0, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
    bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 10, width: 20, height: 10))
    let upright = Frame.rotate(try #require(bitmap.makeImage()), turns: 1)
    #expect(upright.width == 20 && upright.height == 40)
    let crop = try #require(Frame.crop(upright, to: CGRect(x: 0.49, y: 0, width: 0.51, height: 0.51)))
    let png = try #require(Frame.png(crop))
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let actual = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(actual.width == 10 && actual.height == 20)
    let pixels = try #require(CGContext(data: nil, width: 10, height: 20, bitsPerComponent: 8, bytesPerRow: 10,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    pixels.draw(actual, in: CGRect(x: 0, y: 0, width: 10, height: 20))
    let memory = try #require(pixels.data)
    #expect(UnsafeRawBufferPointer(start: memory, count: 200).allSatisfy { $0 > 250 })
    #expect(Frame.crop(upright, to: .zero) == nil)
}

private let initialize = """
read -r hello
printf '%s\\n' '{"id":1,"result":{"protocolVersion":1,"agentCapabilities":{"promptCapabilities":{"image":true}}}}'
read -r session
printf '%s\\n' '{"id":2,"result":{"sessionId":"ok","models":{"availableModels":[{"modelId":"gemini-4-neon-low"}]},"configOptions":[{"id":"model","currentValue":"gemini-4-neon","options":[{"value":"gemini-4-neon"},{"value":"gemini-4-hydrogen"}]},{"id":"thought_level","currentValue":"low","options":[{"value":"low"},{"value":"medium"}]}]}}'
read -r prompt
"""
private let update = """
printf '%s\\n' '{"method":"session/update","params":{"sessionId":"stale","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"garbage"}}}}'
printf '%s\\n' '{"method":"session/update","params":{"sessionId":"ok","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":\(String(decoding: try! JSONEncoder().encode(first + "\n"), as: UTF8.self))}}}}'
"""

private func withMockScript<T>(_ body: String, run: (URL) async throws -> T) async throws -> T {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return try await run(url)
}

private func mock(_ body: String, settings: TranslationSettings = .init(provider: .agy), timeout: Duration = .seconds(3),
                  onLine: @Sendable (Line) async -> Void = { _ in }) async throws -> Page {
    try await withMockScript(body) { url in
        try await AgentTranslator(executable: url, timeout: timeout, settings: settings)
            .translate(png: Data([1, 2, 3]), region: .spread, onLine: onLine)
    }
}

private func mockModels(_ body: String, settings: TranslationSettings = .init(provider: .agy),
                        timeout: Duration = .seconds(3)) async throws -> [ModelOption] {
    try await withMockScript(body) { url in
        try await AgentTranslator(executable: url, timeout: timeout, settings: settings).availableModels()
    }
}

@Test func customCommandDefaultsAndPersistence() async throws {
    var settings = TranslationSettings()
    #expect(TranslationProvider.allCases == [.custom, .agy, .codex, .claude])
    #expect(settings.provider == .custom && settings.label == "自定义命令")
    #expect(settings.resolvedExecutable() == nil && settings.targetSummary.contains("未配置"))
    #expect(!settings.provider.supportsModelCatalog && settings.provider.choices(from: []).isEmpty)
    #expect(TranslationProvider.allCases.allSatisfy { !$0.modelPlaceholder.contains("例如") })
    await #expect(throws: TranslationError.launch) {
        try await AgentTranslator().translate(png: Data(), region: .single) { _ in }
    }
    await #expect(throws: TranslationError.incompatible) { try await AgentTranslator().availableModels() }
    let old = Data(#"{"provider":"codex","codex":{"modelID":"saved"}}"#.utf8)
    settings = try JSONDecoder().decode(TranslationSettings.self, from: old)
    #expect(settings.provider == .codex && settings.custom == ProviderConfig())
    settings.provider = .custom
    settings.custom = ProviderConfig(flags: "--mode test", executablePath: "~/My Tools/translate")
    #expect(try settings.arguments() == ["--mode", "test"])
    #expect(settings.targetSummary.contains("~/My Tools/translate"))
    let saved = try JSONEncoder().encode(settings)
    #expect(try JSONDecoder().decode(TranslationSettings.self, from: saved) == settings)
    for bad in [ProviderConfig(executablePath: "relative"), ProviderConfig(executablePath: "/tmp/../tool"),
                ProviderConfig(flags: "one\ntwo"), ProviderConfig(flags: "a\0b"), ProviderConfig(modelID: "hidden")] {
        settings.custom = bad
        #expect(throws: TranslationError.parameters) { try settings.arguments() }
    }
    settings.resetActive()
    #expect(settings.resolvedExecutable() == nil && settings.codex.modelID == "saved")
}

@Test func customCommandStreamsPage() async throws {
    let script = """
    IFS= read -r request || exit 1
    if read -r extra; then exit 2; fi
    case "$request" in *'"pngBase64":"AQID"'*) ;; *) exit 3 ;; esac
    case "$request" in *'"prompt":"'*'跨页'*) ;; *) exit 4 ;; esac
    [ "$#" = 2 ] && [ "$1" = --mode ] && [ "$2" = '$HOME' ] || exit 5
    printf '%s\\n%s' '\(first)' '\(second)'
    """
    try await withMockScript(script) { url in
        let settings = TranslationSettings(custom: ProviderConfig(flags: "--mode $HOME", executablePath: url.path))
        let page = try await AgentTranslator(settings: settings).translate(png: Data([1, 2, 3]), region: .spread) { _ in }
        #expect(page == .lines([Line(1, .right, "右上", "海だ", "是海"),
                                Line(2, .left, nil, "□", "□", kind: .sound, unclear: true)]))
    }
    let silent = "read -r request\necho '{\"silent\":true}'"
    #expect(try await mock(silent, settings: .init()) == .silent)
    await #expect(throws: TranslationError.agent) { try await mock(silent + "\nexit 1", settings: .init()) }
    await #expect(throws: TranslationError.invalidLine) {
        try await mock("read -r request\necho '\(second)'", settings: .init())
    }
    await #expect(throws: TranslationError.incomplete) { try await mock("read -r request", settings: .init()) }
    await #expect(throws: TranslationError.timeout) {
        try await mock(silent + "\nexec 1>&-\nexec sleep 2", settings: .init(), timeout: .milliseconds(200))
    }
    let task = Task {
        try await mock("read -r request\necho '\(first)'\nexec sleep 2", settings: .init()) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func agentStream() async throws {
    let page = try await mock(initialize + "\n" + update + "\necho '{\"id\":5,\"result\":{\"stopReason\":\"end_turn\"}}'")
    #expect(page == .lines([Line(1, .right, "右上", "海だ", "是海")]))
}

@Test func errorsAndPermissions() async {
    for (reply, error) in [
        (#"{"id":5,"error":{"message":"quota exceeded"}}"#, TranslationError.quota),
        (#"{"id":5,"error":{"message":"authentication required"}}"#, .auth),
        (#"{"id":41,"method":"session/request_permission"}"#, .tool),
        (#"{"id":42,"method":"fs/read_text_file"}"#, .tool),
        (#"{"id":5,"result":{"stopReason":"max_tokens"}}"#, .incomplete)
    ] {
        await #expect(throws: error) { try await mock(initialize + "\necho '" + reply + "'\nread -r response") }
    }
    await #expect(throws: TranslationError.incompatible) {
        try await mock("read -r hello\necho '{\"id\":1,\"result\":{}}'")
    }
    await #expect(throws: TranslationError.timeout) {
        try await mock(initialize + "\nread -r cancel", timeout: .milliseconds(150))
    }
}

@Test func cancellation() async {
    let task = Task {
        try await mock(initialize + "\n" + update + "\nread -r cancel") { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PICNIC_TEST_SAMPLE"] == "1"))
func liveSample() async throws {
    let png = try #require(await Frame.png(Example.image))
    var settings = TranslationSettings(provider: .agy)
    if let raw = ProcessInfo.processInfo.environment["PICNIC_TEST_PROVIDER"],
       let provider = TranslationProvider(rawValue: raw) {
        settings.provider = provider
    }
    let start = ContinuousClock.now
    let page = try await AgentTranslator(settings: settings).translate(png: png, region: .spread) { line in
        print("sample #\(line.order) \(line.side.rawValue) \(start.duration(to: .now))")
    }
    print("sample end \(start.duration(to: .now))")
    guard case .lines(let lines) = page else { Issue.record("Expected dialogue"); return }
    let reference = await Example.lines
    #expect(lines.map(\.side) == reference.map(\.side))
    print("matching Japanese: \(zip(lines,reference).filter { $0.ja == $1.ja }.count)/6")
    print("located: \(lines.filter { $0.box != nil }.count), kana: \(lines.filter { !$0.kana.isEmpty }.count), romaji: \(lines.filter { !$0.romaji.isEmpty }.count)")
    let hits = zip(lines, reference).filter { line, expected in
        guard let actual = line.box, let truth = expected.box else { return false }
        return truth.contains(CGPoint(x: actual.midX, y: actual.midY))
    }
    print("predicted center inside reference: \(hits.count)/6")
    #expect(lines.allSatisfy { $0.box != nil && !$0.romaji.isEmpty })
    #expect(zip(lines, reference).allSatisfy { $0.kana.isEmpty == $1.kana.isEmpty })
}

@Test func textRegionsAndReadings() throws {
    let extra = #","box_2d":[100,500,600,900],"kana":[["海","うみ"]],"romaji":[["海","umi"],["だ","da"]]}"#
    let line = try JSONDecoder().decode(Line.self, from: Data((first.dropLast() + extra).utf8))
    #expect(line.box == CGRect(x: 0.5, y: 0.1, width: 0.4, height: 0.5))
    #expect(Pronunciation.kana.spans(for: line).map(\.reading) == ["うみ"])
    #expect(Pronunciation.romaji.spans(for: line).map(\.reading) == ["umi", "da"])
    #expect(Pronunciation.off.spans(for: line).isEmpty)
    for bad in ["null", "[-1,0,4,5]", "[1,1,1001,1]", "[2,3,1,4]", "[99]", "{}"] {
        let text = first.dropLast() + ",\"box_2d\":" + bad + "}"
        let parsed = try JSONDecoder().decode(Line.self, from: Data(text.utf8))
        #expect(parsed.box == nil)
        #expect(parsed.ja == "海だ")
    }
}

@Test func commandLineValidationAcrossProviders() throws {
    // Antigravity (agy)
    var settings = TranslationSettings(provider: .agy)
    // No provider starts from a built-in model: an empty ID leaves model and level to the CLI.
    #expect(settings.provider == .agy && TranslationProvider.allCases.allSatisfy { settings[$0] == ProviderConfig() })
    #expect(try settings.arguments(for: .agy).first == "acp")
    for (id, effort) in [("bad;id", ""), ("", "low")] {
        settings.agy.modelID = id
        settings.agy.effort = effort
        #expect(throws: TranslationError.parameters) { try settings.arguments(for: .agy) }
    }
    settings.agy = ProviderConfig()
    settings.agy.flags = "--stdio --agent=reader-1 --process-per-session"
    let agyArgs = try settings.arguments()
    #expect(agyArgs.suffix(4) == ["--stdio", "--agent", "reader-1", "--process-per-session"])
    #expect(agyArgs.contains("--sandbox") && agyArgs.contains("--include-default-customizations=false"))
    for flags in ["--sandbox=false", "--log-file test", "--add-dir .", "--agent", "--agent bad;cmd",
                  "--model carbon", "--dangerously-skip-permissions", "--stdio --stdio", "--agent --agent"] {
        settings.agy.flags = flags
        #expect(throws: TranslationError.parameters) { try settings.arguments(for: .agy) }
    }
    settings.agy.flags = ""
    settings.agy.effort = "high"
    #expect(throws: TranslationError.parameters) { try settings.arguments(for: .agy) }

    // Codex
    settings.provider = .codex
    #expect(try settings.arguments() == ["app-server", "--listen", "stdio://", "-c", "analytics.enabled=false"])
    settings.codex.modelID = "gpt-5.4"
    settings.codex.effort = "xhigh"
    settings.codex.flags = "--enable fast_mode --disable web_search --strict-config"
    #expect(try settings.arguments() == [
        "app-server", "--listen", "stdio://", "-c", "analytics.enabled=false",
        "--enable", "fast_mode", "--disable", "web_search", "--strict-config"
    ])
    settings.codex.effort = "future-v2"
    _ = try settings.arguments()
    for bad in ["--help", "a b", "x\ny", "a;echo"] {
        settings.codex.effort = bad
        #expect(throws: TranslationError.parameters) { try settings.arguments() }
        settings.claude.effort = bad
        #expect(throws: TranslationError.parameters) { try settings.arguments(for: .claude) }
    }
    settings.claude.effort = ""
    settings.codex.effort = "low"
    for bad in ["--model gpt-5.4", "-c sandbox=danger", "--dangerously-bypass-approvals-and-sandbox",
                "--strict-config --strict-config", "--enable a --enable a", "--enable bad;sh"] {
        settings.codex.flags = bad
        #expect(throws: TranslationError.parameters) { try settings.arguments() }
    }

    // Claude Code
    settings.provider = .claude
    let claudeDefault = try settings.arguments()
    #expect(claudeDefault.contains("--tools") && claudeDefault.contains("") && claudeDefault.contains("--strict-mcp-config"))
    #expect(!claudeDefault.contains("--model") && !claudeDefault.contains("--effort"))
    settings.claude.modelID = "sonnet"
    settings.claude.effort = "max"
    settings.claude.flags = "--safe-mode --max-budget-usd 0.50"
    let claudeConfigured = try settings.arguments()
    #expect(claudeConfigured.suffix(7) == ["--model", "sonnet", "--effort", "max", "--safe-mode", "--max-budget-usd", "0.50"])
    for bad in ["--model opus", "--effort low", "--tools Bash", "--mcp-config a.json", "--bare",
                "--dangerously-skip-permissions", "--max-budget-usd 0", "--max-budget-usd -1",
                "--max-budget-usd abc", "--safe-mode --safe-mode"] {
        settings.claude.flags = bad
        #expect(throws: TranslationError.parameters) { try settings.arguments() }
    }

    // Custom executable path validation
    settings.claude.flags = ""
    for valid in ["", "/opt/homebrew/bin/claude", "~/bin/my claude"] {
        settings.claude.executablePath = valid
        _ = try settings.arguments()
    }
    for invalid in ["claude", "./claude", "/opt/../bin/claude", "~/../claude", "/bin/claude\n"] {
        settings.claude.executablePath = invalid
        #expect(throws: TranslationError.parameters) { try settings.arguments() }
    }
}

@Test func modelPickerUsesOnlyReportedEfforts() {
    for provider in [TranslationProvider.agy, .codex, .claude] {
        let catalog = provider.choices(from: [])
        #expect(catalog.map(\.id) == [""])
        #expect(catalog[0].efforts.isEmpty)
    }
    let catalog = TranslationProvider.codex.choices(from: [
        ModelOption(id: "first", displayName: "First", supportedEfforts: ["minimal", "NEW", "", "minimal"]),
        ModelOption(id: "second", displayName: "", supportedEfforts: []),
        ModelOption(id: "third", supportedEfforts: ["NEW"])
    ])
    #expect(catalog.map(\.label) == ["账号默认", "First", "second", "third"])
    #expect(catalog.map(\.efforts) == [[], ["minimal", "NEW"], [], ["NEW"]])
    var settings = TranslationSettings(provider: .codex)
    settings.pick(catalog[1], keeping: "NEW")
    #expect(settings.issue(in: catalog) == nil)
    settings.pick(catalog[3], keeping: settings.codex.effort)
    #expect(settings.codex.effort == "NEW")
    settings.pick(catalog[0], keeping: settings.codex.effort)
    #expect(settings.codex.modelID.isEmpty && settings.codex.effort.isEmpty)
    settings.pick(catalog[2], keeping: "NEW")
    #expect(settings.codex.effort.isEmpty)
    settings.codex.effort = "NEW"
    #expect(settings.issue(in: catalog) == .unsupportedEffort)
    settings.codex.modelID = "missing"
    #expect(settings.issue(in: catalog) == .unavailable)
    settings.provider = .claude
    settings.claude = ProviderConfig(modelID: "custom", effort: "manual")
    settings.pick(TranslationProvider.claude.choices(from: [])[0], keeping: "manual")
    #expect(settings.claude == ProviderConfig())
}

@Test func modelLabelsPreserveIdentifiers() {
    for family in ["gemini-4-neon", "gemini-helium", "Vendor-v2-MiXeD"] {
        let choices = TranslationProvider.agy.choices(from: [
            ModelOption(id: family + "-new-level", agyFamily: family),
            ModelOption(id: family + "-low", agyFamily: family),
            ModelOption(id: "plain-high")
        ])
        #expect(choices.map(\.label) == ["账号默认", family, "plain-high"])
        #expect(choices.map(\.efforts) == [[], ["new-level", "low"], []])
        var settings = TranslationSettings(provider: .agy)
        settings.pick(choices[1], keeping: "unknown")
        #expect(settings.issue(in: choices) == .missingEffort)
        settings.pick(choices[1], keeping: "new-level")
        #expect(settings.agy.modelID == family + "-new-level")
        #expect(settings.label == "agy · " + family + "-new-level")
        #expect(settings.choice(in: choices) == choices[1])
        #expect(settings.effort(for: settings.choice(in: choices)) == "new-level")
        #expect(settings.issue(in: choices) == nil)
        settings.pick(choices[2], keeping: "low")
        #expect(settings.agy.modelID == "plain-high" && settings.issue(in: choices) == nil)
        settings.pick(choices[0])
        #expect(settings.agy.modelID.isEmpty && settings.issue(in: choices) == nil)
    }
}

@Test func savedCatalogRoundTripAndFallback() throws {
    let cache = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cache) }
    let store = ModelCatalogStore(cache: cache)
    #expect(store.directory == cache.appending(path: "Picnic/Models", directoryHint: .isDirectory))
    #expect(store.load(.codex) == nil)

    let config = ProviderConfig(flags: "--strict-config", executablePath: "~/bin/codex")
    let models = [ModelOption(id: "gpt-5.4", displayName: "GPT-5.4", supportedEfforts: ["low"]),
                  ModelOption(id: "gpt-5.4-mini", supportsImage: false)]
    let readAt = Date(timeIntervalSince1970: 1_800_000_000)
    try store.save(models, from: config.catalogSource, for: .codex, at: readAt)
    let saved = try #require(store.load(.codex))
    #expect(saved.models == models && saved.readAt == readAt && saved.source == config.catalogSource)
    // Each provider keeps its own file, and the source tells whether the list applies to edited settings.
    #expect(store.load(.agy) == nil)
    var edited = config
    edited.flags = ""
    #expect(saved.source != edited.catalogSource)

    // A later read replaces the list.
    try store.save([models[1]], from: config.catalogSource, for: .codex, at: readAt)
    #expect(store.load(.codex)?.models == [models[1]])

    // Empty, corrupt or foreign files fall back to no list instead of failing.
    try store.save([], from: config.catalogSource, for: .agy)
    #expect(store.load(.agy) == nil)
    try Data("not json".utf8).write(to: store.directory.appending(path: "codex.json"))
    #expect(store.load(.codex) == nil)
    try Data(#"{"models":[{"id":"sonnet"}]}"#.utf8).write(to: store.directory.appending(path: "claude.json"))
    #expect(store.load(.claude) == nil)
}

@Test func executableDiscoveryAndEnvironment() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let home = root.appendingPathComponent("home")
    let localBin = home.appendingPathComponent(".local/bin")
    let nvmOld = home.appendingPathComponent(".nvm/versions/node/v20.11.0/bin")
    let nvmNew = home.appendingPathComponent(".nvm/versions/node/v22.14.0/bin")
    let customDir = root.appendingPathComponent("custom")
    for dir in [localBin, nvmOld, nvmNew, customDir] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    // Directory with the same name as the binary must be ignored.
    try FileManager.default.createDirectory(at: localBin.appendingPathComponent("picnic-mock-cli"), withIntermediateDirectories: true)
    // Non-executable file must be ignored.
    let nonExec = localBin.appendingPathComponent("picnic-nonexec-cli")
    try Data("#!/bin/sh\n".utf8).write(to: nonExec)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: nonExec.path)

    for file in [nvmOld.appendingPathComponent("picnic-mock-cli"), nvmNew.appendingPathComponent("picnic-mock-cli"),
                 customDir.appendingPathComponent("claude")] {
        try Data("#!/bin/sh\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }

    let foundNodeCLI = CLIExecutable.resolve(command: "picnic-mock-cli", customPath: "", home: home.path)
    #expect(foundNodeCLI?.path == nvmNew.appendingPathComponent("picnic-mock-cli").path)

    let foundCustom = CLIExecutable.resolve(command: "claude",
                                            customPath: customDir.appendingPathComponent("claude").path,
                                            home: home.path)
    #expect(foundCustom?.path == customDir.appendingPathComponent("claude").path)
    #expect(CLIExecutable.resolve(command: "claude", customPath: "relative/claude", home: home.path) == nil)
    #expect(CLIExecutable.resolve(command: "picnic-nonexec-cli", customPath: "", home: home.path,
                                  searchDirectories: [localBin.path]) == nil)

    let env = CLIExecutable.childEnvironment(for: nvmNew.appendingPathComponent("picnic-mock-cli"),
                                             base: ["PATH": "/usr/bin:/bin"])
    let entries = try #require(env["PATH"]).split(separator: ":").map(String.init)
    #expect(entries.first == nvmNew.path)
    #expect(entries.contains("/opt/homebrew/bin") && entries.contains("/usr/local/bin"))
    #expect(Set(entries).count == entries.count)
}

@Test func modelHandshake() async throws {
    let prefix = initialize.replacingOccurrences(of: "gemini-4-neon-low", with: "gemini-4-hydrogen-medium")
    // Expect the family first, followed by the effort, and only then an image.
    let config = #"""
    case "$prompt" in *gemini-4-hydrogen*) ;; *) exit 4;; esac
    echo '{"id":3,"result":{"configOptions":[{"id":"model","currentValue":"gemini-4-hydrogen"},{"id":"thought_level","currentValue":"high","options":[{"value":"high"},{"value":"medium"}]}]}}'
    read -r level
    case "$level" in *medium*) ;; *) exit 5;; esac
    echo '{"id":4,"result":{"configOptions":[{"id":"model","currentValue":"gemini-4-hydrogen"},{"id":"thought_level","currentValue":"medium"}]}}'
    read -r photo
    case "$photo" in *image*) ;; *) exit 6;; esac
    """#
    var settings = TranslationSettings(provider: .agy)
    settings.agy.modelID = "gemini-4-hydrogen-medium"
    let reply = "\n" + update + "\necho '{\"id\":5,\"result\":{\"stopReason\":\"end_turn\"}}'"
    let page = try await mock(prefix + "\n" + config + reply, settings: settings)
    #expect(page == .lines([Line(1, .right, "右上", "海だ", "是海")]))
    // Only the new family reports medium. The catalog keeps its full ID until the switch.
    let late = prefix.replacingOccurrences(of: #""value":"medium""#, with: #""value":"other""#)
    #expect(try await mock(late + "\n" + config + reply, settings: settings) == page)
    await #expect(throws: TranslationError.model) { try await mock(initialize, settings: settings) }

    // An empty model ID keeps the session's own model and level: the image follows without set_config_option.
    let other = initialize.replacingOccurrences(of: "gemini-4-neon-low", with: "carbon")
    let direct = "\ncase \"$prompt\" in *session/prompt*) ;; *) exit 6;; esac"
        + "\ncase \"$prompt\" in *image*) ;; *) exit 7;; esac" + reply
    #expect(try await mock(other + direct) == .lines([Line(1, .right, "右上", "海だ", "是海")]))
    settings.agy.modelID = "gemini-4-neon-low"
    await #expect(throws: TranslationError.model) { try await mock(other + direct, settings: settings) }
    settings.agy.modelID = "gemini-4-hydrogen-medium"
    let wrong = config.replacingOccurrences(of: #""currentValue":"medium""#, with: #""currentValue":"high""#)
    await #expect(throws: TranslationError.model) { try await mock(prefix + "\n" + wrong + reply, settings: settings) }
    let removed = config.replacingOccurrences(of: #""value":"medium""#, with: #""value":"other""#)
    await #expect(throws: TranslationError.model) { try await mock(prefix + "\n" + removed + reply, settings: settings) }
    let absent = config.replacingOccurrences(of: #""options":[{"value":"high"},{"value":"medium"}]"#,
                                              with: #""options":[]"#)
    await #expect(throws: TranslationError.model) { try await mock(prefix + "\n" + absent + reply, settings: settings) }
}

@Test func agyRequiresEvidenceForBothFamilyAndEffort() async throws {
    let base = initialize.replacingOccurrences(of: "gemini-4-neon-low", with: "gemini-4-neon-future-v2")
    let opaque = try await mockModels(base)
    #expect(opaque.first?.agyFamily == nil)
    let reported = base.replacingOccurrences(of: #""value":"medium""#, with: #""value":"future-v2""#)
    let catalog = try await mockModels(reported)
    let choices = TranslationProvider.agy.choices(from: catalog)
    #expect(choices.map(\.id) == ["", "gemini-4-neon"])
    #expect(choices[1].efforts == ["future-v2"])
    let literal = reported.replacingOccurrences(of: #""value":"gemini-4-hydrogen""#,
                                                with: #""value":"gemini-4-neon-future-v2""#)
    let exact = try await mockModels(literal)
    #expect(exact.first?.agyFamily == nil)
}

@Test func agyCatalogStrictFramingAndProviderFallback() async throws {
    let models = try await mockModels(initialize)
    #expect(models.map(\.id) == ["gemini-4-neon-low"])
    #expect(models.first?.agyFamily == "gemini-4-neon")
    let opaque = initialize.replacingOccurrences(of: "gemini-4-neon-low", with: "plain-low")
    let ungrouped = try await mockModels(opaque)
    #expect(ungrouped.first?.agyFamily == nil)
    #expect(TranslationProvider.agy.choices(from: ungrouped).map(\.id) == ["", "plain-low"])

    // Non-JSON startup output on stdout is rejected immediately.
    await #expect(throws: TranslationError.protocolError) {
        try await mock("printf '%s\\n' 'non-json banner'\n" + initialize)
    }

    // Persisted settings referencing an unknown/removed provider fall back to custom without losing other configs.
    let removedProvider = Data(#"{"provider":"gemini","codex":{"modelID":"gpt-5.4","effort":"low"}}"#.utf8)
    let decoded = try JSONDecoder().decode(TranslationSettings.self, from: removedProvider)
    #expect(decoded.provider == .custom)
    #expect(decoded.codex.modelID == "gpt-5.4" && decoded.codex.effort == "low")

    // Malformed non-string provider values still fail decoding.
    let malformedProvider = Data(#"{"provider":123}"#.utf8)
    #expect(throws: DecodingError.self) {
        _ = try JSONDecoder().decode(TranslationSettings.self, from: malformedProvider)
    }
}

@Test func codexAppServerStreamCatalogAndGuardrails() async throws {
    let encodedLine = String(decoding: try JSONEncoder().encode(first + "\n"), as: UTF8.self)
    let codexScript = """
    read -r initReq
    printf '%s\\n' '{"id":1,"result":{"userAgent":"picnic/test"}}'
    read -r initializedNotif
    read -r nextReq
    case "$nextReq" in
      *"model/list"*)
        printf '%s\\n' '{"id":2,"result":{"data":[{"id":"gpt-5.4","model":"gpt-5.4","displayName":"GPT-5.4","hidden":false,"isDefault":true,"inputModalities":["text","image"],"defaultReasoningEffort":"medium","supportedReasoningEfforts":[{"reasoningEffort":"low","description":"Low"},{"reasoningEffort":"medium","description":"Med"},{"reasoningEffort":"high","description":"High"}]},{"id":"text-only","model":"text-only","displayName":"Text Only","hidden":false,"isDefault":false,"inputModalities":["text"],"defaultReasoningEffort":"low","supportedReasoningEfforts":[{"reasoningEffort":"low","description":"Low"}]},{"id":"hidden-1","model":"hidden-1","displayName":"Hidden","hidden":true,"isDefault":false,"inputModalities":["text","image"],"defaultReasoningEffort":"low","supportedReasoningEfforts":[]}],"nextCursor":null}}'
        read -r threadReq || exit 0
        ;;
      *)
        threadReq="$nextReq"
        ;;
    esac
    id_thread=$(printf '%s' "$threadReq" | sed -E 's/.*"id":([0-9]+).*/\\1/')
    printf '{"id":%s,"result":{"thread":{"id":"thr_1"},"model":"gpt-5.4","modelProvider":"openai","cwd":"/tmp","approvalPolicy":"untrusted","approvalsReviewer":"user","sandbox":{"type":"readOnly"}}}\\n' "$id_thread"
    read -r turnReq
    case "$turnReq" in *'"localImage"'*) ;; *) exit 7;; esac
    case "$turnReq" in *page.png*) ;; *) exit 7;; esac
    id_turn=$(printf '%s' "$turnReq" | sed -E 's/.*"id":([0-9]+).*/\\1/')
    printf '{"id":%s,"result":{"turn":{"id":"turn_1","items":[],"status":"inProgress"}}}\\n' "$id_turn"
    printf '%s\\n' '{"method":"item/agentMessage/delta","params":{"threadId":"thr_1","turnId":"turn_1","itemId":"msg_1","delta":\(encodedLine)}}'
    printf '%s\\n' '{"method":"item/completed","params":{"threadId":"thr_1","turnId":"turn_1","item":{"id":"msg_1","type":"agentMessage","text":\(encodedLine)}}}'
    printf '%s\\n' '{"method":"turn/completed","params":{"threadId":"thr_1","turn":{"id":"turn_1","items":[],"status":"completed"}}}'
    """
    var settings = TranslationSettings(provider: .codex)

    // Catalog filters out hidden and text-only models.
    let catalog = try await mockModels(codexScript, settings: settings)
    #expect(catalog.map(\.id) == ["gpt-5.4"])
    #expect(catalog.first?.supportedEfforts == ["low", "medium", "high"])

    // Default empty model streams without duplicate lines on item/completed.
    let defaultPage = try await mock(codexScript, settings: settings)
    #expect(defaultPage == .lines([Line(1, .right, "右上", "海だ", "是海")]))

    // Explicit model + supported effort succeeds.
    settings.codex.modelID = "gpt-5.4"
    settings.codex.effort = "low"
    let explicitPage = try await mock(codexScript, settings: settings)
    #expect(explicitPage == .lines([Line(1, .right, "右上", "海だ", "是海")]))

    // Unknown future levels are valid only when advertised by the selected model.
    let future = codexScript.replacingOccurrences(of: #""reasoningEffort":"low""#,
                                                 with: #""reasoningEffort":"future-v2""#)
        .replacingOccurrences(of: "read -r turnReq", with: "read -r turnReq\ncase \"$turnReq\" in *future-v2*) ;; *) exit 8;; esac")
    settings.codex.effort = "future-v2"
    #expect(try await mock(future, settings: settings) == defaultPage)
    let missing = future.replacingOccurrences(of: "supportedReasoningEfforts", with: "omitted")
    await #expect(throws: TranslationError.model) { try await mock(missing, settings: settings) }
    settings.codex.modelID = ""
    let noDefault = future.replacingOccurrences(of: #""isDefault":true"#, with: #""isDefault":false"#)
    await #expect(throws: TranslationError.model) { try await mock(noDefault, settings: settings) }
    settings.codex.modelID = "gpt-5.4"

    // Unsupported effort or missing model fails before thread/start.
    settings.codex.effort = "xhigh"
    await #expect(throws: TranslationError.model) { try await mock(codexScript, settings: settings) }
    settings.codex.modelID = "text-only"
    settings.codex.effort = "low"
    await #expect(throws: TranslationError.incompatible) { try await mock(codexScript, settings: settings) }
    settings.codex.modelID = "gpt-99"
    await #expect(throws: TranslationError.model) { try await mock(codexScript, settings: settings) }

    // Approval requests, forbidden tool items, and typed TurnErrors are rejected cleanly.
    settings.codex.modelID = ""
    settings.codex.effort = ""
    let approvalScript = """
    read -r initReq
    printf '%s\\n' '{"id":1,"result":{"userAgent":"picnic/test"}}'
    read -r initializedNotif
    read -r threadReq
    printf '%s\\n' '{"id":2,"result":{"thread":{"id":"thr_1"},"model":"gpt-5.4"}}'
    read -r turnReq
    printf '%s\\n' '{"id":3,"result":{"turn":{"id":"turn_1","items":[],"status":"inProgress"}}}'
    printf '%s\\n' '{"id":99,"method":"item/commandExecution/requestApproval","params":{"threadId":"thr_1"}}'
    read -r reply
    """
    await #expect(throws: TranslationError.tool) { try await mock(approvalScript, settings: settings) }

    let quotaScript = """
    read -r initReq
    printf '%s\\n' '{"id":1,"result":{"userAgent":"picnic/test"}}'
    read -r initializedNotif
    read -r threadReq
    printf '%s\\n' '{"id":2,"result":{"thread":{"id":"thr_1"},"model":"gpt-5.4"}}'
    read -r turnReq
    printf '%s\\n' '{"id":3,"result":{"turn":{"id":"turn_1","items":[],"status":"inProgress"}}}'
    printf '%s\\n' '{"method":"turn/completed","params":{"threadId":"thr_1","turn":{"id":"turn_1","items":[],"status":"failed","error":{"message":"limit","codexErrorInfo":"usageLimitExceeded"}}}}'
    """
    await #expect(throws: TranslationError.quota) { try await mock(quotaScript, settings: settings) }
}

@Test func claudeStreamJSONAndGuardrails() async throws {
    let part1 = String(decoding: try JSONEncoder().encode(String(first.prefix(20))), as: UTF8.self)
    let part2 = String(decoding: try JSONEncoder().encode(String(first.dropFirst(20)) + "\n"), as: UTF8.self)
    let claudeScript = """
    read -r inputMsg
    case "$inputMsg" in *'"type":"image"'*) ;; *) exit 8;; esac
    case "$inputMsg" in *'"media_type":"image/png"'*) ;; *) exit 8;; esac
    case "$inputMsg" in *'"data":"AQID"'*) ;; *) exit 8;; esac
    printf '%s\\n' '{"type":"system","subtype":"init","session_id":"s1"}'
    printf '%s\\n' '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":\(part1)}}}'
    printf '%s\\n' '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":\(part2)}}}'
    printf '%s\\n' '{"type":"assistant","error":null,"message":{"content":[{"type":"text","text":"ignored duplicate"}]}}'
    printf '%s\\n' '{"type":"result","subtype":"success","is_error":false,"result":"done"}'
    """
    var settings = TranslationSettings(provider: .claude)
    actor Collector {
        var lines = [Line]()
        func append(_ line: Line) { lines.append(line) }
    }
    let collector = Collector()
    let page = try await mock(claudeScript, settings: settings) { await collector.append($0) }
    #expect(page == .lines([Line(1, .right, "右上", "海だ", "是海")]))
    #expect(await collector.lines.count == 1)

    // Claude CLI has no offline model catalog endpoint.
    await #expect(throws: TranslationError.incompatible) { try await mockModels(claudeScript, settings: settings) }

    // Rejects tool_use in stream events.
    let toolScript = """
    read -r inputMsg
    printf '%s\\n' '{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","name":"Bash"}}}'
    """
    await #expect(throws: TranslationError.tool) { try await mock(toolScript, settings: settings) }

    // Classifies result auth/quota/incomplete errors and stderr login errors on EOF.
    let authResultScript = """
    read -r inputMsg
    printf '%s\\n' '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"Authentication required: please sign in"}'
    """
    await #expect(throws: TranslationError.auth) { try await mock(authResultScript, settings: settings) }

    let stderrAuthScript = """
    read -r inputMsg
    echo 'Error: Not logged in. Please run claude login.' >&2
    exit 1
    """
    await #expect(throws: TranslationError.auth) { try await mock(stderrAuthScript, settings: settings) }

    let maxTurnsScript = """
    read -r inputMsg
    printf '%s\\n' '{"type":"result","subtype":"error_max_turns","is_error":false,"result":null}'
    """
    await #expect(throws: TranslationError.incomplete) { try await mock(maxTurnsScript, settings: settings) }

    // Provider-specific error messages and labels reflect the active CLI.
    settings.claude.modelID = "sonnet"
    settings.claude.effort = "low"
    #expect(settings.label == "Claude · sonnet · low")
    settings.claude.modelID = "claude-opus-4-1"
    #expect(settings.label == "Claude · claude-opus-4-1 · low")
    #expect(TranslationSettings(provider: .agy).label == "agy · 默认")
    #expect(TranslationSettings(provider: .agy).targetSummary == "Antigravity  ·  默认模型")
    #expect(TranslationError.auth.message(for: .claude).contains("claude"))
    #expect(TranslationError.launch.message(for: .codex).contains("codex"))
    #expect(TranslationError.auth.message(for: .agy).contains("agy"))
}
