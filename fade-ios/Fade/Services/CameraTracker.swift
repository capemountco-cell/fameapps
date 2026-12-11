import ARKit
import AVFoundation
import CoreImage
import FadeCore
import UIKit
import Vision

/// Everything the overlay and the calibration screen need about one frame.
/// Landmarks live only in memory for the duration of a frame and are never
/// stored or uploaded.
struct TrackingFrame {
    var t: Double
    var rawWidth: Double
    var rawHeight: Double
    var intrinsics: CameraIntrinsics
    var headPose: Pose?
    var headSource: String
    var faceDetected: Bool
    var headbandMarkers: [String: Point2] // raw pixel centres
    var clipperTagPx: Point2?
    var clipperHead: Vec3?
    var clipperSource: ClipperSource?
    var handPx: Point2?
    var processingMs: Double

    var headbandCount: Int { headbandMarkers.count }
    var clipperTagSeen: Bool { clipperTagPx != nil }
}

enum TrackingMode: String { case arkit, vision }

/// Runs the camera and all vision on one serial background queue at ~30 fps.
final class CameraTracker: NSObject, @unchecked Sendable {
    /// EXIF orientation used for display (mirrored, upright, portrait).
    static let displayEXIF = 5
    static var supportsARKit: Bool { ARFaceTrackingConfiguration.isSupported }

    let queue: DispatchQueue
    let mode: TrackingMode
    var headbandMarkerSize: Double = 0.030
    var clipperTagSize: Double = 0.025
    var handFallback = true

    /// Called on `queue` for every processed frame.
    var onFrame: ((TrackingFrame, TrackingObservation) -> Void)?
    /// Called on the main thread with a preview image (already oriented).
    var onPreview: ((CGImage) -> Void)?

    private let arSession = ARSession()
    private let captureSession = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var fallbackIntrinsics: CameraIntrinsics?
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var startTime: TimeInterval?
    private var lastProcessed: TimeInterval = 0
    private var busy = false
    private var stillRequest: ((Data?) -> Void)?
    private var running = false

    private lazy var barcodeRequest: VNDetectBarcodesRequest = {
        let r = VNDetectBarcodesRequest()
        r.symbologies = [.qr]
        return r
    }()
    private lazy var handRequest: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()
    private lazy var faceRequest = VNDetectFaceLandmarksRequest()

    init(queue: DispatchQueue, preferARKit: Bool = true) {
        self.queue = queue
        self.mode = (preferARKit && Self.supportsARKit) ? .arkit : .vision
        super.init()
    }

