@preconcurrency import AVFoundation
import CoreImage
import PicnicCore

struct CameraOption: Identifiable, Sendable {
    let id: String
    let name: String
    var isSystemDefault = false
    var isAurora: Bool { name.localizedCaseInsensitiveContains("Aurora") }
}

protocol CameraInput: AnyObject {
    var authorization: AVAuthorizationStatus? { get }
    @MainActor func requestAccess() async -> Bool
    func discover(preferredID: String?) -> [CameraOption]
    func start(id: String, initialTurns: Int, deliver: @escaping @Sendable (CGImage?, Int) -> Void)
    func rotate(_ value: Int)
    func stop()
}

struct CameraPreferences {
    let defaults: UserDefaults
    var id: String? { defaults.string(forKey: "confirmedCamera") }
    var name: String? { defaults.string(forKey: "lastCameraName") }

    func remember(_ camera: CameraOption) {
        defaults.set(camera.id, forKey: "confirmedCamera")
        defaults.set(camera.name, forKey: "lastCameraName")
    }

    func match(in devices: [CameraOption]) -> CameraOption? {
        guard let id, let device = devices.first(where: { $0.id == id }),
              name == nil || name == device.name,
              devices.filter({ $0.name == device.name }).count == 1 else { return nil }
        return device
    }

    func preferred(in devices: [CameraOption]) -> CameraOption? {
        // Defaults are for the first preview only. Never replace an offline saved camera.
        if id != nil || name != nil { return match(in: devices) }
        if devices.count == 1 { return devices.first }
        let phones = devices.filter(\.isAurora)
        if !phones.isEmpty { return phones.count == 1 ? phones.first : nil }
        guard let device = devices.first(where: \.isSystemDefault),
              devices.filter({ $0.name == device.name }).count == 1 else { return nil }
        return device
    }

    func turns(for id: String) -> Int {
        guard let stored = defaults.dictionary(forKey: "cameraTurns")?[id] as? Int,
              (0...3).contains(stored) else { return 0 }
        return stored
    }

    func save(turns: Int, for id: String) {
        var all = defaults.dictionary(forKey: "cameraTurns") ?? [:]
        all[id] = turns
        defaults.set(all, forKey: "cameraTurns")
    }
}

/// Session configuration, rotation and delegate callbacks share a single private queue.
final class Camera: NSObject, CameraInput, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "picnic.camera", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let session = AVCaptureSession()
    private var observers = [NSObjectProtocol]()
    private var deliver: (@Sendable (CGImage?, Int) -> Void)?
    private var turns = 0
    private var lastFrame = ContinuousClock.now - .seconds(1)

    var authorization: AVAuthorizationStatus? {
        // A bare SwiftPM executable lacks the usage description required to request access.
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else { return nil }
        return AVCaptureDevice.authorizationStatus(for: .video)
    }

    func requestAccess() async -> Bool { await AVCaptureDevice.requestAccess(for: .video) }

    func discover(preferredID: String?) -> [CameraOption] {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.continuityCamera, .external, .builtInWideAngleCamera],
            mediaType: .video, position: .unspecified
        ).devices
        let defaultID = AVCaptureDevice.default(for: .video)?.uniqueID
        func rank(_ camera: CameraOption) -> Int {
            camera.id == preferredID ? 0 : (camera.isAurora ? 1 : 2)
        }
        return devices.map {
            CameraOption(id: $0.uniqueID, name: $0.localizedName, isSystemDefault: $0.uniqueID == defaultID)
        }.sorted { rank($0) < rank($1) }
    }

    func start(id: String, initialTurns: Int, deliver: @escaping @Sendable (CGImage?, Int) -> Void) {
        queue.async { [self] in
            reset()
            guard let device = AVCaptureDevice(uniqueID: id), device.isConnected,
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { deliver(nil, 0); return }
            session.addInput(input)
            if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { reset(); deliver(nil, 0); return }
            session.addOutput(output)
            if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            self.deliver = deliver
            turns = initialTurns
            for (event, object): (Notification.Name, NSObject) in [
                (AVCaptureDevice.wasDisconnectedNotification, device),
                (AVCaptureSession.runtimeErrorNotification, session),
                (AVCaptureSession.wasInterruptedNotification, session)
            ] {
                observers.append(NotificationCenter.default.addObserver(forName: event, object: object, queue: nil) { _ in
                    deliver(nil, 0)
                })
            }
            session.startRunning()
            if !session.isRunning { deliver(nil, 0) }
        }
    }

    func rotate(_ value: Int) { queue.async { self.turns = value } }
    func stop() { queue.async { self.reset() } }

    private func reset() {
        deliver = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if session.isRunning { session.stopRunning() }
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        context.clearCaches()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard output === session.outputs.first, lastFrame.duration(to: .now) > .milliseconds(100),
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = .now
        let frame = CIImage(cvPixelBuffer: buffer)
        guard let image = context.createCGImage(frame, from: frame.extent) else { return }
        deliver?(Frame.rotate(image, turns: turns), turns)
    }
}
