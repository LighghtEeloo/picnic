import CryptoKit
import Foundation

enum VoicevoxFailure: String, Error {
    case space = "可用空间不足，安装前请至少留出 5 GB。"
    case directory = "缓存目录不属于 Picnic，或无法写入。请检查存放位置。"
    case download = "下载失败，请检查网络和可用空间后重试。"
    case checksum = "安装包大小或校验值不符，已停止安装。"
    case extract = "无法解压官方安装包，请检查可用空间后重试。"
    case missing = "引擎缓存不完整，请在朗读设置中重新安装。"
    case launch = "VOICEVOX 未能启动，请重试或改用系统语音。"
    case voiceList = "VOICEVOX 已启动，但无法读取音色列表。请重试或改用系统语音。"
    case noSpeechVoices = "VOICEVOX 已启动，但没有可用于朗读的音色。请改用系统语音。"
    case synthesis = "VOICEVOX 未能合成这句日文，请重试或改用系统语音。"
    case remove = "未能移除 VOICEVOX 缓存，请重试。"
}

enum VoicevoxProgress: Equatable {
    case downloading(Int64)
    case verifying
    case extracting
    case cancelling
    case removing
}

/// The official VVPP is a ZIP. On Intel, the release splits it into two byte ranges.
/// Pin both size and SHA-256 from the 0.26.2 GitHub release, never a floating "latest".
struct VoicevoxPackage: Sendable {
    struct Part: Sendable {
        let suffix: String
        let bytes: Int64
        let sha256: String
    }

    static let version = "0.26.2"
    static let release = URL(string: "https://github.com/VOICEVOX/voicevox_engine/releases/tag/\(version)")!
    static let minimumSpace: Int64 = 5_000_000_000
    #if arch(arm64)
    static let unpacked: Int64 = 2_250_617_502
    static let parts = [
        Part(suffix: "arm64-0.26.2.vvpp", bytes: 1_986_721_840,
             sha256: "7202ccc495ac908b7efc9c6fe324110550c1f5e34119e1b1cf7be9393218600b")
    ]
    #else
    static let unpacked: Int64 = 2_272_988_878
    static let parts = [
        Part(suffix: "x64-0.26.2.001.vvppp", bytes: 1_992_294_400,
             sha256: "395150059ea7ce8f2d1bc7f96072c441da19ae75330ea84ea320075424c64829"),
        Part(suffix: "x64-0.26.2.002.vvppp", bytes: 690_606,
             sha256: "11354f8b6769f7248aa83cb76c5bcaf31acf7add7a02f6f23e3bf7d2b9484bb9")
    ]
    #endif
    static var downloadSize: Int64 { parts.reduce(0) { $0 + $1.bytes } }

    let cache: URL
    private let freeSpace: @Sendable (URL) -> Int64?

    init(cache: URL = .cachesDirectory, freeSpace: @escaping @Sendable (URL) -> Int64? = { folder in
        (try? FileManager.default.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber)?.int64Value
    }) {
        self.cache = cache
        self.freeSpace = freeSpace
    }

    var root: URL { cache.appending(path: "Picnic/VOICEVOX", directoryHint: .isDirectory) }
    var runtime: URL { root.appending(path: "runtime", directoryHint: .isDirectory) }
    var executable: URL { runtime.appending(path: "run") }
    private var staging: URL { root.appending(path: ".install", directoryHint: .isDirectory) }
    private var fm: FileManager { .default }
    private let marker = ".picnic-voicevox"

    var available: Int64? { freeSpace(cache) }

    static func size(_ bytes: Int64) -> String {
        String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
    }

    private func isLink(_ path: URL) -> Bool {
        (try? fm.destinationOfSymbolicLink(atPath: path.path)) != nil
    }

    private var privateRoot: Bool { !isLink(cache.appending(path: "Picnic")) && !isLink(root) }

    private func managed(_ folder: URL) -> Bool {
        let receipt = folder.appending(path: marker)
        return privateRoot && !isLink(folder) && !isLink(receipt)
            && (try? String(contentsOf: receipt, encoding: .utf8)) == "Picnic VOICEVOX " + Self.version
    }