    // MARK: Lifecycle

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            startTime = nil
            switch mode {
            case .arkit:
                let cfg = ARFaceTrackingConfiguration()
                if let f = ARFaceTrackingConfiguration.supportedVideoFormats.first(where: { $0.framesPerSecond == 30 }) {
                    cfg.videoFormat = f
                }
                cfg.maximumNumberOfTrackedFaces = 1
                cfg.isLightEstimationEnabled = false
                arSession.delegateQueue = queue
                arSession.delegate = self
                arSession.run(cfg, options: [.resetTracking, .removeExistingAnchors])
            case .vision:
                configureCapture()
                captureSession.startRunning()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            guard running else { return }
            running = false
            switch mode {
            case .arkit: arSession.pause()
            case .vision: captureSession.stopRunning()
            }
        }
    }

    /// Captures one still JPEG from the next frame (for the voice coach's visual
    /// check). It is returned in memory only and never written to disk.
    func captureStill(_ completion: @escaping (Data?) -> Void) {
        queue.async { self.stillRequest = completion }
    }

    private func configureCapture() {
        guard captureSession.inputs.isEmpty else { return }
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .hd1280x720
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device), captureSession.canAddInput(input) else {
            captureSession.commitConfiguration()
            return
        }
        captureSession.addInput(input)
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        if captureSession.canAddOutput(videoOutput) { captureSession.addOutput(videoOutput) }
        if let conn = videoOutput.connection(with: .video), conn.isCameraIntrinsicMatrixDeliverySupported {
            conn.isCameraIntrinsicMatrixDeliveryEnabled = true
        }
        try? device.lockForConfiguration()
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
        device.unlockForConfiguration()
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        fallbackIntrinsics = CameraIntrinsics.fromFieldOfView(Double(device.activeFormat.videoFieldOfView),
                                                              width: Double(dims.width), height: Double(dims.height))
        captureSession.commitConfiguration()
    }

    // MARK: Per-frame processing (on `queue`)

    private func shouldProcess(_ ts: TimeInterval) -> Bool {
        if busy { return false }
        if ts - lastProcessed < 1.0 / 31 { return false }
        lastProcessed = ts
        return true
    }

    private func process(pixelBuffer pb: CVPixelBuffer, timestamp: TimeInterval, intrinsics k: CameraIntrinsics, arHead: Pose?) {
        busy = true
        defer { busy = false }
        let started = CACurrentMediaTime()
        if startTime == nil { startTime = timestamp }
        let t = timestamp - (startTime ?? timestamp)
        let w = Double(CVPixelBufferGetWidth(pb)), h = Double(CVPixelBufferGetHeight(pb))

        // 1. QR markers (raw orientation, rotation invariant).
        var markerPoses: [String: Pose] = [:]
        var markerCenters: [String: Point2] = [:]
        var tagPose: Pose?
        var tagPx: Point2?
        let rawHandler = VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up, options: [:])
        try? rawHandler.perform([barcodeRequest])
        for obs in barcodeRequest.results ?? [] {
            guard let payload = obs.payloadStringValue, let id = HeadbandLayout.markerID(fromPayload: payload) else { continue }
            let corners = [obs.topLeft, obs.topRight, obs.bottomRight, obs.bottomLeft].map { Point2(Double($0.x) * w, (1 - Double($0.y)) * h) }
            let center = Point2(corners.map(\.x).reduce(0, +) / 4, corners.map(\.y).reduce(0, +) / 4)
            let size = id == HeadbandLayout.clipperTagID ? clipperTagSize : headbandMarkerSize
            let pose = MarkerPose.pose(imageCorners: corners, size: size, intrinsics: k)
            if id == HeadbandLayout.clipperTagID {
                tagPose = pose
                tagPx = center
            } else {
                markerCenters[id] = center
                if let pose { markerPoses[id] = pose }
            }
        }

        // 2. Face (Vision fallback) and hand, on the upright image.
        let upright = VNImageRequestHandler(cvPixelBuffer: pb, orientation: CGImagePropertyOrientation(rawValue: UInt32(Self.displayEXIF))!, options: [:])
        var faceHead: Pose?
        var faceDetected = arHead != nil
        if mode == .vision {
            try? upright.perform([faceRequest])
            if let face = faceRequest.results?.first {
                faceDetected = true
                faceHead = estimateHead(from: face, w: w, h: h, k: k)
            }
        }

        // 3. Fuse head pose: ARKit > headband markers > Vision face.
        var head: Pose?
        var source = "none"
        if let arHead {
            head = arHead; source = "arkit"
        } else if !markerPoses.isEmpty {
            head = HeadbandLayout.average(markerPoses.compactMap { HeadbandLayout.headPose(fromMarker: $0.key, markerInCamera: $0.value) })
            source = "markers"
        } else if let faceHead {
            head = faceHead; source = "face"
        }

        // 4. Clipper position in head coordinates.
        var clipper: Vec3?
        var clipperSource: ClipperSource?
        var handPx: Point2?
        if let head, let tagPose {
            clipper = head.inverse.apply(tagPose.translation)
            clipperSource = .tag
        } else if let head, handFallback {
            try? upright.perform([handRequest])
            if let px = nearestHand(to: head, k: k, w: w, h: h) {
                handPx = px
                if let onHead = Self.rayToHeadSurface(px: px, head: head, k: k) {
                    clipper = head.inverse.apply(onHead)
                    clipperSource = .hand
                }
            }
        }

        let frame = TrackingFrame(t: t, rawWidth: w, rawHeight: h, intrinsics: k, headPose: head, headSource: source,
                                  faceDetected: faceDetected, headbandMarkers: markerCenters, clipperTagPx: tagPx,
                                  clipperHead: clipper, clipperSource: clipperSource, handPx: handPx,
                                  processingMs: (CACurrentMediaTime() - started) * 1000)
        let obs = TrackingObservation(t: t, headPose: head, clipper: clipper, clipperSource: clipperSource)
        onFrame?(frame, obs)

        renderPreview(pb)
        if let still = stillRequest {
            stillRequest = nil
            still(jpeg(pb, maxSide: 768))
        }
    }

    /// Head pose from Vision face landmarks (no TrueDepth camera).
    private func estimateHead(from face: VNFaceObservation, w: Double, h: Double, k: CameraIntrinsics) -> Pose? {
        guard let lm = face.landmarks,
              let lp = lm.leftPupil?.normalizedPoints.first,
              let rp = lm.rightPupil?.normalizedPoints.first else { return nil }
        let nose = lm.noseCrest?.normalizedPoints.last ?? lm.nose?.normalizedPoints.first
        let mouth = lm.outerLips?.normalizedPoints
        let box = face.boundingBox
        // Landmark points are relative to the face box in the upright image (lower-left origin).
        func toRaw(_ p: CGPoint) -> Point2 {
            let ox = Double(box.origin.x + p.x * box.width)
            let oy = 1 - Double(box.origin.y + p.y * box.height)
            let r = OrientationMap.rawPoint(fromOriented: Point2(ox, oy), exif: Self.displayEXIF)
            return Point2(r.x * w, r.y * h)
        }
        let a = toRaw(lp), b = toRaw(rp)
        let ipdPx = hypot(a.x - b.x, a.y - b.y)
        guard ipdPx > 8 else { return nil }
        let depth = k.fx * 0.063 / ipdPx
        let A = k.unproject(a, depth: depth), B = k.unproject(b, depth: depth)
        let eyeMid = (A + B) * 0.5
        var mouthMid = eyeMid
        if let mouth, !mouth.isEmpty {
            let pts = mouth.map { toRaw($0) }
            let mc = Point2(pts.map(\.x).reduce(0, +) / Double(pts.count), pts.map(\.y).reduce(0, +) / Double(pts.count))
            mouthMid = k.unproject(mc, depth: depth)
        }
        var up = (eyeMid - mouthMid).normalized
        if up.length < 0.5 { up = Vec3(0, -1, 0) }
        var x = (A - B).normalized
        var z = x.cross(up).normalized
        if z.dot(-eyeMid) < 0 { x = -x; z = -z }
        let y = z.cross(x).normalized
        var rot = Mat3(columns: x, y, z)
        if let nose {
            let n = k.unproject(toRaw(nose), depth: depth - 0.02)
            let d = (n - eyeMid).dot(x)
            let yaw = asin(max(-0.9, min(0.9, d / 0.045)))
            rot = rot * Mat3.rotationY(yaw)
        }
        let center = eyeMid - rot.column(2) * 0.085 - rot.column(1) * 0.03
        return Pose(rotation: rot.orthonormalized, translation: center)
    }

    private func nearestHand(to head: Pose, k: CameraIntrinsics, w: Double, h: Double) -> Point2? {
        guard let headPx = k.project(head.translation) else { return nil }
        let headRadiusPx = k.fx * 0.11 / max(0.1, head.translation.z)
        var best: (Point2, Double)?
        for hand in handRequest.results ?? [] {
            let joints: [VNHumanHandPoseObservation.JointName] = [.indexMCP, .middleMCP, .ringMCP, .wrist]
            let pts = joints.compactMap { try? hand.recognizedPoint($0) }.filter { $0.confidence > 0.3 }
            guard pts.count >= 2 else { continue }
            let cx = pts.map { Double($0.location.x) }.reduce(0, +) / Double(pts.count)
            let cy = 1 - pts.map { Double($0.location.y) }.reduce(0, +) / Double(pts.count)
            let r = OrientationMap.rawPoint(fromOriented: Point2(cx, cy), exif: Self.displayEXIF)
            let px = Point2(r.x * w, r.y * h)
            let dist = hypot(px.x - headPx.x, px.y - headPx.y)
            if dist < headRadiusPx * 2.2, dist < (best?.1 ?? .infinity) { best = (px, dist) }
        }
        return best?.0
    }

    /// Intersects the camera ray through `px` with a 11 cm sphere around the head.
    static func rayToHeadSurface(px: Point2, head: Pose, k: CameraIntrinsics) -> Vec3? {
        let d = k.unproject(px, depth: 1).normalized
        let c = head.translation
        let r = 0.11
        let b = d.dot(c)
        let disc = b * b - (c.dot(c) - r * r)
        if disc >= 0 {
            let s = b - sqrt(disc)
            return s > 0 ? d * s : nil
        }
        // Ray misses: nearest point on the sphere to the ray.
        let closest = d * b
        return c + (closest - c).normalized * r
    }

    private func renderPreview(_ pb: CVPixelBuffer) {
        guard let onPreview else { return }
        var img = CIImage(cvPixelBuffer: pb).oriented(CGImagePropertyOrientation(rawValue: UInt32(Self.displayEXIF))!)
        let scale = min(1, 960 / max(img.extent.width, img.extent.height))
        if scale < 1 { img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
        guard let cg = ciContext.createCGImage(img, from: img.extent) else { return }
        DispatchQueue.main.async { onPreview(cg) }
    }

    private func jpeg(_ pb: CVPixelBuffer, maxSide: CGFloat) -> Data? {
        var img = CIImage(cvPixelBuffer: pb).oriented(CGImagePropertyOrientation(rawValue: UInt32(Self.displayEXIF))!)
        let scale = min(1, maxSide / max(img.extent.width, img.extent.height))
        img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(img, from: img.extent) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.7)
    }
}

