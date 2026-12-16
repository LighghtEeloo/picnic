import AVFoundation
import Observation

@MainActor @Observable
final class VoicevoxEngine: SpeechEngine {
    let server: any VoicevoxServing
    private let output: any VoicevoxPlayback
    private(set) var installed: Bool
    private(set) var progress: VoicevoxProgress?
    private(set) var installError: VoicevoxFailure?
    private(set) var voices: [SpeechVoice] = []
    private(set) var failure: VoicevoxFailure?
    private(set) var preparing = false

    @ObservationIgnored private var installer: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var synthesis: Task<Void, Never>?
    @ObservationIgnored private var current: (request: SpeechRequest, data: Data)?
    @ObservationIgnored private var next: (request: SpeechRequest, task: Task<Data, Error>)?
    @ObservationIgnored private var completion: (@MainActor (SpeechResult) -> Void)?

    init(server: any VoicevoxServing = VoicevoxServer(package: VoicevoxPackage()),
         output: any VoicevoxPlayback = WAVPlayback()) {
        self.server = server
        self.output = output
        self.installed = server.package.installed
    }

    var package: VoicevoxPackage { server.package }

    func refresh(requested: Bool = false) {
        guard installer == nil else { return }
        installed = package.installed
        if requested && !installed && installError == nil { installError = .missing }
    }

    func install(ready: @escaping @MainActor () -> Void) {
        guard installer == nil, !installed else { return }
        progress = .downloading(0)
        installError = nil
        installer = Task { [weak self, package] in
            do {
                try await package.install { [weak self] value in
                    Task { @MainActor in
                        if let self, self.installer != nil, self.progress != .cancelling { self.progress = value }
                    }
                }
            } catch is CancellationError {
                // The installer has already removed the incomplete download.
            } catch {
                self?.installError = error as? VoicevoxFailure ?? .directory
            }
            guard let self else { return }
            self.installer = nil
            self.progress = nil
            self.refresh()
            if self.installed && !Task.isCancelled { ready() }
        }
    }

    func cancelInstall() {
        guard installer != nil, progress != .removing else { return }
        progress = .cancelling
        installer?.cancel()
    }

    func remove() {
        guard installer == nil else { return }
        shutdown()
        progress = .removing
        installError = nil
        installer = Task { [weak self, package, stopping = server.stopping] in
            do {
                if let stopping, !(await stopping.value) { throw VoicevoxFailure.remove }
                try await Task.detached { try package.remove() }.value
            } catch {
                self?.installError = error as? VoicevoxFailure ?? .remove
            }
            self?.installer = nil
            self?.progress = nil
            self?.refresh()
        }
    }

    func prepare() {
        guard installed, loading == nil, voices.isEmpty else { return }
        failure = nil
        preparing = true
        loading = Task { [weak self, server] in
            do {
                let catalog = try await server.voices()
                if !Task.isCancelled { self?.voices = catalog }
            } catch {
                if !Task.isCancelled { self?.failure = error as? VoicevoxFailure ?? .launch }
            }
            guard !Task.isCancelled else { return }
            self?.loading = nil
            self?.preparing = self?.synthesis != nil
        }
    }

    // The foreground task ends when playback starts, not when the audio finishes.
    // Wait for that point so lookahead never competes with the first synthesis.
    func prefetch(_ request: SpeechRequest?) {
        guard request != next?.request else { return }
        next?.task.cancel()
        next = nil
        guard let request else { return }
        next = (request, Task { [weak self, synthesis, server] in
            await synthesis?.value
            try Task.checkCancellation()
            if let current = self?.current, current.request == request { return current.data }
            return try await server.audio(for: request)
        })
    }

    func speak(_ request: SpeechRequest, completion: @escaping @MainActor (SpeechResult) -> Void) {
        stopPlayback()
        let replay = current?.request == request ? current?.data : nil
        let prepared = replay == nil && next?.request == request ? next?.task : nil
        if prepared != nil { next = nil }
        current = nil
        failure = nil
        preparing = true
        self.completion = completion
        synthesis = Task { [weak self, server] in
            do {
                let data: Data
                if let replay {
                    data = replay
                } else if let prepared, let wav = await Self.adopt(prepared) {
                    data = wav
                } else {
                    // A speculative failure is silent. Retry only if actually requested.
                    try Task.checkCancellation()
                    let catalog = try await server.voices()
                    try Task.checkCancellation()
                    self?.voices = catalog
                    data = try await server.audio(for: request)
                }
                try Task.checkCancellation()
                guard let self else { return }
                try self.output.play(data) { [weak self] result in self?.finish(result) }
                self.current = (request, data)
                self.preparing = false
                self.synthesis = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.failure = error as? VoicevoxFailure ?? .synthesis
                self.finish(.unavailable)
            }
        }
    }

    private static func adopt(_ task: Task<Data, Error>) async -> Data? {
        await withTaskCancellationHandler {
            try? await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func pause() -> Bool { output.pause() }
    func resume() -> Bool { output.resume() }

    private func stopPlayback() {
        synthesis?.cancel()
        synthesis = nil
        output.stop()
        completion = nil
        preparing = loading != nil
    }

    func stop() {
        stopPlayback()
        prefetch(nil)
        current = nil
    }

    func shutdown() {
        loading?.cancel()
        loading = nil
        stop()
        voices = []
        failure = nil
        server.shutdown()
    }

    private func finish(_ result: SpeechResult) {
        let callback = completion
        if result == .finished { stopPlayback() }
        else { stop() }
        callback?(result)
    }
}

@MainActor
protocol VoicevoxPlayback: AnyObject {
    func play(_ data: Data, completion: @escaping @MainActor (SpeechResult) -> Void) throws
    func pause() -> Bool
    func resume() -> Bool
    func stop()
}

@MainActor
final class WAVPlayback: NSObject, VoicevoxPlayback, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var completion: (@MainActor (SpeechResult) -> Void)?

    func play(_ data: Data, completion: @escaping @MainActor (SpeechResult) -> Void) throws {
        let audio = try AVAudioPlayer(data: data)
        audio.delegate = self
        player = audio
        self.completion = completion
        guard audio.play() else { throw VoicevoxFailure.synthesis }
    }

    func pause() -> Bool {
        guard let player, player.isPlaying else { return false }
        player.pause()
        return true
    }

    func resume() -> Bool { player?.play() ?? false }

    func stop() {
        player?.stop()
        player = nil
        completion = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == id else { return }
            self.completion?(flag ? .finished : .unavailable)
        }
    }
}
