import AVFoundation
import CoreML
import TennisCore
import Vision

/// Lượt 2: xem hình trong từng pha để tìm đường bóng và tư thế. Chạy hoàn toàn trên máy.
final class RallyAnalyzer {
    private let session: Session
    private let camera: CameraModel?
    /// Mọi lần nhận tư thế đều hỏng: thường do iOS không cho dùng chip đồ hoạ khi app chạy nền.
    private(set) var posesFailed = false

    init(session: Session) {
        self.session = session
        camera = session.calibration?.camera
    }

    /// Dò bóng trong một đoạn video, chưa cần biết pha bắt đầu và kết thúc ở đâu.
    static func scan(_ session: Session, _ part: ClosedRange<Double>, hits: [Double], progress: @escaping @Sendable (Double) -> Void) async throws -> (shots: [Shot], cues: [Shot]) {
        let asset = AVURLAsset(url: session.videoURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw AppError.noVideo }
        let (fps, size, transform) = try await track.load(.nominalFrameRate, .naturalSize, .preferredTransform)
        let analyzer = RallyAnalyzer(session: session)
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: part.lowerBound, preferredTimescale: 600),
                                       end: CMTime(seconds: part.upperBound, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: pixelSettings(size))
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AppError.reader("định dạng hình lạ") }
        reader.add(output)
        guard reader.startReading() else { throw AppError.reader(reader.error?.localizedDescription ?? "") }
        var tracker: BallTracker?
        var tracked = CGSize.zero, count = 0
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            autoreleasepool {
                if let pixels = CMSampleBufferGetImageBuffer(buffer) {
                    analyzer.followBall(pixels, time, &tracker, &tracked, fps: Double(fps), isUpright: orientation(transform) == .up)
                }
            }
            count += 1
            if count % 30 == 0 { progress(min(1, max(0, (time - part.lowerBound) / max(part.upperBound - part.lowerBound, 1)))) }
        }
        if reader.status == .failed { throw AppError.reader(reader.error?.localizedDescription ?? "") }
        return analyzer.shots(tracker, tracked, orientation(transform), hits: hits)
    }

    private func shots(_ tracker: BallTracker?, _ size: CGSize, _ orientation: CGImagePropertyOrientation, hits: [Double]) -> (shots: [Shot], cues: [Shot]) {
        var tracker = tracker
        let arcs = (tracker?.finish() ?? []).map { arc in arc.map { point -> TrackPoint in
            let p = Self.rotate(point.position, orientation, size)
            return TrackPoint(time: point.time, position: Point2(p.x * session.videoWidth, p.y * session.videoHeight))
        } }
        let builder = ShotBuilder(camera: camera, imageWidth: session.videoWidth)
        return (builder.build(arcs: arcs, hits: hits), builder.cues(arcs: arcs))
    }

    private static func pixelSettings(_ size: CGSize) -> [String: Any] {
        var settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        let shrink = 1920 / max(size.width, size.height)
        if shrink < 1 {   // Video 4K: thu về 1080p cho nhanh.
            settings[kCVPixelBufferWidthKey as String] = Int(size.width * shrink / 2) * 2
            settings[kCVPixelBufferHeightKey as String] = Int(size.height * shrink / 2) * 2
        }
        return settings
    }

    /// `known`: đường bóng đã dò lúc cắt pha, khỏi dò lại.
    func analyze(_ rally: Rally, known: [Shot]? = nil, players: inout [Player], progress: (Double) -> Void) async throws -> RallyAnalysis {
        let asset = AVURLAsset(url: session.videoURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw AppError.noVideo }
        let (transform, fps) = try await track.load(.preferredTransform, .nominalFrameRate)
        let size = try await track.load(.naturalSize)
        let orientation = Self.orientation(transform)

        let bodyPose = VNDetectHumanBodyPoseRequest()
        // Ưu tiên chip Neural Engine: chạy được cả khi app ở nền và ít nóng máy hơn.
        if let devices = try? bodyPose.supportedComputeStageDevices[.main],
           let engine = devices.first(where: { if case .neuralEngine = $0 { return true } else { return false } }) {
            bodyPose.setComputeDevice(engine, for: .main)
        }
        var tried = 0, worked = 0

        var tracker: BallTracker?
        var tracked = CGSize.zero
        // Đã biết đường bóng thì chỉ xem tư thế ở những cú do người gần máy đánh: đỡ giải mã hình và nhận tư thế ở phần còn lại.
        let expected = known.map { SwingAnalyzer.contacts(hits: rally.hits, shots: $0) } ?? rally.hits
        var poses: [[PoseFrame]] = []
        var lastPose = -1.0
        let wholeRally = known == nil || expected.isEmpty && rally.hits.isEmpty
        for window in wholeRally ? [rally.start...rally.end] : Self.windows(expected, in: rally) {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: window.lowerBound, preferredTimescale: 600),
                                           end: CMTime(seconds: window.upperBound, preferredTimescale: 600))
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: Self.pixelSettings(size))
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw AppError.reader("định dạng hình lạ") }
            reader.add(output)
            guard reader.startReading() else { throw AppError.reader(reader.error?.localizedDescription ?? "") }
            while let buffer = output.copyNextSampleBuffer() {
                if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
                let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                // Tư thế chỉ cần quanh lúc đánh, tối đa 30 hình/giây, để đỡ nóng máy.
                let wantsPose = time - lastPose > 0.03 && (expected.isEmpty && rally.hits.isEmpty || expected.contains { time > $0 - 0.6 && time < $0 + 0.75 })
                autoreleasepool {
                    let handler = VNImageRequestHandler(cmSampleBuffer: buffer, orientation: orientation, options: [:])
                    if known == nil, let pixels = CMSampleBufferGetImageBuffer(buffer) { followBall(pixels, time, &tracker, &tracked, fps: Double(fps), isUpright: orientation == .up) }
                    // Nhận tư thế hỏng (ví dụ trên máy ảo) thì vẫn giữ phần đường bóng.
                    if wantsPose { tried += 1 }
                    if wantsPose, (try? handler.perform([bodyPose])) != nil {
                        worked += 1
                        lastPose = time
                        let nearHit = expected.isEmpty || expected.contains { abs($0 - time) < 0.1 }
                        poses.append(people(bodyPose.results ?? [], time: time,
                                            image: nearHit ? CMSampleBufferGetImageBuffer(buffer) : nil, orientation: orientation))
                    }
                }
                progress(min(1, max(0, (time - rally.start) / max(rally.duration, 0.1))))
            }
            if reader.status == .failed { throw AppError.reader(reader.error?.localizedDescription ?? "") }
        }

        posesFailed = tried > 0 && worked == 0

        let shots = known ?? shots(tracker, tracked, orientation, hits: rally.hits).shots
        let tracks = PlayerFinder.tracks(poses), analyzer = SwingAnalyzer(rightHanded: session.rightHanded)
        // Không có tiếng bóng thì đoán lúc chạm bóng từ nhịp vung tay.
        let contacts = SwingAnalyzer.contacts(hits: rally.hits, shots: shots)
        let hits = contacts.isEmpty && rally.hits.isEmpty ? tracks.flatMap { analyzer.swingTimes(frames: $0) }.sorted() : contacts
        let swings = PlayerFinder.swings(tracks: tracks, hits: hits, analyzer: analyzer,
                                         camera: camera, players: &players)
        return RallyAnalysis(shots: shots, swings: swings)
    }

    private static func windows(_ contacts: [Double], in rally: Rally) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for t in contacts.sorted() {
            let start = max(rally.start, t - 0.6), end = min(rally.end, t + 0.75)
            guard end > start else { continue }
            if let last = result.last, start < last.upperBound + 0.3 { result[result.count - 1] = last.lowerBound...max(last.upperBound, end) } else { result.append(start...end) }
        }
        return result
    }

    private func followBall(_ pixels: CVPixelBuffer, _ time: Double, _ tracker: inout BallTracker?, _ size: inout CGSize, fps: Double, isUpright: Bool) {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return }
        let w = CVPixelBufferGetWidthOfPlane(pixels, 0), h = CVPixelBufferGetHeightOfPlane(pixels, 0)
        if tracker == nil {
            var settings = BallTracker.Settings()
            settings.gap = max(1, Int((fps * 0.05).rounded()))
            settings.frameRate = fps > 1 ? fps : 60
            if isUpright, var court = session.calibration {
                // Sân tính theo cỡ video gốc, còn khung hình ở đây có thể đã thu nhỏ.
                let sx = Double(w) / max(1, session.videoWidth), sy = Double(h) / max(1, session.videoHeight)
                court.imagePoints = court.imagePoints.map { Point2($0.x * sx, $0.y * sy) }
                court.imageWidth = Double(w); court.imageHeight = Double(h)
                settings.groundFrom = court.imagePoints.suffix(2).map(\.y).min()
                settings.camera = court.camera
            }
            tracker = BallTracker(width: w, height: h, settings: settings)
            size = CGSize(width: w, height: h)
        }
        tracker?.add(luma: base.assumingMemoryBound(to: UInt8.self), stride: CVPixelBufferGetBytesPerRowOfPlane(pixels, 0), time: time)
    }

    /// Điểm trên khung hình gốc -> toạ độ 0...1 trên hình đã xoay đúng chiều, gốc trên trái.
    private static func rotate(_ p: Point2, _ o: CGImagePropertyOrientation, _ size: CGSize) -> Point2 {
        let x = p.x / max(size.width, 1), y = p.y / max(size.height, 1)
        switch o {
        case .right: return Point2(1 - y, x)
        case .left: return Point2(y, 1 - x)
        case .down: return Point2(1 - x, 1 - y)
        default: return Point2(x, y)
        }
    }

    /// Vision dùng toạ độ 0...1, gốc dưới trái.
    private func upright(_ x: Double, _ y: Double) -> Point2 {
        Point2(x * session.videoWidth, (1 - y) * session.videoHeight)
    }

    private static let joints: [(VNHumanBodyPoseObservation.JointName, BodyJoint)] = [
        (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder), (.leftElbow, .leftElbow), (.rightElbow, .rightElbow),
        (.leftWrist, .leftWrist), (.rightWrist, .rightWrist), (.leftHip, .leftHip), (.rightHip, .rightHip),
        (.leftKnee, .leftKnee), (.rightKnee, .rightKnee), (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle),
    ]

    private func people(_ results: [VNHumanBodyPoseObservation], time: Double, image: CVPixelBuffer?,
                        orientation: CGImagePropertyOrientation) -> [PoseFrame] {
        var found: [PoseFrame] = results.compactMap { body in
            guard let points = try? body.recognizedPoints(.all) else { return nil }
            var joints: [BodyJoint: Point2] = [:]
            for (name, joint) in Self.joints {
                if let p = points[name], p.confidence > 0.3 { joints[joint] = upright(p.location.x, p.location.y) }
            }
            return joints.count >= 6 ? PoseFrame(time: time, joints: joints) : nil
        }
        if let camera {
            // Chỉ giữ người đang ở nửa sân gần máy.
            found = found.filter { f in
                guard let foot = f.joints[.leftAnkle] ?? f.joints[.rightAnkle], let spot = camera.ground(foot) else { return false }
                return spot.y < Court.netY && spot.y > -7 && abs(spot.x) < 9
            }
        } else {
            let biggest = found.map(torso).max() ?? 0
            found = found.filter { torso($0) > biggest * 0.45 }
        }
        if let image {
            for i in found.indices { found[i].shirt = shirt(found[i], in: image, orientation) }
        }
        return found
    }

    private func torso(_ f: PoseFrame) -> Double {
        guard let s = f.joints[.leftShoulder] ?? f.joints[.rightShoulder],
              let h = f.joints[.leftHip] ?? f.joints[.rightHip] else { return 0 }
        return abs(h.y - s.y)
    }

    /// Màu trung bình ở ngực áo, đọc thẳng từ điểm ảnh YCbCr bằng CPU.
    private func shirt(_ f: PoseFrame, in image: CVPixelBuffer, _ o: CGImagePropertyOrientation) -> [Double]? {
        let corners = [BodyJoint.leftShoulder, .rightShoulder, .leftHip, .rightHip].compactMap { f.joints[$0] }
        guard corners.count == 4, CVPixelBufferGetPlaneCount(image) == 2 else { return nil }
        let cx = corners.map(\.x).reduce(0, +) / 4, height = torso(f)
        let top = min(corners[0].y, corners[1].y)
        let w = max(4, height * 0.3), h = max(4, height * 0.5)
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(image, 0)?.assumingMemoryBound(to: UInt8.self),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(image, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let iw = CVPixelBufferGetWidth(image), ih = CVPixelBufferGetHeight(image)
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(image, 0), cRow = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
        var y = 0.0, cb = 0.0, cr = 0.0, n = 0.0
        for i in 0..<10 {
            for j in 0..<10 {
                // Hình đúng chiều (0...1) -> khung hình gốc.
                let u = (cx - w / 2 + w * (Double(i) + 0.5) / 10) / session.videoWidth
                let v = (top + height * 0.2 + h * (Double(j) + 0.5) / 10) / session.videoHeight
                let raw: Point2
                switch o {
                case .right: raw = Point2(v, 1 - u)
                case .left: raw = Point2(1 - v, u)
                case .down: raw = Point2(1 - u, 1 - v)
                default: raw = Point2(u, v)
                }
                let px = Int(raw.x * Double(iw)), py = Int(raw.y * Double(ih))
                guard px >= 0, py >= 0, px < iw, py < ih else { continue }
                y += Double(yBase[py * yRow + px])
                cb += Double(cBase[py / 2 * cRow + px / 2 * 2])
                cr += Double(cBase[py / 2 * cRow + px / 2 * 2 + 1])
                n += 1
            }
        }
        guard n > 20 else { return nil }
        // BT.709, dải 16...235.
        let l = (y / n - 16) * 1.164, b = cb / n - 128, r = cr / n - 128
        return [l + 1.793 * r, l - 0.213 * b - 0.533 * r, l + 2.112 * b].map { min(1, max(0, $0 / 255)) }
    }

    static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        if t.b > 0.5 { return .right }
        if t.b < -0.5 { return .left }
        return t.a < 0 ? .down : .up
    }
}
