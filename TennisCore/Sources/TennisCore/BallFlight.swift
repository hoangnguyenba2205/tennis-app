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
    /// Gia tốc ngang do xoáy, m/s². Giao bóng cắt lệch hẳn sang bên.
    public var side = 0.0
    /// Sai lệch trung bình khi chiếu ngược lại lên ảnh, tính bằng pixel.
    public let error: Double

    static let gravity = Vec3(0, 0, -9.81)
    /// 0,5 * mật độ khí * Cd(0,55) * tiết diện / khối lượng bóng.
    static let drag = 0.0203

    static func step(_ p: inout Vec3, _ v: inout Vec3, _ dt: Double, spin: Double = 0, side: Double = 0) {
        func acc(_ v: Vec3) -> Vec3 { gravity - v * (drag * v.length) + Vec3(side, 0, spin) }
        let mid = v + acc(v) * (dt / 2)
        p = p + mid * dt
        v = v + acc(mid) * dt
    }

    public func position(at time: Double) -> Vec3 {
        var p = p0, v = v0
        var left = time - t0
        while abs(left) > 1e-9 {
            let dt = max(-0.005, min(0.005, left))
            Self.step(&p, &v, dt, spin: spin, side: side)
            left -= dt
        }
        return p
    }

    /// Vị trí ở nhiều thời điểm, tính nối tiếp nên nhanh hơn hẳn gọi `position` từng lần. `times` xếp tăng dần.
    func positions(at times: [Double]) -> [Vec3] {
        var result = [Vec3](repeating: p0, count: times.count)
        func run(_ order: [Int], _ sign: Double) {
            var p = p0, v = v0, now = t0
            for i in order {
                while (times[i] - now) * sign > 1e-9 {
                    let dt = sign * min(0.01, abs(times[i] - now))
                    Self.step(&p, &v, dt, spin: spin, side: side)
                    now += dt
                }
                result[i] = p
            }
        }
        run(times.indices.filter { times[$0] >= t0 }, 1)
        run(times.indices.filter { times[$0] < t0 }.reversed(), -1)
        return result
    }

    public func velocity(at time: Double) -> Vec3 {
        (position(at: time + 0.005) - position(at: time - 0.005)) * 100
    }

    /// Điều biết trước về cú đánh: lúc `time`, toạ độ `axis` (0 ngang, 1 dọc sân, 2 cao) vào khoảng `value`, lệch thường `spread` mét.
    struct Hint { var time: Double, axis: Int, value: Double, spread: Double }

    /// Khớp có dùng điều biết trước. Một máy quay khó phân biệt bóng xa nhanh với bóng gần chậm;
    /// biết người đánh đứng quanh vạch cuối sân và chạm bóng ở tầm hông thì hết mơ hồ.
    /// `forward`: hướng ra xa máy. `cost`: tổng bình phương sai lệch, gồm cả phần lệch khỏi điều biết trước, chia theo `noise` pixel.
    static func fit(_ points: ArraySlice<TrackPoint>, camera: CameraModel, forward: Bool, hints: [Hint],
                    spin expected: (value: Double, spread: Double), side sideSpread: Double,
                    speed usual: (value: Double, spread: Double), noise: Double) -> (flight: BallFlight, cost: Double)? {
        guard points.count >= 4, let first = points.first, let last = points.last else { return nil }
        // Tối đa khoảng 20 điểm: đủ chính xác và nhanh.
        let every = max(1, points.count / 20)
        var used = stride(from: points.startIndex, to: points.endIndex, by: every).map { points[$0] }
        if used[used.count - 1].time < last.time { used.append(last) }
        let gain = (Double(points.count) / Double(used.count)).squareRoot() / noise
        let marks = hints.sorted { $0.time < $1.time }
        let times = used.map(\.time), markTimes = marks.map(\.time), t0 = first.time

        /// Độ lệch của từng điểm, và chi phí với điểm lệch xa bị ghìm bớt.
        func judge(_ q: [Double]) -> (places: [Vec3], marks: [Vec3], cost: Double, pixels: Double)? {
            var f = BallFlight(t0: t0, p0: Vec3(q[0], q[1], q[2]), v0: Vec3(q[3], q[4], q[5]), spin: q[6], error: 0)
            f.side = q[7]
            guard f.v0.length < 100, f.p0.length < 100 else { return nil }
            let places = f.positions(at: times), at = f.positions(at: markTimes)
            var cost = 0.0, pixels = 0.0
            for (p, u) in zip(places, used) {
                guard camera.depth(p) > 0.3, let s = camera.project(p) else { return nil }
                let e = s.distance(to: u.position)
                pixels += e * e
                let r = e * gain
                cost += r < 5 * gain ? r * r : (10 * r - 25 * gain) * gain
            }
            for (p, m) in zip(at, marks) { cost += pow(([p.x, p.y, p.z][m.axis] - m.value) / m.spread, 2) }
            cost += pow((q[6] - expected.value) / expected.spread, 2) + pow(q[7] / sideSpread, 2) + pow((f.v0.length - usual.value) / usual.spread, 2)
            return (places, at, cost, pixels)
        }

        var best: (q: [Double], cost: Double, pixels: Double)?
        let depthHint = marks.first { $0.axis == 1 }?.value ?? (forward ? 0 : Court.length), heightHint = marks.first { $0.axis == 2 }?.value ?? 1
        for speed in [18.0, 34] {
            // Bắt đầu từ đường thẳng qua điểm đầu ở độ sâu đã đoán.
            var q = [0, depthHint, heightHint, 0, forward ? speed : -speed, 2, expected.value, 0]
            guard var now = judge(q) else { continue }
            var damping = 1e-2
            for _ in 0..<25 {
                var m = [[Double]](repeating: [Double](repeating: 0, count: 8), count: 8), r = [Double](repeating: 0, count: 8)
                func add(_ d: Vec3, _ t: Double, _ value: Double, _ w: Double) {
                    // Đạo hàm gần đúng (bỏ qua lực cản); độ lệch thì tính đủ nên vẫn hội tụ về đúng chỗ.
                    let row = [d.x, d.y, d.z, d.x * t, d.y * t, d.z * t, d.z * t * t / 2, d.x * t * t / 2]
                    for i in 0..<8 where row[i] != 0 {
                        r[i] += w * row[i] * value
                        for j in 0..<8 { m[i][j] += w * row[i] * row[j] }
                    }
                }
                for (i, p) in now.places.enumerated() {
                    let depth = camera.depth(p), s = camera.project(p) ?? used[i].position
                    let e = s.distance(to: used[i].position), w = e < 5 ? 1 : 5 / e, t = times[i] - t0
                    add((camera.rows[0].0 - camera.rows[2].0 * s.x) * (gain / depth), t, (used[i].position.x - s.x) * gain, w)
                    add((camera.rows[1].0 - camera.rows[2].0 * s.y) * (gain / depth), t, (used[i].position.y - s.y) * gain, w)
                }
                for (p, k) in zip(now.marks, marks) {
                    let axis = [Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1)][k.axis]
                    add(axis * (1 / k.spread), k.time - t0, (k.value - axis.dot(p)) / k.spread, 1)
                }
                m[6][6] += 1 / pow(expected.spread, 2); r[6] += (expected.value - q[6]) / pow(expected.spread, 2)
                m[7][7] += 1 / pow(sideSpread, 2); r[7] -= q[7] / pow(sideSpread, 2)
                let v = Vec3(q[3], q[4], q[5]), long = max(v.length, 1), way = [v.x / long, v.y / long, v.z / long]
                for i in 0..<3 {
                    r[3 + i] += way[i] * (usual.value - long) / pow(usual.spread, 2)
                    for j in 0..<3 { m[3 + i][3 + j] += way[i] * way[j] / pow(usual.spread, 2) }
                }
                var moved = false
                for _ in 0..<6 {
                    var a = m
                    for i in 0..<8 { a[i][i] *= 1 + damping }
                    guard let d = solve(a, r) else { break }
                    let next = zip(q, d).map { $0 + $1 }
                    if let new = judge(next), new.cost < now.cost {
                        moved = now.cost - new.cost > 1e-3 * now.cost
                        q = next; now = new
                        damping = max(1e-6, damping / 5)
                        break
                    }
                    damping *= 6
                }
                if !moved { break }
            }
            if now.cost < best?.cost ?? .infinity { best = (q, now.cost, now.pixels) }
        }
        guard let best else { return nil }
        let q = best.q
        var flight = BallFlight(t0: t0, p0: Vec3(q[0], q[1], q[2]), v0: Vec3(q[3], q[4], q[5]), spin: q[6], error: (best.pixels / Double(used.count)).squareRoot())
        flight.side = q[7]
        return (flight, best.cost)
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
