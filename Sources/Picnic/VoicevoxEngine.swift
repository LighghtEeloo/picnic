import AVFoundation
import Observation

@MainActor @Observable
final class VoicevoxEngine: NSObject, SpeechEngine, AVAudioPlayerDelegate {
    let server: VoicevoxServer
    private(set) var installed: Bool
    private(set) var progress: VoicevoxProgress?
    private(set) var installError: VoicevoxFailure?
    private(set) var voices: [SpeechVoice] = []
    private(set) var failure: VoicevoxFailure?
    private(set) var preparing = false

    @ObservationIgnored private var installer: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var synthesis: Task<Void, Never>?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var completion: (@MainActor (SpeechResult) -> Void)?

    init(server: VoicevoxServer = VoicevoxServer(package: VoicevoxPackage())) {
        self.server = server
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
        let child = shutdown()
        progress = .removing
        installError = nil
        installer = Task { [weak self, package] in
            do {
                for _ in 0..<100 where child?.isRunning == true {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard child?.isRunning != true else { throw VoicevoxFailure.remove }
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

    func speak(_ request: SpeechRequest, completion: @escaping @MainActor (SpeechResult) -> Void) {
        stop()
        failure = nil
        preparing = true
        self.completion = completion
        synthesis = Task { [weak self, server] in
            do {
                let catalog = try await server.voices()
                try Task.checkCancellation()
                self?.voices = catalog
                let data = try await server.audio(for: request)
                try Task.checkCancellation()
                guard let self else { return }
                let audio = try AVAudioPlayer(data: data)
                audio.delegate = self
                self.player = audio
                guard audio.play() else { throw VoicevoxFailure.synthesis }
                self.preparing = false
                self.synthesis = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.failure = error as? VoicevoxFailure ?? .synthesis
                self.finish(.unavailable)
            }
        }
    }

    func pause() -> Bool {
        guard let player, player.isPlaying else { return false }
        player.pause()
        return true
    }
    func resume() -> Bool { player?.play() ?? false }

    func stop() {
        synthesis?.cancel()
        synthesis = nil
        player?.stop()
        player = nil
        completion = nil
        preparing = loading != nil
    }

    @discardableResult func shutdown() -> Process? {
        loading?.cancel()
        loading = nil
        stop()
        voices = []
        failure = nil
        return server.shutdown()
    }

    private func finish(_ result: SpeechResult) {
        let callback = completion
        stop()
        callback?(result)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == id else { return }
            self.finish(flag ? .finished : .unavailable)
        }
    }
}