    var installed: Bool {
        managed(runtime) && !isLink(executable) && fm.isExecutableFile(atPath: executable.path)
            && ["engine_manifest.json", "model/0.vvm", "libvoicevox_core.dylib"].allSatisfy {
                fm.fileExists(atPath: runtime.appending(path: $0).path)
            }
    }
    var hasFiles: Bool { managed(runtime) || managed(staging) }

    private func clear(_ folder: URL) throws {
        guard privateRoot, !isLink(folder) else { throw VoicevoxFailure.directory }
        guard fm.fileExists(atPath: folder.path) else { return }
        guard managed(folder) else { throw VoicevoxFailure.directory }
        try fm.removeItem(at: folder)
    }

    func remove() throws {
        try clear(runtime)
        try clear(staging)
    }

    typealias Report = @Sendable (VoicevoxProgress) -> Void
    typealias Download = @Sendable (Part, URL, Int64, @escaping Report) async throws -> Void

    func install(parts: [Part] = Self.parts, download: Download = Self.fetch, report: @escaping Report) async throws {
        try Task.checkCancellation()
        guard privateRoot, !installed, !isLink(runtime),
              !fm.fileExists(atPath: runtime.path) || managed(runtime) else { throw VoicevoxFailure.directory }
        try clear(staging)
        guard let available, available >= Self.minimumSpace else { throw VoicevoxFailure.space }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let receipt = staging.appending(path: marker)
        try ("Picnic VOICEVOX " + Self.version).write(to: receipt, atomically: true, encoding: .utf8)
        let archive = staging.appending(path: "engine.zip")
        var received: Int64 = 0
        for part in parts {
            try Task.checkCancellation()
            let file = received == 0 ? archive : staging.appending(path: "part")
            try await download(part, file, received, report)
            report(.verifying)
            try Self.verify(file, part)
            if received > 0 {
                let destination = try FileHandle(forWritingTo: archive)
                defer { try? destination.close() }
                try destination.seekToEnd()
                // Only the small final tail of the Intel ZIP is separate.
                try destination.write(contentsOf: Data(contentsOf: file, options: .mappedIfSafe))
            }
            received += part.bytes
        }

        try Task.checkCancellation()
        report(.extracting)
        let extracted = staging.appending(path: "unpacked", directoryHint: .isDirectory)
        try await Self.run("/usr/bin/ditto", ["-x", "-k", archive.path, extracted.path], error: .extract)
        try Task.checkCancellation()
        try fm.copyItem(at: receipt, to: extracted.appending(path: marker))
        try clear(runtime)
        try fm.moveItem(at: extracted, to: runtime)
        guard installed else {
            try clear(runtime)
            throw VoicevoxFailure.extract
        }
    }

    private static func verify(_ file: URL, _ part: Part) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        var size: Int64 = 0
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty {
            try Task.checkCancellation()
            size += Int64(block.count)
            digest.update(data: block)
        }
        guard size == part.bytes, digest.finalize().map({ String(format: "%02x", $0) }).joined() == part.sha256
        else { throw VoicevoxFailure.checksum }
    }

    private static func fetch(_ part: Part, _ file: URL, _ offset: Int64, _ report: @escaping Report) async throws {
        let url = "https://github.com/VOICEVOX/voicevox_engine/releases/download/\(version)/voicevox_engine-macos-\(part.suffix)"
        try await run("/usr/bin/curl", [
            "--disable", "--fail", "--silent", "--location", "--proto", "=https", "--proto-redir", "=https",
            "--connect-timeout", "20", "--speed-time", "90", "--speed-limit", "1024",
            "--max-filesize", String(part.bytes), "--output", file.path, url
        ], error: .download) {
            let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
            report(.downloading(offset + (size?.int64Value ?? 0)))
        }
    }

    private static func run(_ path: String, _ args: [String], error failure: VoicevoxFailure,
                            progress: () -> Void = {}) async throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        do { try task.run() } catch { throw failure }
        await withTaskCancellationHandler {
            while task.isRunning && !Task.isCancelled {
                progress()
                try? await Task.sleep(for: .milliseconds(180))
            }
        } onCancel: {
            if task.isRunning { task.terminate() }
        }
        if task.isRunning { task.waitUntilExit() }
        try Task.checkCancellation()
        guard task.terminationStatus == 0 else { throw failure }
    }
}