// MARK: - ARKit path

extension CameraTracker: ARSessionDelegate {
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard running, shouldProcess(frame.timestamp) else { return }
        let ki = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let k = CameraIntrinsics(fx: Double(ki[0][0]), fy: Double(ki[1][1]), cx: Double(ki[2][0]), cy: Double(ki[2][1]),
                                 width: Double(res.width), height: Double(res.height))
        var head: Pose?
        if let face = frame.anchors.compactMap({ $0 as? ARFaceAnchor }).first, face.isTracked {
            // Head centre sits ~3.5 cm behind the face anchor origin.
            let world = simd_mul(face.transform, simd_float4x4(translation: SIMD3<Float>(0, 0.01, -0.035)))
            let inCam = simd_mul(frame.camera.transform.inverse, world)
            head = Self.cvPose(fromARCamera: inCam)
        }
        process(pixelBuffer: frame.capturedImage, timestamp: frame.timestamp, intrinsics: k, arHead: head)
    }

    /// ARKit camera space (x right, y up, z back) -> CV camera space (x right, y down, z forward).
    static func cvPose(fromARCamera m: simd_float4x4) -> Pose {
        let c0 = m.columns.0, c1 = m.columns.1, c2 = m.columns.2, c3 = m.columns.3
        func cv(_ v: SIMD4<Float>) -> Vec3 { Vec3(Double(v.x), -Double(v.y), -Double(v.z)) }
        let rot = Mat3(columns: cv(c0), cv(c1), cv(c2)).orthonormalized
        return Pose(rotation: rot, translation: cv(c3))
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        NSLog("ARSession failed: \(error.localizedDescription)")
    }
}

