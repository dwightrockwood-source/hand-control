// Camera.swift — the menu bar app's own camera for Mac gestures (AVFoundation + Vision).
import Foundation
import AVFoundation
import Vision
import CoreMedia

enum CameraRate: Double { case idle = 8, watching = 15, armed = 30 }

final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "handcontrol.camera")
    private let tracker = VisionTracker()
    private var configured = false
    private var lastProcessed = -1.0
    private var lastPalm: LM? = nil
    private var lastPalmAt = -1.0
    /// Frames analysed per second. Disarmed = low rate (just looking for the arm gesture), armed = full rate.
    var rate: CameraRate = .watching
    /// Called on the camera queue with raw landmarks (nil = no hand) and the frame's capture time (host clock seconds).
    var onHand: (([LM]?, Double) -> Void)?
    private(set) var running = false

    static func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    static func authorize(_ done: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: done(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { done(ok) } }
        default: done(false)
        }
    }

    private func pickDevice() -> AVCaptureDevice? {
        // Prefer the Mac's own camera over an iPhone Continuity Camera.
        let d = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
        return d.devices.first ?? AVCaptureDevice.default(for: .video)
    }

    private func configure() throws {
        guard let dev = pickDevice() else { throw NSError(domain: "HandControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "No camera found"]) }
        let input = try AVCaptureDeviceInput(device: dev)
        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.vga640x480) ? .vga640x480 : .medium
        if session.canAddInput(input) { session.addInput(input) }
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(out) { session.addOutput(out) }
        // Raw sensor image (not mirrored); the gesture engine mirrors x itself so "right" = your right.
        if let c = out.connection(with: .video), c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = false
        }
        session.commitConfiguration()
        configured = true
    }

    func start() throws {
        if running { return }
        if !configured { try configure() }
        running = true
        queue.async { self.session.startRunning() }
    }

    func stop() {
        guard running else { return }
        running = false
        queue.async { self.session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard running, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        // Use the frame's real capture time, not when we got around to it, so swipe speeds are accurate.
        var t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        if !t.isFinite { t = Camera.now() }
        if lastProcessed >= 0 && t - lastProcessed < (1 / rate.rawValue) - 0.004 { return }
        lastProcessed = t
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up, options: [:])
        // Look for up to 2 hands and follow the same one frame to frame — with max 1, Vision could
        // hop between two hands and the jump looked like a swipe.
        let items = tracker.hands(handler, max: 2)
        let hands = items.map { $0.points.map { LM(x: $0.0, y: $0.1) } }
        guard !hands.isEmpty else { onHand?(nil, t); return }
        let pick: [LM]
        if let lp = lastPalm, t - lastPalmAt < 0.6 {
            pick = hands.min { GestureEngine.dist(GestureEngine.palm($0), lp) < GestureEngine.dist(GestureEngine.palm($1), lp) }!
        } else {
            // new hand: take the biggest (closest to the camera)
            pick = hands.max { GestureEngine.dist($0[0], $0[9]) < GestureEngine.dist($1[0], $1[9]) }!
        }
        lastPalm = GestureEngine.palm(pick); lastPalmAt = t
        onHand?(pick, t)
    }
}
