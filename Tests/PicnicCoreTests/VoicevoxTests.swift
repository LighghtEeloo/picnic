import Foundation
import CryptoKit
import Testing
@testable import Picnic

/// No socket is opened. Accept only the requests that the test engine should receive.
private final class VoicevoxHTTP: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "127.0.0.1", url.port == 49031 else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let response: String
        switch url.path {
        case "/speakers":
            #expect(request.httpMethod == "GET")
            response = #"[{"name":"声","styles":[{"name":"通常","id":3,"type":"talk"},{"name":"歌","id":10,"type":"sing"},{"name":"小声","id":7,"type":"streaming_talk"}]}]"#
        case "/audio_query":
            #expect(request.httpMethod == "POST")
            #expect(query == [.init(name: "speaker", value: "7"), .init(name: "text", value: "うみ + 海 & 空？")])
            #expect(url.absoluteString.contains("%2B"))
            response = #"{"accent_phrases":[],"speedScale":1,"other":123}"#
        case "/synthesis":
            #expect(request.httpMethod == "POST")
            #expect(query == [.init(name: "speaker", value: "7")])
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 1024)
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count > 0 { body.append(contentsOf: buffer.prefix(count)) }
            }
            let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            #expect(fields?["speedScale"] as? Double == 0.75)
            #expect(fields?["other"] as? Int == 123)
            response = "fixture"
        default:
            Issue.record("Unexpected engine request: \(url.path)")
            response = ""
        }
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
struct VoicevoxTests {
    private let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var package: VoicevoxPackage { VoicevoxPackage(cache: temp) { _ in VoicevoxPackage.minimumSpace } }
    private var fm: FileManager { .default }

    private func fixture() throws -> Data {
        let files = temp.appending(path: "test-engine")
        try fm.createDirectory(at: files.appending(path: "model"), withIntermediateDirectories: true)
        for path in ["engine_manifest.json", "libvoicevox_core.dylib", "model/0.vvm"] {
            try Data().write(to: files.appending(path: path))
        }
        let run = files.appending(path: "run")
        try """
        #!/bin/sh
        test "$HOME" -ef "$PWD/home" || exit 1
        test "$1 $2 $3 $4" = "--host 127.0.0.1 --port 0" || exit 1
        if test -e ignore-term; then trap '' TERM; fi
        echo $$ > "$HOME/pid"
        echo 'INFO: Uvicorn running on http://127.0.0.1:49031 (Press CTRL+C to quit)' >&2
        exec /bin/sleep 15
        """.write(to: run, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: run.path)
        let archive = temp.appending(path: "fixture.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", files.path, archive.path]
        try zip.run()
        zip.waitUntilExit()
        try #require(zip.terminationStatus == 0)
        return try Data(contentsOf: archive)
    }