extension simd_float4x4 {
    init(translation t: SIMD3<Float>) {
        self = matrix_identity_float4x4
        columns.3 = SIMD4<Float>(t.x, t.y, t.z, 1)
    }
}

// MARK: - AVFoundation (Vision fallback) path

extension CameraTracker: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let ts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard running, shouldProcess(ts), let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let w = Double(CVPixelBufferGetWidth(pb)), h = Double(CVPixelBufferGetHeight(pb))
        var k = fallbackIntrinsics ?? CameraIntrinsics.fromFieldOfView(60, width: w, height: h)
        if let att = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
           att.count >= MemoryLayout<matrix_float3x3>.size {
            let m = att.withUnsafeBytes { $0.load(as: matrix_float3x3.self) }
            k = CameraIntrinsics(fx: Double(m[0][0]), fy: Double(m[1][1]), cx: Double(m[2][0]), cy: Double(m[2][1]), width: w, height: h)
        }
        if k.width != w { // scale estimate to the buffer size
            let s = w / k.width
            k = CameraIntrinsics(fx: k.fx * s, fy: k.fy * s, cx: k.cx * s, cy: k.cy * s, width: w, height: h)
        }
        process(pixelBuffer: pb, timestamp: ts, intrinsics: k, arHead: nil)
    }
}
