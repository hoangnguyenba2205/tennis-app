import Foundation

extension ShotBuilder {
    /// Đọc đường bay theo cách chặt: chỉ tin khi thấy rõ bóng nảy rồi bật lên. Dùng riêng cho việc cắt pha:
    /// thử trên 6 buổi thật thì cách này ít nhầm bóng nhặt thành pha hơn cách đọc đầy đủ ở `build`.
    public func cues(arcs: [[TrackPoint]]) -> [Shot] {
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
                            shots.append(cue(arc, before, spot))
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
                shots.append(cue(arc, flights[i], nil))
            }
            isRebound = nextIsRebound
        }
        // Chỉ cần biết đầu, cuối và tốc độ.
        return shots.map { var s = $0; s.points = [s.points[0], s.points[s.points.count - 1]]; return s }
    }

    private func cue(_ arc: [TrackPoint], _ flight: BallFlight?, _ landing: Point2?) -> Shot {
        var s = Shot(points: arc, landing: landing)
        guard let flight else { return s }
        s.awayFromCamera = flight.v0.y > 0
        if landing != nil { s.speed = flight.v0.length * 3.6 }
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
