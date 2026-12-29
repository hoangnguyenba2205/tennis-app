import AVFoundation
import CoreImage
import TennisCore
import Vision

/// Lượt 2: xem hình trong từng pha để tìm đường bóng và tư thế. Chạy hoàn toàn trên máy.
final class RallyAnalyzer {
    private let session: Session
    private let camera: CameraModel?
    private let context = CIContext(options: [.workingColorSpace: NSNull()])

    init(session: Session) {
        self.session = session
        camera = session.calibration?.camera
    }

    func analyze(_ rally: Rally, players: inout [Player], progress: (Double) -> Void) async throws -> RallyAnalysis {
        let asset = AVURLAsset(url: session.videoURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw AppError.noVideo }
        let (transform, fps) = try await track.load(.preferredTransform, .nominalFrameRate)
        let orientation = Self.orientation(transform)
        let frame = 1 / Double(max(fps, 24))

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: rally.start, preferredTimescale: 600),
                                       end: CMTime(seconds: rally.end, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AppError.reader("định dạng hình lạ") }
        reader.add(output)
        guard reader.startReading() else { throw AppError.reader(reader.error?.localizedDescription ?? "") }

        let trajectories = VNDetectTrajectoriesRequest(frameAnalysisSpacing: .zero, trajectoryLength: 6)
        // Bóng 6,7 cm: khoảng 1,5 px ở cuối sân bên kia tới hơn 10 px ở gần máy, trên hình rộng 1920.
        trajectories.objectMinimumNormalizedRadius = 1.0 / 1920
        trajectories.objectMaximumNormalizedRadius = 16.0 / 1920
        let bodyPose = VNDetectHumanBodyPoseRequest()

        var arcs: [UUID: [Int: Point2]] = [:]
        var poses: [[PoseFrame]] = []
        var lastPose = -1.0
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            // Tư thế chỉ cần quanh lúc đánh, tối đa 30 hình/giây, để đỡ nóng máy.
            let wantsPose = time - lastPose > 0.03 && rally.hits.contains { time > $0 - 0.6 && time < $0 + 0.75 }
            try autoreleasepool {
                let handler = VNImageRequestHandler(cmSampleBuffer: buffer, orientation: orientation, options: [:])
                try handler.perform([trajectories])
                for item in trajectories.results ?? [] where item.confidence > 0.7 {
                    collect(item, frame: frame, into: &arcs)
                }
                // Nhận tư thế hỏng (ví dụ trên máy ảo) thì vẫn giữ phần đường bóng.
                if wantsPose, (try? handler.perform([bodyPose])) != nil {
                    lastPose = time
                    let nearHit = rally.hits.contains { abs($0 - time) < 0.1 }
                    poses.append(people(bodyPose.results ?? [], time: time,
                                        image: nearHit ? CMSampleBufferGetImageBuffer(buffer) : nil, orientation: orientation))
                }
            }
            progress(min(1, max(0, (time - rally.start) / max(rally.duration, 0.1))))
        }
        if reader.status == .failed { throw AppError.reader(reader.error?.localizedDescription ?? "") }

        let clean = arcs.values.map { points in
            points.sorted { $0.key < $1.key }.map { TrackPoint(time: Double($0.key) * frame, position: $0.value) }
        }.filter(isBall)
        let shots = ShotBuilder(camera: camera, imageWidth: session.videoWidth).build(arcs: clean)
        let swings = PlayerFinder.swings(tracks: PlayerFinder.tracks(poses), hits: rally.hits,
                                         analyzer: SwingAnalyzer(rightHanded: session.rightHanded),
                                         camera: camera, players: &players)
        return RallyAnalysis(shots: shots, swings: swings)
    }

    /// Vision báo cùng một cung nhiều lần khi nó dài ra; gộp lại theo số thứ tự khung hình.
    private func collect(_ item: VNTrajectoryObservation, frame: Double, into arcs: inout [UUID: [Int: Point2]]) {
        let points = item.detectedPoints
        let last = Int((item.timeRange.end.seconds / frame).rounded())
        for (i, p) in points.enumerated() {
            arcs[item.uuid, default: [:]][last - (points.count - 1 - i)] = upright(p.x, p.y)
        }
    }

    /// Vision dùng toạ độ 0...1, gốc dưới trái.
    private func upright(_ x: Double, _ y: Double) -> Point2 {
        Point2(x * session.videoWidth, (1 - y) * session.videoHeight)
    }

    /// Bỏ các chuyển động không giống bóng: quá ngắn hoặc gần như đứng yên.
    private func isBall(_ arc: [TrackPoint]) -> Bool {
        guard arc.count >= 6, let a = arc.first, let b = arc.last, b.time - a.time > 0.08 else { return false }
        let ys = arc.map(\.position.y), xs = arc.map(\.position.x)
        return max(ys.max()! - ys.min()!, xs.max()! - xs.min()!) > session.videoWidth * 0.015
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
            let picture = CIImage(cvPixelBuffer: image).oriented(orientation)
            for i in found.indices { found[i].shirt = shirt(found[i], in: picture) }
        }
        return found
    }

    private func torso(_ f: PoseFrame) -> Double {
        guard let s = f.joints[.leftShoulder] ?? f.joints[.rightShoulder],
              let h = f.joints[.leftHip] ?? f.joints[.rightHip] else { return 0 }
        return abs(h.y - s.y)
    }

    private func shirt(_ f: PoseFrame, in picture: CIImage) -> [Double]? {
        let corners = [BodyJoint.leftShoulder, .rightShoulder, .leftHip, .rightHip].compactMap { f.joints[$0] }
        guard corners.count == 4 else { return nil }
        let cx = corners.map(\.x).reduce(0, +) / 4, height = torso(f)
        let top = min(corners[0].y, corners[1].y)
        let w = max(4, height * 0.3), h = max(4, height * 0.5)
        // Core Image cũng có gốc dưới trái.
        let area = CGRect(x: cx - w / 2, y: session.videoHeight - top - height * 0.2 - h, width: w, height: h)
            .offsetBy(dx: picture.extent.minX, dy: picture.extent.minY).intersection(picture.extent)
        guard !area.isEmpty, let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: picture, kCIInputExtentKey: CIVector(cgRect: area),
        ]), let average = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(average, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return pixel.prefix(3).map { Double($0) / 255 }
    }

    static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        if t.b > 0.5 { return .right }
        if t.b < -0.5 { return .left }
        return t.a < 0 ? .down : .up
    }
}
