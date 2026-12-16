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
printf '%s\\n' '{"id":2,"result":{"sessionId":"ok","models":{"availableModels":[{"modelId":"gemini-4-neon-low"}]},"configOptions":[{"id":"model","currentValue":"gemini-4-neon"},{"id":"thought_level","currentValue":"low"}]}}'
read -r prompt
"""
private let update = """
printf '%s\\n' '{"method":"session/update","params":{"sessionId":"stale","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"garbage"}}}}'
printf '%s\\n' '{"method":"session/update","params":{"sessionId":"ok","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":\(String(decoding: try! JSONEncoder().encode(first + "\n"), as: UTF8.self))}}}}'
"""

private func mock(_ body: String, settings: AgySettings = .init(), timeout: Duration = .seconds(3),
                  onLine: @Sendable (Line) async -> Void = { _ in }) async throws -> Page {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return try await AgyTranslator(executable: url, timeout: timeout, settings: settings)
        .translate(png: Data([1,2,3]), region: .spread, onLine: onLine)
}

@Test func agentStream() async throws {
    let page = try await mock(initialize + "\n" + update + "\necho '{\"id\":5,\"result\":{\"stopReason\":\"end_turn\"}}'")
    #expect(page == .lines([Line(1,.right,"右上","海だ","是海")]))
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
    let start = ContinuousClock.now
    let page = try await AgyTranslator().translate(png: png, region: .spread) { line in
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

@Test func commandLine() throws {
    var settings = AgySettings()
    #expect(settings.modelID == "gemini-4-neon-low")
    settings.flags = "--stdio --agent=reader-1 --process-per-session"
    let args = try settings.arguments()
    #expect(args.suffix(4) == ["--stdio","--agent","reader-1","--process-per-session"])
    #expect(args.contains("--sandbox") && args.contains("--include-default-customizations=false"))
    for flags in ["--sandbox=false", "--log-file test", "--add-dir .", "--agent", "--agent bad;cmd",
                  "--model carbon", "--dangerously-skip-permissions", "--stdio --stdio", "--agent --agent"] {
        settings.flags = flags
        #expect(throws: TranslationError.parameters) { try settings.arguments() }
    }
}

@Test func modelHandshake() async throws {
    let prefix = initialize.replacingOccurrences(of: "gemini-4-neon-low", with: "gemini-4-hydrogen-medium")
    // Expect the family first, followed by the effort, and only then an image.
    let config = #"""
    case "$prompt" in *gemini-4-hydrogen*) ;; *) exit 4;; esac
    echo '{"id":3,"result":{"configOptions":[{"id":"model","currentValue":"gemini-4-hydrogen"},{"id":"thought_level","currentValue":"high"}]}}'
    read -r level
    case "$level" in *medium*) ;; *) exit 5;; esac
    echo '{"id":4,"result":{"configOptions":[{"id":"model","currentValue":"gemini-4-hydrogen"},{"id":"thought_level","currentValue":"medium"}]}}'
    read -r photo
    case "$photo" in *image*) ;; *) exit 6;; esac
    """#
    var settings = AgySettings()
    settings.modelID = "gemini-4-hydrogen-medium"
    let reply = "\n" + update + "\necho '{\"id\":5,\"result\":{\"stopReason\":\"end_turn\"}}'"
    let page = try await mock(prefix + "\n" + config + reply, settings: settings)
    #expect(page == .lines([Line(1,.right,"右上","海だ","是海")]))
    await #expect(throws: TranslationError.model) { try await mock(initialize, settings: settings) }
    let wrong = config.replacingOccurrences(of: #""currentValue":"medium""#, with: #""currentValue":"high""#)
    await #expect(throws: TranslationError.model) { try await mock(prefix + "\n" + wrong + reply, settings: settings) }
}
