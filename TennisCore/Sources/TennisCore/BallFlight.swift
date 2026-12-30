import Foundation

public struct TrackPoint: Codable, Hashable, Sendable {
    public var time: Double
    /// Pixel, gốc trên trái.
    public var position: Point2
    public init(time: Double, position: Point2) {
        self.time = time
        self.position = position
    }
}

/// Đường bay 3D khớp với các điểm ảnh. Có tính lực cản không khí;
/// độ xoáy được gộp thành một gia tốc thẳng đứng, chỉ đủ để phân loại chứ không ra vòng/phút.
public struct BallFlight: Sendable {
    public let t0: Double
    public let p0: Vec3
    public let v0: Vec3
    /// Gia tốc dọc do xoáy, m/s². Âm: xoáy lên (bóng cắm xuống). Dương: bóng cắt (bóng bay bổng).
    public let spin: Double
    /// Sai lệch trung bình khi chiếu ngược lại lên ảnh, tính bằng pixel.
    public let error: Double

    static let gravity = Vec3(0, 0, -9.81)
    /// 0,5 * mật độ khí * Cd(0,55) * tiết diện / khối lượng bóng.
    static let drag = 0.0203

    static func step(_ p: inout Vec3, _ v: inout Vec3, _ dt: Double, spin: Double = 0) {
        func acc(_ v: Vec3) -> Vec3 { gravity - v * (drag * v.length) + Vec3(0, 0, spin) }
        let mid = v + acc(v) * (dt / 2)
        p = p + mid * dt
        v = v + acc(mid) * dt
    }

    public func position(at time: Double) -> Vec3 {
        var p = p0, v = v0
        var left = time - t0
        while abs(left) > 1e-9 {
            let dt = max(-0.005, min(0.005, left))
            Self.step(&p, &v, dt, spin: spin)
            left -= dt
        }
        return p
    }

    /// Khớp bằng bình phương tối thiểu tuyến tính, lặp để bù lực cản.
    /// `landing` là thời điểm và vị trí nảy nếu đã biết.
    public static func fit(_ points: [TrackPoint], camera: CameraModel,
                           landing: (time: Double, spot: Point2)? = nil) -> BallFlight? {
        guard points.count >= 5, let first = points.first, let last = points.last,
              last.time - first.time > 0.1 else { return nil }
        let t0 = first.time
        var offsets = [Vec3](repeating: Vec3(0, 0, 0), count: points.count)
        var landingOffset = Vec3(0, 0, 0)
        var weights = [Double](repeating: 1, count: points.count)
        var p0 = Vec3(0, 0, 0), v0 = Vec3(0, 0, 0), spin = 0.0

        for _ in 0..<12 {
            var m = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 7)
            var r = [Double](repeating: 0, count: 7)
            func add(_ row: [Double], _ value: Double) {
                for i in 0..<7 {
                    r[i] += row[i] * value
                    for j in 0..<7 { m[i][j] += row[i] * row[j] }
                }
            }
            for (i, point) in points.enumerated() {
                let t = point.time - t0
                let known = gravity * (0.5 * t * t) + offsets[i]
                for (axis, value) in [(0, point.position.x), (1, point.position.y)] {
                    let c = (camera.rows[2].0 * value - camera.rows[axis].0) * weights[i]
                    let k = (camera.rows[2].1 * value - camera.rows[axis].1) * weights[i]
                    add([c.x, c.y, c.z, c.x * t, c.y * t, c.z * t, c.z * t * t / 2], -k - c.dot(known))
                }
            }
            // Không biết điểm nảy thì không tách được xoáy khỏi độ xa, nên giữ xoáy bằng 0.
            add([0, 0, 0, 0, 0, 0, landing == nil ? 1e4 : 0.25], 0)
            if let landing {
                let t = landing.time - t0
                let target = Vec3(landing.spot.x, landing.spot.y, 0.033) - gravity * (0.5 * t * t) - landingOffset
                let w = 50.0
                add([w, 0, 0, w * t, 0, 0, 0], w * target.x)
                add([0, w, 0, 0, w * t, 0, 0], w * target.y)
                add([0, 0, w, 0, 0, w * t, w * t * t / 2], w * target.z)
            }
            guard let s = solve(m, r) else { return nil }
            p0 = Vec3(s[0], s[1], s[2])
            v0 = Vec3(s[3], s[4], s[5])
            spin = s[6]
            // Phân kỳ: vận tốc phi lý.
            guard v0.length < 120, abs(spin) < 40, p0.length < 200 else { return nil }

            let flight = BallFlight(t0: t0, p0: p0, v0: v0, spin: spin, error: 0)
            func dragOffset(_ time: Double) -> Vec3 {
                let t = time - t0
                return flight.position(at: time) - (p0 + v0 * t + (gravity + Vec3(0, 0, spin)) * (0.5 * t * t))
            }
            for (i, point) in points.enumerated() {
                offsets[i] = dragOffset(point.time)
                let d = camera.depth(flight.position(at: point.time))
                guard d > 0.3 else { return nil }
                weights[i] = 1 / d
            }
            if let landing { landingOffset = dragOffset(landing.time) }
        }

        let flight = BallFlight(t0: t0, p0: p0, v0: v0, spin: spin, error: 0)
        var sum = 0.0
        for point in points {
            guard let q = camera.project(flight.position(at: point.time)) else { return nil }
            sum += pow(q.distance(to: point.position), 2)
        }
        return BallFlight(t0: t0, p0: p0, v0: v0, spin: spin, error: (sum / Double(points.count)).squareRoot())
    }

    /// Kết quả có hợp lý về vật lý không. Ngang quá 9 m tính từ giữa sân là bóng của sân bên cạnh.
    func isPlausible(until end: Double, tolerance: Double) -> Bool {
        let q = position(at: end)
        return error < tolerance && v0.length > 4 && v0.length < 70
            && p0.z > -0.3 && p0.z < 6 && q.z > -0.5
            && p0.y > -8 && p0.y < Court.length + 8 && abs(p0.x) < 9 && abs(q.x) < 9 && abs(spin) < 20
    }
}
