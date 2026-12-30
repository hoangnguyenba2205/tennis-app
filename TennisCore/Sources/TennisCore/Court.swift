import Foundation

/// Kích thước sân theo luật ITF, tính bằng mét.
/// Gốc ở giữa vạch cuối sân phía gần máy quay: x sang phải, y ra xa, z lên trên.
public enum Court {
    public static let length = 23.77
    public static let netY = length / 2
    public static let singlesHalf = 8.23 / 2
    public static let doublesHalf = 10.97 / 2
    public static let serviceFromNet = 6.40
    public static let netCentre = 0.914
    public static let netPost = 1.07

    public static func netHeight(atX x: Double) -> Double {
        let ratio = min(1, abs(x) / (doublesHalf + 0.914))
        return netCentre + (netPost - netCentre) * ratio
    }
}

/// Bốn điểm người dùng chạm lên hình để app biết sân nằm ở đâu.
/// Thứ tự: gần trái, gần phải, xa phải, xa trái.
public enum CalibrationPreset: String, Codable, CaseIterable, Sendable {
    case singles, doubles, serviceToBaseline

    public var worldPoints: [Point2] {
        let half = self == .doubles ? Court.doublesHalf : Court.singlesHalf
        let near = self == .serviceToBaseline ? Court.netY - Court.serviceFromNet : 0
        return [Point2(-half, near), Point2(half, near), Point2(half, Court.length), Point2(-half, Court.length)]
    }
}

public struct CourtCalibration: Codable, Hashable, Sendable {
    public var preset: CalibrationPreset
    /// Toạ độ pixel, gốc trên trái.
    public var imagePoints: [Point2]
    public var imageWidth: Double
    public var imageHeight: Double

    public init(preset: CalibrationPreset, imagePoints: [Point2], imageWidth: Double, imageHeight: Double) {
        self.preset = preset
        self.imagePoints = imagePoints
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }

    public var camera: CameraModel? { CameraModel(calibration: self) }
}

/// Máy quay suy ra từ 4 điểm trên mặt sân, giả định tâm ảnh là tâm quang học và ống kính không méo.
public struct CameraModel: Sendable {
    /// Ma trận chiếu 3x4, mỗi hàng là (Vec3, hằng số).
    let rows: [(Vec3, Double)]
    let homography: [Double]
    public let focalLength: Double
    /// Vị trí máy quay trên hệ toạ độ sân.
    public let position: Vec3

    public init?(calibration c: CourtCalibration) {
        let world = c.preset.worldPoints
        guard c.imagePoints.count == 4 else { return nil }
        let cx = c.imageWidth / 2, cy = c.imageHeight / 2
        // Dời gốc về tâm ảnh và chia tỉ lệ cho ổn định số.
        let scale = c.imageWidth
        var a: [[Double]] = [], b: [Double] = []
        for (w, p) in zip(world, c.imagePoints) {
            let u = (p.x - cx) / scale, v = (p.y - cy) / scale
            a.append([w.x, w.y, 1, 0, 0, 0, -u * w.x, -u * w.y]); b.append(u)
            a.append([0, 0, 0, w.x, w.y, 1, -v * w.x, -v * w.y]); b.append(v)
        }
        guard let h = solve(a, b) else { return nil }
        let h1 = Vec3(h[0], h[3], h[6]), h2 = Vec3(h[1], h[4], h[7]), h3 = Vec3(h[2], h[5], 1)

        // Hai trục sân vuông góc và cùng đơn vị, từ đó suy ra tiêu cự.
        let a1 = h1.x * h2.x + h1.y * h2.y, b1 = h1.z * h2.z
        let a2 = h1.x * h1.x + h1.y * h1.y - h2.x * h2.x - h2.y * h2.y, b2 = h1.z * h1.z - h2.z * h2.z
        let w = -(a1 * b1 + a2 * b2) / (a1 * a1 + a2 * a2)
        guard w.isFinite, w > 0 else { return nil }
        let f = (1 / w).squareRoot()
        // Điện thoại nằm trong khoảng này; ngoài khoảng là chạm sai điểm.
        guard f > 0.3, f < 5 else { return nil }

        func unproject(_ v: Vec3) -> Vec3 { Vec3(v.x / f, v.y / f, v.z) }
        var r1 = unproject(h1), r2 = unproject(h2), t = unproject(h3)
        let norm = 2 / (r1.length + r2.length)
        r1 = r1 * norm; r2 = r2 * norm; t = t * norm
        if t.z + r2.z * Court.length < 0 { r1 = r1 * -1; r2 = r2 * -1; t = t * -1 }
        r1 = r1 * (1 / r1.length)
        r2 = r2 - r1 * r1.dot(r2)
        r2 = r2 * (1 / r2.length)
        let r3 = r1.cross(r2)

        let fp = f * scale
        func row(_ x: Double, _ y: Double, _ z: Double, _ tt: Double) -> (Vec3, Double) { (Vec3(x, y, z), tt) }
        let R = [row(r1.x, r2.x, r3.x, t.x), row(r1.y, r2.y, r3.y, t.y), row(r1.z, r2.z, r3.z, t.z)]
        rows = [
            (R[0].0 * fp + R[2].0 * cx, R[0].1 * fp + R[2].1 * cx),
            (R[1].0 * fp + R[2].0 * cy, R[1].1 * fp + R[2].1 * cy),
            R[2],
        ]
        focalLength = fp
        position = Vec3(-r1.dot(t), -r2.dot(t), -r3.dot(t))
        guard position.z > 0.2 else { return nil }
        homography = [h[0] * scale + cx * h[6], h[1] * scale + cx * h[7], h[2] * scale + cx,
                      h[3] * scale + cy * h[6], h[4] * scale + cy * h[7], h[5] * scale + cy,
                      h[6], h[7], 1]
    }

    public func project(_ p: Vec3) -> Point2? {
        let d = rows[2].0.dot(p) + rows[2].1
        guard d > 0.05 else { return nil }
        return Point2((rows[0].0.dot(p) + rows[0].1) / d, (rows[1].0.dot(p) + rows[1].1) / d)
    }

    func depth(_ p: Vec3) -> Double { rows[2].0.dot(p) + rows[2].1 }

    /// Tia từ máy quay qua điểm ảnh có đi qua khối hộp này không.
    func sees(_ p: Point2, x: ClosedRange<Double>, y: ClosedRange<Double>, z: ClosedRange<Double>) -> Bool {
        var d = (rows[0].0 - rows[2].0 * p.x).cross(rows[1].0 - rows[2].0 * p.y)
        if rows[2].0.dot(d) < 0 { d = d * -1 }
        var near = 0.0, far = Double.infinity
        for (o, v, r) in [(position.x, d.x, x), (position.y, d.y, y), (position.z, d.z, z)] {
            if abs(v) < 1e-12 { if !r.contains(o) { return false }; continue }
            let a = (r.lowerBound - o) / v, b = (r.upperBound - o) / v
            near = max(near, min(a, b)); far = min(far, max(a, b))
        }
        return near <= far
    }

    /// Điểm ảnh -> vị trí trên mặt sân. Chỉ đúng khi bóng đang chạm đất.
    public func ground(_ p: Point2) -> Point2? {
        let h = homography
        let a = [[h[0] - p.x * h[6], h[1] - p.x * h[7]], [h[3] - p.y * h[6], h[4] - p.y * h[7]]]
        guard let s = solve(a, [p.x - h[2], p.y - h[5]]),
              depth(Vec3(s[0], s[1], 0)) > 0 else { return nil }
        return Point2(s[0], s[1])
    }
}
