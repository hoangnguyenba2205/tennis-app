import Foundation

/// Theo dõi bóng ngay trong lúc quay. Mỗi giây hỏi một lần, phần tính nặng làm trên bản chụp ở hàng đợi khác.
public struct LiveWatcher {
    private var tracker: BallTracker
    private let camera: CameraModel, imageWidth: Double

    /// `calibration` phải theo đúng cỡ khung hình đưa vào.
    public init?(calibration: CourtCalibration, frameRate: Double) {
        guard let camera = calibration.camera else { return nil }
        self.camera = camera
        imageWidth = calibration.imageWidth
        var settings = BallTracker.Settings()
        settings.gap = max(1, Int((frameRate * 0.05).rounded()))
        settings.frameRate = frameRate
        settings.groundFrom = calibration.imagePoints.suffix(2).map(\.y).min()
        settings.camera = camera
        tracker = BallTracker(width: Int(calibration.imageWidth), height: Int(calibration.imageHeight), settings: settings)
    }

    public mutating func add(luma: UnsafePointer<UInt8>, stride: Int, time: Double) { tracker.add(luma: luma, stride: stride, time: time) }
    package mutating func add(candidates: [BallTracker.Candidate]?, time: Double) { tracker.add(candidates: candidates, time: time) }

    public mutating func forget(before time: Double) { tracker.forget(before: time) }

    /// Việc tính các cú đánh thấy được từ `since` tới lúc chụp.
    public func pending(since: Double) -> Pending { Pending(tracker: tracker.snapshot(), camera: camera, imageWidth: imageWidth, since: since) }

    public struct Pending: @unchecked Sendable {   // bản chép riêng, không ai khác đụng vào
        var tracker: BallTracker
        let camera: CameraModel, imageWidth: Double, since: Double
        public func strokes(hits: [Double]) -> [SeenStroke] {
            var t = tracker
            let arcs = t.finish().filter { $0[0].time >= since }
            return ShotBuilder(camera: camera, imageWidth: imageWidth).build(arcs: arcs, hits: hits).compactMap { SeenStroke($0, camera: camera) }
        }
    }
}
