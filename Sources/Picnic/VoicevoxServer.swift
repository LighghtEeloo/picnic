import Foundation

private final class LocalSpeechOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
protocol VoicevoxServing: AnyObject {
    var package: VoicevoxPackage { get }
    var stopping: Task<Bool, Never>? { get }
    func voices() async throws -> [SpeechVoice]
    func audio(for request: SpeechRequest) async throws -> Data
    func shutdown()
}

/// Launch our own engine with port zero. Read its actual bound port from Uvicorn,
/// rather than sending a reader's text to whatever happens to be on port 50021.
@MainActor
final class VoicevoxServer: VoicevoxServing {
    let package: VoicevoxPackage
    private let session: URLSession
    private var process: Process?
    private(set) var stopping: Task<Bool, Never>?
    private var output: FileHandle?
    private var startup = ""
    private var port: Int?
    private var catalog: [SpeechVoice] = []

    init(package: VoicevoxPackage, configuration: URLSessionConfiguration = .ephemeral) {
        self.package = package
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 60
        self.session = URLSession(configuration: configuration, delegate: LocalSpeechOnly(), delegateQueue: nil)
    }

    static func parsePort(_ text: String) -> Int? {
        guard let marker = text.range(of: "Uvicorn running on http://127.0.0.1:") else { return nil }
        let tail = text[marker.upperBound...]
        let digits = tail.prefix(while: \.isNumber)
        guard digits.count < tail.count, tail[digits.endIndex].isWhitespace,
              let port = Int(digits), (1...65535).contains(port) else { return nil }
        return port
    }

    private func launch() throws {
        shutdown()
        guard package.installed else { throw VoicevoxFailure.missing }
        let home = package.runtime.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let task = Process()
        task.executableURL = package.executable
        task.currentDirectoryURL = package.runtime
        task.arguments = ["--host", "127.0.0.1", "--port", "0", "--disable_mutable_api", "--output_log_utf8"]
        task.environment = ["HOME": home.path, "TMPDIR": home.path, "LANG": "en_US.UTF-8",
                            "PATH": "/usr/bin:/bin", "PYTHONNOUSERSITE": "1"]
        let pipe = Pipe()
        let handle = pipe.fileHandleForReading
        output = handle
        task.standardInput = FileHandle.nullDevice
        task.standardError = pipe
        task.standardOutput = pipe
        handle.readabilityHandler = { [weak self, weak task] stream in
            let bytes = stream.availableData
            guard !bytes.isEmpty else { stream.readabilityHandler = nil; return }
            Task { @MainActor in
                guard let self, let task, task === self.process, self.port == nil else { return }
                self.startup += String(decoding: bytes, as: UTF8.self)
                self.port = Self.parsePort(self.startup)
                self.startup = self.port == nil ? String(self.startup.suffix(512)) : ""
            }
        }
        process = task
        do { try task.run() }
        catch { shutdown(); throw VoicevoxFailure.launch }
    }

    func shutdown() {
        let child = process
        process = nil
        port = nil
        catalog = []
        startup = ""
        output?.readabilityHandler = nil
        output = nil
        guard let child, child.isRunning else { return }

        // Closing a window and quitting can arrive back to back. Keep the same
        // exit wait available to quit, uninstall and a rapid switch back to VOICEVOX.
        child.terminate()
        let exit = Task.detached {
            for tick in 0..<80 {
                guard child.isRunning else { return true }
                // Allow three seconds for a clean shutdown, then target only our child.
                if tick == 60 { kill(child.processIdentifier, SIGKILL) }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return !child.isRunning
        }
        stopping = exit
        Task { [weak self] in
            _ = await exit.value
            if self?.stopping == exit { self?.stopping = nil }
        }
    }

    private func send(_ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard let process, process.isRunning, let port else { throw VoicevoxFailure.launch }
        var url = URLComponents()
        url.scheme = "http"
        url.host = "127.0.0.1"
        url.port = port
        url.path = path
        if !query.isEmpty {
            url.queryItems = query
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let endpoint = url.url else { throw VoicevoxFailure.synthesis }
        var request = URLRequest(url: endpoint)
        if !query.isEmpty { request.httpMethod = "POST" }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard process === self.process, process.isRunning,
              (response as? HTTPURLResponse)?.statusCode == 200 else { throw VoicevoxFailure.synthesis }
        return data
    }

    private struct Speaker: Decodable {
        struct Style: Decodable {
            let name: String
            let id: Int
            let type: String?

            var supportsSpeech: Bool {
                // 0.26.2 reports streaming_talk. Older engines can omit the type.
                switch type {
                case nil, "talk", "streaming_talk": true
                default: false
                }
            }
        }
        let name: String
        let styles: [Style]
    }

    static func speechVoices(from data: Data) throws -> [SpeechVoice] {
        guard let speakers = try? JSONDecoder().decode([Speaker].self, from: data) else {
            throw VoicevoxFailure.voiceList
        }
        let voices = speakers.flatMap { speaker in
            speaker.styles.filter(\.supportsSpeech).map {
                SpeechVoice(id: String($0.id), name: speaker.name + " · " + $0.name)
            }
        }
        guard !voices.isEmpty else { throw VoicevoxFailure.noSpeechVoices }
        return voices
    }

    func voices() async throws -> [SpeechVoice] {
        if let stopping, !(await stopping.value) { throw VoicevoxFailure.launch }
        try Task.checkCancellation()
        if process?.isRunning != true { try launch() }
        guard let child = process else { throw VoicevoxFailure.launch }
        if !catalog.isEmpty { return catalog }
        for _ in 0..<600 where port == nil && child.isRunning && child === process {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard child === process else { throw CancellationError() }
        guard port != nil, child.isRunning else { shutdown(); throw VoicevoxFailure.launch }
        let data = try? await send("/speakers")
        try Task.checkCancellation()
        guard child === process else { throw CancellationError() }
        guard child.isRunning else { throw VoicevoxFailure.launch }
        guard let data else { throw VoicevoxFailure.voiceList }
        catalog = try Self.speechVoices(from: data)
        return catalog
    }

    func audio(for request: SpeechRequest) async throws -> Data {
        let choices = try await voices()
        guard let voice = choices.first(where: { $0.id == request.voiceID }) ?? choices.first else {
            throw VoicevoxFailure.synthesis
        }
        let speaker = URLQueryItem(name: "speaker", value: voice.id)
        let raw = try await send("/audio_query", query: [speaker, .init(name: "text", value: request.text)])
        guard var query = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
              query["accent_phrases"] != nil else { throw VoicevoxFailure.synthesis }
        query["speedScale"] = request.rate
        return try await send("/synthesis", query: [speaker], body: JSONSerialization.data(withJSONObject: query))
    }
}