    private func install(_ fragments: [Data]) async throws {
        let parts = fragments.enumerated().map { index, data in
            VoicevoxPackage.Part(suffix: String(index), bytes: Int64(data.count),
                sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        try await package.install(parts: parts, download: { part, url, _, _ in
            try fragments[Int(part.suffix)!].write(to: url)
        }, report: { _ in })
    }

    @Test func streamingOnlyCatalogProvidesSpokenVoices() throws {
        let json = #"""
        [{"name":"四国めたん","styles":[
            {"name":"ノーマル","id":2,"type":"streaming_talk"},
            {"name":"あまあま","id":0,"type":"streaming_talk"}
        ]}]
        """#
        #expect(try VoicevoxServer.speechVoices(from: Data(json.utf8)) == [
            SpeechVoice(id: "2", name: "四国めたん · ノーマル"),
            SpeechVoice(id: "0", name: "四国めたん · あまあま")
        ])
        let legacy = #"[{"name":"声","styles":[{"name":"通常","id":1}]}]"#
        #expect(try VoicevoxServer.speechVoices(from: Data(legacy.utf8)) == [SpeechVoice(id: "1", name: "声 · 通常")])
    }

    @Test func distinguishCatalogErrorsFromLaunchFailure() {
        let singing = #"[{"name":"声","styles":[{"name":"歌","id":4,"type":"sing"},{"name":"不明","id":7,"type":"unknown"}]}]"#
        for json in ["[]", singing] {
            #expect(throws: VoicevoxFailure.noSpeechVoices) {
                try VoicevoxServer.speechVoices(from: Data(json.utf8))
            }
        }
        #expect(throws: VoicevoxFailure.voiceList) {
            try VoicevoxServer.speechVoices(from: Data(#"[{"name":"声"}]"#.utf8))
        }
    }

    private func testServer() -> VoicevoxServer {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VoicevoxHTTP.self]
        return VoicevoxServer(package: package, configuration: config)
    }

    @Test func reuseWhileReadingAndWaitForOurChildOnQuit() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: temp)
        }
        try await install([fixture()])
        let server = testServer()
        let engine = VoicevoxEngine(server: server)
        let reader = Reader(defaults: defaults, camera: SimulatedCamera(), speechEngine: SimulatedSpeech(), voicevox: engine)
        defer { engine.shutdown() }
        let pidFile = package.runtime.appending(path: "home/pid")
        func currentChild() async throws -> pid_t {
            _ = try await server.voices()
            let text = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return try #require(pid_t(text))
        }

        reader.speechSettings.source = .voicevox
        #expect(!fm.fileExists(atPath: pidFile.path))
        let first = try await currentChild()
        reader.speech.stop()
        #expect(try await currentChild() == first)
        reader.speechSettings.source = nil
        let stopped = try #require(server.stopping)
        #expect(await stopped.value)
        #expect(kill(first, 0) != 0)

        // A child ignoring graceful termination must not survive a window close
        // immediately followed by Quit.
        try Data().write(to: package.runtime.appending(path: "ignore-term"))
        reader.speechSettings.source = .voicevox
        let second = try await currentChild()
        #expect(kill(second, 0) == 0)
        reader.end()
        reader.end()
        let pending = try #require(server.stopping)
        #expect(await pending.value)
        #expect(kill(second, 0) != 0)
        #expect(package.installed)
    }

    @Test func installLocalFixtureQueryAndRemoveOnlyOwnedFiles() async throws {
        defer { try? fm.removeItem(at: temp) }
        let data = try fixture()
        let split = data.count / 2
        try await install([Data(data.prefix(split)), Data(data.dropFirst(split))])
        #expect(package.installed)
        #expect(!fm.fileExists(atPath: package.root.appending(path: ".install").path))
        let other = package.root.appending(path: "unrelated")
        try Data([1]).write(to: other)
        let server = testServer()
        defer { server.shutdown() }
        let voices = try await server.voices()
        #expect(voices == [SpeechVoice(id: "3", name: "声 · 通常"), SpeechVoice(id: "7", name: "声 · 小声")])
        let audio = try await server.audio(for: .init(text: "うみ + 海 & 空？", voiceID: "7", rate: 0.75))
        #expect(audio == Data("fixture".utf8))
        let engine = VoicevoxEngine(server: server)
        engine.remove()
        for _ in 0..<150 where engine.progress != nil { try await Task.sleep(for: .milliseconds(30)) }
        #expect(!engine.installed && engine.installError == nil && !package.hasFiles)
        #expect(try Data(contentsOf: other) == Data([1]))
    }

    @Test func damagedOrCancelledDownloadCannotInstall() async throws {
        defer { try? fm.removeItem(at: temp) }
        let data = try fixture()
        let bad = VoicevoxPackage.Part(suffix: "test", bytes: Int64(data.count), sha256: "wrong")
        await #expect(throws: VoicevoxFailure.checksum) {
            try await package.install(parts: [bad], download: { _, url, _, _ in
                try data.write(to: url)
            }, report: { _ in })
        }
        #expect(!package.installed && !package.hasFiles)
        await #expect(throws: CancellationError.self) {
            try await package.install(parts: [bad], download: { _, url, _, _ in
                try data.write(to: url)
                throw CancellationError()
            }, report: { _ in })
        }
        #expect(!package.installed && !package.hasFiles)
        await #expect(throws: VoicevoxFailure.extract) {
            try await install([Data("not a ZIP".utf8)])
        }
        #expect(!package.installed && !package.hasFiles)
        try await install([data])
        try fm.removeItem(at: package.executable)
        #expect(!package.installed && package.hasFiles)
        try await install([data])
        #expect(package.installed)
    }

    @Test func requireSpaceBeforeStartingDownload() async throws {
        defer { try? fm.removeItem(at: temp) }
        for capacity in [VoicevoxPackage.minimumSpace - 1, nil] {
            let limited = VoicevoxPackage(cache: temp) { _ in capacity }
            await #expect(throws: VoicevoxFailure.space) {
                try await limited.install(download: { _, _, _, _ in
                    Issue.record("Not enough free space for this download.")
                    throw VoicevoxFailure.download
                }, report: { _ in })
            }
            #expect(!fm.fileExists(atPath: limited.root.path))
        }
    }

    @Test func rejectUnmanagedDirectoriesAndLinks() async throws {
        defer { try? fm.removeItem(at: temp) }
        try fm.createDirectory(at: package.runtime, withIntermediateDirectories: true)
        let existing = package.runtime.appending(path: "reader.txt")
        try Data([7]).write(to: existing)
        await #expect(throws: VoicevoxFailure.directory) {
            try await package.install(download: { _, _, _, _ in
                Issue.record("The destination must be checked before downloading.")
                throw VoicevoxFailure.download
            }, report: { _ in })
        }
        #expect(throws: VoicevoxFailure.directory) { try package.remove() }
        #expect(fm.fileExists(atPath: existing.path))
        let external = temp.appending(path: "external")
        try fm.moveItem(at: package.runtime, to: external)
        try fm.createSymbolicLink(at: package.runtime, withDestinationURL: external)
        #expect(throws: VoicevoxFailure.directory) { try package.remove() }
        #expect(fm.fileExists(atPath: external.appending(path: "reader.txt").path))
    }

    @Test func noAutomaticInstallOrLossOfVoicePreferences() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let json = #"{"voiceID":"ja","rate":1.2,"gap":1,"preferKana":true,"autoRead":false,"includeSounds":true,"repeatLines":false}"#
        defaults.set(Data(json.utf8), forKey: "speechSettings")
        let vox = VoicevoxEngine(server: VoicevoxServer(package: package))
        let reader = Reader(defaults: defaults, speechEngine: SimulatedSpeech(), voicevox: vox)
        #expect(!vox.installed && !vox.preparing && !reader.speech.usingVoicevox)
        #expect(reader.speechSettings.rate == 1.2 && reader.speechSettings.selectedVoiceID == "ja")
        var settings = reader.speechSettings
        settings.source = .voicevox
        settings.selectedVoiceID = "3"
        #expect(settings.request(for: Example.lines[2]).text == "つぎのえきでおりようか。")
        #expect(settings.request(for: Example.lines[2]).voiceID == "3")
        defaults.set(try JSONEncoder().encode(settings), forKey: "speechSettings")
        let reopened = Reader(defaults: defaults, speechEngine: SimulatedSpeech(), voicevox: vox)
        #expect(!reopened.speech.usingVoicevox && reopened.speechSettings.selectedVoiceID == "ja")
        #expect(vox.installError == .missing)
        #expect(!fm.fileExists(atPath: package.root.path))
        #expect(VoicevoxServer.parsePort("Uvicorn running on http://127.0.0.1:49") == nil)
        #expect(VoicevoxServer.parsePort("Uvicorn running on http://0.0.0.0:49031 ") == nil)
    }
}
