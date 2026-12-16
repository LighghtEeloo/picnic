import AVFoundation
import Testing
@testable import Picnic

final class SimulatedCamera: CameraInput {
    var authorization: AVAuthorizationStatus? = .notDetermined
    var grant = true
    var duringRequest: (@MainActor () -> Void)?
    var requests = 0
    var devices: [CameraOption] = []
    var starts: [(id: String, turns: Int)] = []
    var output: (@Sendable (CGImage?, Int) -> Void)?

    @MainActor func requestAccess() async -> Bool {
        requests += 1
        duringRequest?()
        authorization = grant ? .authorized : .denied
        return grant
    }

    func discover(preferredID: String?) -> [CameraOption] { devices }
    func start(id: String, initialTurns: Int, deliver: @escaping @Sendable (CGImage?, Int) -> Void) {
        starts.append((id, initialTurns))
        output = deliver
    }
    func rotate(_ value: Int) {}
    func stop() { output = nil }
}

@MainActor
struct CameraTests {
    private let suite = UUID().uuidString
    private let camera = SimulatedCamera()
    private let mac = CameraOption(id: "mac", name: "Mac", isSystemDefault: true)
    private let phone = CameraOption(id: "phone", name: "Aurora 的相机")
    private let usb = CameraOption(id: "usb", name: "USB")

    @Test func firstClickRequestsAccessAndReconnectionSkipsPicker() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        camera.devices = [mac, phone]
        let reader = Reader(defaults: defaults, camera: camera)
        reader.startPreviewIfNeeded()
        reader.refreshCameras()
        #expect(reader.autoPreview && reader.isSettingsPage && reader.cameraMessage == nil)
        #expect(camera.requests == 0 && reader.devices.isEmpty && camera.starts.isEmpty)
        await reader.connect()
        #expect(camera.requests == 1)
        #expect(camera.starts.map(\.id) == [phone.id])
        #expect(reader.sheet == nil && reader.notice == nil && !reader.busy)
        #expect(reader.cameraPreferences.id == nil)

        camera.output?(Example.image, 0)
        for _ in 0..<100 where reader.frame == nil { await Task.yield() }
        #expect(reader.framing && reader.cameraPreferences.id == phone.id)
        #expect(reader.pending == nil && reader.shot == nil && !reader.busy)
        reader.rotate()
        camera.output?(nil, 0)
        for _ in 0..<100 where reader.device != nil { await Task.yield() }
        #expect(reader.device == nil && reader.cameraMessage != nil)
        #expect(reader.isSettingsPage && reader.visible === Example.image)
        #expect(reader.notice == nil && reader.sheet == nil)
        await reader.connect()
        #expect(camera.starts.map(\.turns) == [0, 1])
        #expect(reader.device?.id == phone.id && reader.cameraMessage == nil)
        #expect(camera.requests == 1 && reader.sheet == nil)

        let lateFrame = camera.output
        reader.end()
        lateFrame?(nil, 0)
        await Task.yield()
        reader.startPreviewIfNeeded()
        reader.refreshCameras()
        #expect(reader.isSettingsPage && camera.output == nil && reader.lines == Example.lines)
        #expect(reader.cameraMessage == nil && !reader.canTranslate && camera.starts.count == 2)
        let reopened = Reader(defaults: defaults, camera: camera)
        reopened.startPreviewIfNeeded()
        #expect(reopened.device?.id == phone.id && camera.starts.last?.turns == 1)
        #expect(camera.requests == 1 && reopened.sheet == nil)
    }

    @Test func onlyFirstUseCanChooseDefaultCamera() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = CameraPreferences(defaults: defaults)
        #expect(prefs.preferred(in: []) == nil)
        #expect(prefs.preferred(in: [usb])?.id == usb.id)
        #expect(prefs.preferred(in: [usb, mac])?.id == mac.id)
        #expect(prefs.preferred(in: [mac, phone, CameraOption(id: "other", name: phone.name)]) == nil)
        defaults.set(usb.id, forKey: "confirmedCamera") // Legacy preferences only stored the ID.
        #expect(prefs.preferred(in: [mac, phone, usb])?.id == usb.id)
        prefs.remember(usb)
        #expect(prefs.preferred(in: [mac, phone]) == nil)
        #expect(prefs.preferred(in: [CameraOption(id: usb.id, name: "New")]) == nil)
    }

    @Test func missingCameraWaitsForAnExplicitChoice() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        camera.authorization = .authorized
        camera.devices = [mac]
        let reader = Reader(defaults: defaults, camera: camera)
        reader.cameraPreferences.remember(phone)
        reader.startPreviewIfNeeded()
        await reader.connect()
        #expect(camera.starts.isEmpty && reader.cameraMessage != nil)
        #expect(reader.sheet == nil && reader.notice == nil)
        camera.devices.append(phone)
        reader.refreshCameras()
        #expect(camera.starts.isEmpty)
        await reader.connect(mac)
        #expect(camera.starts.map(\.id) == [mac.id])
        #expect(reader.cameraMessage == nil && reader.sheet == nil && camera.requests == 0)
    }

    @Test func disabledStartupAndDeniedPermissionDoNotReprompt() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Reader(defaults: defaults, camera: camera).autoPreview = false
        let reader = Reader(defaults: defaults, camera: camera)
        camera.devices = [mac]
        camera.grant = false
        reader.startPreviewIfNeeded()
        #expect(reader.isSettingsPage && camera.requests == 0)
        await reader.connect()
        await reader.connect()
        #expect(camera.requests == 1 && camera.starts.isEmpty)
        #expect(reader.cameraMessage != nil && reader.notice == nil && reader.sheet == nil)
        camera.authorization = .authorized
        let reopened = Reader(defaults: defaults, camera: camera)
        reopened.startPreviewIfNeeded()
        #expect(reopened.isSettingsPage && camera.starts.isEmpty)
        await reopened.connect()
        #expect(reopened.device?.id == mac.id && reopened.cameraMessage == nil)
        #expect(camera.requests == 1)
    }

    @Test func latePermissionCannotReopenCamera() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reader = Reader(defaults: defaults, camera: camera)
        camera.devices = [mac]
        camera.duringRequest = { [weak reader] in reader?.end() }
        reader.startPreviewIfNeeded()
        await reader.connect()
        #expect(camera.requests == 1 && camera.starts.isEmpty)
        #expect(reader.device == nil && !reader.requestingCamera && reader.isSettingsPage)
    }

    @Test func unbundledStartupNeverRequestsAccess() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        camera.authorization = nil
        let reader = Reader(defaults: defaults, camera: camera)
        reader.startPreviewIfNeeded()
        #expect(reader.cameraMessage == nil && reader.isSettingsPage)
        await reader.connect()
        #expect(camera.requests == 0 && camera.starts.isEmpty)
        #expect(reader.cameraMessage != nil && reader.isSettingsPage)
    }
}
