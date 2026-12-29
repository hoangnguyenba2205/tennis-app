import Foundation

public enum NetHeightClass: String, Codable, Sendable { case low, good, high }
public enum SpinClass: String, Codable, Sendable { case topspin, flat, slice }
public enum DepthClass: String, Codable, Sendable { case short, middle, deep, out }

/// Một cú đánh: từ lúc rời vợt tới khi nảy (hoặc tới khi mất dấu bóng).
public struct Shot: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var points: [TrackPoint]
    /// true: bóng bay từ phía gần máy quay sang phía xa. nil: không xác định được.
    public var awayFromCamera: Bool?
    /// Khoảng cách tới mép trên lưới lúc qua lưới, mét. Ước lượng.
    public var netClearance: Double?
    /// Điểm nảy trên sân, mét.
    public var landing: Point2?
    /// Tốc độ lúc bắt đầu thấy bóng, km/h. Ước lượng, chỉ có khi thấy điểm nảy.
    public var speed: Double?
    /// Gia tốc dọc do xoáy, m/s²; chỉ có khi thấy điểm nảy.
    public var spin: Double?

    public init(id: UUID = UUID(), points: [TrackPoint], awayFromCamera: Bool? = nil,
                netClearance: Double? = nil, landing: Point2? = nil,
                speed: Double? = nil, spin: Double? = nil) {
        self.id = id
        self.points = points
        self.awayFromCamera = awayFromCamera
        self.netClearance = netClearance
        self.landing = landing
        self.speed = speed
        self.spin = spin
    }

    public var start: Double { points.first?.time ?? 0 }
    public var end: Double { points.last?.time ?? 0 }

    public var heightClass: NetHeightClass? {
        netClearance.map { $0 < 0.3 ? .low : ($0 > 2.0 ? .high : .good) }
    }

    /// Loại xoáy, không phải số vòng/phút. Vùng giữa để là bóng phẳng.
    public var spinClass: SpinClass? {
        spin.map { $0 < -2.5 ? .topspin : ($0 > 2.5 ? .slice : .flat) }
    }

    /// Khoảng cách từ điểm nảy tới vạch cuối sân của người nhận; âm là ra ngoài.
    public var distanceToBaseline: Double? {
        guard let landing, let awayFromCamera else { return nil }
        return awayFromCamera ? Court.length - landing.y : landing.y
    }

    public var depthClass: DepthClass? {
        guard let d = distanceToBaseline else { return nil }
        if d < -0.05 { return .out }
        // Ngắn: rơi trước vạch giao bóng. Sâu: trong 3 m cuối sân.
        return d > Court.netY - Court.serviceFromNet ? .short : (d <= 3 ? .deep : .middle)
    }
}

/// Ghép các cung parabol trên ảnh thành cú đánh, tách điểm nảy với điểm đánh.
public struct ShotBuilder: Sendable {
    public var camera: CameraModel?
    public var imageWidth: Double
    public init(camera: CameraModel?, imageWidth: Double) {
        self.camera = camera
        self.imageWidth = imageWidth
    }

    public func build(arcs: [[TrackPoint]]) -> [Shot] {
        let sorted = arcs.filter { $0.count >= 5 }.sorted { $0[0].time < $1[0].time }
        guard let camera else { return sorted.map { Shot(points: $0) } }
        let tolerance = imageWidth * 0.004
        let flights = sorted.map { arc -> BallFlight? in
            guard let f = BallFlight.fit(arc, camera: camera),
                  f.isPlausible(until: arc[arc.count - 1].time, tolerance: tolerance) else { return nil }
            return f
        }

        var shots: [Shot] = []
        var isRebound = false
        for (i, arc) in sorted.enumerated() {
            let last = arc[arc.count - 1]
            var nextIsRebound = false
            if i + 1 < sorted.count, let junction = bounce(from: arc, to: sorted[i + 1]) {
                let spot = camera.ground(junction.position)
                if let spot, spot.y > -6, spot.y < Court.length + 6, abs(spot.x) < 9,
                   let before = BallFlight.fit(arc, camera: camera, landing: (junction.time, spot)),
                   before.isPlausible(until: last.time, tolerance: tolerance * 2) {
                    // Ghim điểm nảy rồi mới xét chiều bay tiếp: đổi chiều nghĩa là có người đánh, không phải nảy.
                    let after = BallFlight.fit(sorted[i + 1], camera: camera, landing: (junction.time, spot))
                    if after == nil || (after!.v0.y > 0) == (before.v0.y > 0) {
                        nextIsRebound = true
                        if !isRebound {
                            shots.append(shot(arc, before, spot))
                            isRebound = true
                            continue
                        }
                    }
                }
            }
            if isRebound, !shots.isEmpty {
                // Đoạn sau khi nảy: nối vào cú trước để vẽ cho liền.
                shots[shots.count - 1].points += arc
            } else if flights[i] != nil {
                // Đã biết sân mà không khớp đường bay nào hợp lý thì là tay chân hoặc vật khác.
                shots.append(shot(arc, flights[i], nil))
            }
            isRebound = nextIsRebound
        }
        return shots
    }

    private func shot(_ arc: [TrackPoint], _ flight: BallFlight?, _ landing: Point2?) -> Shot {
        var s = Shot(points: arc, landing: landing)
        guard let flight else { return s }
        s.awayFromCamera = flight.v0.y > 0
        // Không thấy điểm nảy thì tốc độ có thể sai tới 40%, nên không đưa ra.
        if landing != nil {
            s.speed = flight.v0.length * 3.6
            s.spin = flight.spin
        }
        // Tìm lúc bóng qua mặt phẳng lưới, chỉ trong đoạn thực sự nhìn thấy (nới 0,15 s).
        let end = arc[arc.count - 1].time + 0.15
        var t = flight.t0, previous = flight.p0
        while t < end {
            t += 0.01
            let p = flight.position(at: t)
            if (previous.y - Court.netY) * (p.y - Court.netY) <= 0, previous.y != p.y {
                let clearance = p.z - Court.netHeight(atX: p.x)
                if clearance > -0.3, clearance < 8 { s.netClearance = clearance }
                break
            }
            previous = p
        }
        return s
    }

    private func velocity(_ a: TrackPoint, _ b: TrackPoint) -> Point2 {
        let dt = max(b.time - a.time, 1e-3)
        return Point2((b.position.x - a.position.x) / dt, (b.position.y - a.position.y) / dt)
    }

    /// Hai cung nối nhau, đang đi xuống rồi đi lên trên ảnh.
    private func bounce(from a: [TrackPoint], to b: [TrackPoint]) -> TrackPoint? {
        let end = a[a.count - 1], start = b[0]
        let gap = start.time - end.time
        guard gap > -0.05, gap < 0.35, end.position.distance(to: start.position) < imageWidth * 0.08 else { return nil }
        let falling = end.position.y - a[a.count - 3].position.y
        let rising = b[2].position.y - start.position.y
        guard falling > 0, rising < falling else { return nil }
        // Kéo dài hai cung tới chỗ cắt nhau: bóng thường nảy giữa hai khung hình.
        let va = velocity(a[a.count - 3], end), vb = velocity(start, b[2])
        guard va.y > vb.y else { return end }
        let t0 = end.time
        var dt = (start.position.y - end.position.y - vb.y * gap) / (va.y - vb.y)
        dt = max(0, min(max(gap, 0), dt))
        return TrackPoint(time: t0 + dt, position: Point2(end.position.x + va.x * dt, end.position.y + va.y * dt))
    }
}
