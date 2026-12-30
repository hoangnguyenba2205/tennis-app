import Foundation

/// Tự tìm sân trong một khung hình nhìn từ sau vạch cuối sân.
/// Cách làm: lọc điểm trắng mảnh, tìm đường thẳng (Hough), thử ghép với mẫu sân ITF, chọn cách ghép khớp nhất rồi tinh chỉnh.
public struct CourtDetector: Sendable {
    public struct Result: Sendable {
        public var calibration: CourtCalibration
        public var camera: CameraModel
        /// Phần chiều dài vạch (đáng lẽ thấy trong hình) thực sự có vạch trắng, 0...1.
        public var match: Double
        var score: Double
    }

    /// Chọn sân từ nhiều khung của cùng một video. Máy đứng yên thì sân thật hiện ở cùng một chỗ trong nhiều khung,
    /// còn nhận nhầm thường mỗi khung một kiểu. Chỉ thấy một lần thì phải khớp thật rõ mới tin.
    public static func agreed(_ results: [Result]) -> Result? {
        func same(_ a: Result, _ b: Result) -> Bool {
            zip(a.calibration.imagePoints, b.calibration.imagePoints).allSatisfy { $0.distance(to: $1) < a.calibration.imageWidth * 0.02 }
        }
        let groups = results.map { r in results.filter { same(r, $0) } }
        guard let most = groups.map(\.count).max(),
              let best = groups.filter({ $0.count == most }).flatMap({ $0 }).max(by: { $0.match < $1.match }) else { return nil }
        return most >= 2 || best.match >= 0.75 ? best : nil
    }

    /// Máy bị xê dịch giữa buổi (tụt chân máy, có người chạm vào): lấy vị trí sân mới ở đoạn đang xem.
    /// Chỉ tin khi vẫn là cùng một sân nhìn từ cùng một chỗ đặt máy; nil: cứ dùng vị trí cũ.
    public static func moved(from old: CourtCalibration, seen: [Result]) -> Result? {
        guard let new = agreed(seen), new.match >= 0.75, let was = old.camera else { return nil }
        let k = old.imageWidth / new.calibration.imageWidth, now = new.camera
        let shift = zip(CalibrationPreset.serviceToBaseline.worldPoints, new.calibration.imagePoints).compactMap { world, point in
            was.project(Vec3(world.x, world.y, 0))?.distance(to: Point2(point.x * k, point.y * k))
        }.max() ?? .infinity
        guard shift < old.imageWidth * 0.12, abs(now.position.z - was.position.z) < 1, abs(now.position.y - was.position.y) < 2,
              abs(now.position.x - was.position.x) < 2 else { return nil }
        return new
    }

    /// Mức khớp tối thiểu để coi là đã thấy sân.
    public var minMatch = 0.6
    public init() {}

    private struct Line { var a: Double, b: Double, c: Double }   // a·x + b·y = c, (a, b) dài 1
    private struct Segment { var from: Point2, to: Point2, optional: Bool }

    private static let segments: [Segment] = {
        let s = Court.singlesHalf, d = Court.doublesHalf, L = Court.length
        let n = Court.netY - Court.serviceFromNet, f = Court.netY + Court.serviceFromNet
        func seg(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ o: Bool = false) -> Segment {
            Segment(from: Point2(x0, y0), to: Point2(x1, y1), optional: o)
        }
        return [seg(-s, 0, s, 0), seg(-s, L, s, L), seg(-s, n, s, n), seg(-s, f, s, f), seg(0, n, 0, f),
                seg(-s, 0, -s, L), seg(s, 0, s, L),
                // Sân chỉ kẻ vạch đơn thì không có các vạch này.
                seg(-d, 0, -d, L, true), seg(d, 0, d, L, true), seg(-d, 0, -s, 0, true), seg(s, 0, d, 0, true),
                seg(-d, L, -s, L, true), seg(s, L, d, L, true)]
    }()

    /// Thử ống kính 1x trước, không được mới thử góc siêu rộng: biết trước tiêu cự thì khó nhầm hơn hẳn.
    public func detect(luma: UnsafePointer<UInt8>, stride: Int, width: Int, height: Int) -> Result? {
        // Ống kính tính theo cạnh dài; video quay dọc thì cạnh ngang là cạnh ngắn.
        let k = Double(max(width, height)) / Double(max(1, width))
        return detect(luma: luma, stride: stride, width: width, height: height, focalRange: 0.6 * k...1.15 * k)
            ?? detect(luma: luma, stride: stride, width: width, height: height, focalRange: 0.4 * k...0.62 * k)
    }

    /// `luma`: ảnh xám 8 bit đúng chiều. `focalRange`: tiêu cự chia cho chiều rộng ảnh.
    public func detect(luma: UnsafePointer<UInt8>, stride: Int, width: Int, height: Int,
                       focalRange: ClosedRange<Double>) -> Result? {
        let step = max(1, Int((Double(width) / 960).rounded()))
        let w = width / step, h = height / step
        guard w > 100, h > 60 else { return nil }
        var small = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0
                for yy in 0..<step { for xx in 0..<step { sum += Int(luma[(y * step + yy) * stride + x * step + xx]) } }
                small[y * w + x] = UInt8(sum / (step * step))
            }
        }

        // Vạch sân: sáng hơn cả hai bên. Hai bên ngang -> vạch dọc; hai bên trên dưới -> vạch ngang.
        var across: [(Int, Int)] = [], along: [(Int, Int)] = []
        var mask = [Bool](repeating: false, count: w * h)
        let gap = max(4, w / 160)
        for y in gap..<(h - gap) {
            for x in gap..<(w - gap) {
                let v = Int(small[y * w + x])
                guard v > 70 else { continue }
                let need = 14
                let horizontal = v - Int(small[(y - gap) * w + x]) > need && v - Int(small[(y + gap) * w + x]) > need
                let vertical = v - Int(small[y * w + x - gap]) > need && v - Int(small[y * w + x + gap]) > need
                if horizontal { across.append((x, y)) }
                if vertical { along.append((x, y)) }
                if horizontal || vertical { mask[y * w + x] = true }
            }
        }
        guard across.count > 100, along.count > 100, across.count + along.count < w * h / 2 else { return nil }
        // Nới 1 điểm để chịu được sai lệch nhỏ khi thử ghép.
        var near = mask
        for y in 1..<(h - 1) { for x in 1..<(w - 1) where mask[y * w + x] {
            near[y * w + x - 1] = true; near[y * w + x + 1] = true; near[(y - 1) * w + x] = true; near[(y + 1) * w + x] = true
        } }

        let flat = Self.lines(across, angles: Self.angles(from: 76, to: 104, step: 0.4), w: w, h: h, count: 9)
        let steep = Self.lines(along, angles: Self.angles(from: -80, to: 80, step: 0.5), w: w, h: h, count: 12, reaching: h * 45 / 100)
        guard flat.count >= 2, steep.count >= 2 else { return nil }

        let W = Double(w), H = Double(h)
        let ys = [0, Court.netY - Court.serviceFromNet, Court.netY + Court.serviceFromNet, Court.length]
        let xs = [-Court.doublesHalf, -Court.singlesHalf, 0, Court.singlesHalf, Court.doublesHalf]
        func atCentre(_ l: Line) -> Double { (l.c - l.a * W / 2) / l.b }
        let rows = flat.sorted { atCentre($0) > atCentre($1) }           // gần -> xa
        // Giữ vài cách ghép tốt nhất: cách đúng đôi khi chỉ thắng sau khi tinh chỉnh.
        var top: [(score: Double, h: [Double], far: Point2, wide: Point2)] = []
        let keep = 24

        for i in rows.indices { for j in rows.indices where j > i {
            for s in steep.indices { for t in steep.indices where t != s {
                guard let p00 = Self.cross(rows[i], steep[s]), let p10 = Self.cross(rows[i], steep[t]),
                      let p01 = Self.cross(rows[j], steep[s]), let p11 = Self.cross(rows[j], steep[t]),
                      p10.x > p00.x + 20, p11.x > p01.x + 10,
                      p10.x - p00.x > p11.x - p01.x, p00.y > p01.y + 5, p10.y > p11.y + 5 else { continue }
                guard let unit = Self.squareTo(p00, p10, p11, p01) else { continue }
                for a in ys.indices { for b in ys.indices where b > a {
                    for c in xs.indices { for d in xs.indices where d > c {
                        // Vạch giữa chỉ kẻ trong ô giao bóng nên dễ nhầm; chỉ ghép khi đi với vạch biên.
                        let H3 = Self.compose(unit, x0: xs[c], x1: xs[d], y0: ys[a], y1: ys[b])
                        guard let focal = Self.focal(H3, W, H), focalRange.contains(focal) else { continue }
                        let r = Self.score(H3, near, w, h)
                        guard r.score > 0, top.count < keep || r.score > top[top.count - 1].score,
                              let far = Self.apply(H3, Point2(-Court.singlesHalf, Court.length)),
                              let wide = Self.apply(H3, Point2(Court.singlesHalf, ys[1])) else { continue }
                        // Trùng gần hết với cách đã có thì chỉ giữ cái tốt hơn.
                        if let same = top.firstIndex(where: { $0.far.distance(to: far) < 5 && $0.wide.distance(to: wide) < 12 }) {
                            guard r.score > top[same].score, Self.camera(H3, W, H) != nil else { continue }
                            top.remove(at: same)
                        } else {
                            guard Self.camera(H3, W, H) != nil else { continue }
                        }
                        top.insert((r.score, H3, far, wide), at: top.firstIndex { $0.score < r.score } ?? top.count)
                        if top.count > keep { top.removeLast() }
                    } }
                } }
            } }
        } }
        // Tinh chỉnh từng cách trên ảnh gốc rồi mới chọn.
        let k = Double(step)
        var best: Result?
        for candidate in top {
            var full = candidate.h
            for n in 0..<3 { full[n] = full[n] * k; full[n + 3] = full[n + 3] * k }
            for reach in [7.0, 4, 3] { full = Self.refine(full, luma, stride, width, height, reach: reach * max(1, k)) ?? full }
            guard abs(full[8]) > 1e-9 else { continue }
            let last = full[8]
            full = full.map { $0 / last }
            let check = Self.score((0..<9).map { $0 < 6 ? full[$0] / k : full[$0] }, near, w, h)
            guard check.match >= minMatch, Self.isClean((0..<9).map { $0 < 6 ? full[$0] / k : full[$0] }, near, w, h, minMatch) else { continue }
            let points = CalibrationPreset.serviceToBaseline.worldPoints.compactMap { Self.apply(full, $0) }
            guard points.count == 4 else { continue }
            let calibration = CourtCalibration(preset: .serviceToBaseline, imagePoints: points, imageWidth: Double(width), imageHeight: Double(height))
            guard let camera = calibration.camera, camera.position.z < 15, camera.position.y < 4, camera.position.y > -30,
                  focalRange.contains(camera.focalLength / Double(width)) else { continue }
            // Mép trên lưới là vạch trắng không nằm trên mặt sân: khớp cả nó thì không thể nhầm lưới với vạch cuối sân.
            let total = check.score + Self.tape(camera, near, w, h, k)
            if total > (best?.score ?? 0) { best = Result(calibration: calibration, camera: camera, match: check.match, score: total) }
        }
        return best
    }

    // MARK: Đường thẳng

    private static func angles(from: Double, to: Double, step: Double) -> [(Double, Double)] {
        stride(from: from, through: to, by: step).map { (cos($0 * .pi / 180), sin($0 * .pi / 180)) }
    }

    /// Hough có xoá dần: chọn đường mạnh nhất, bỏ các điểm của nó rồi tìm tiếp.
    private static func lines(_ points: [(Int, Int)], angles: [(Double, Double)], w: Int, h: Int, count: Int, reaching: Int = 0) -> [Line] {
        let offset = Int(hypot(Double(w), Double(h))) + 2, bins = offset * 2
        var votes = [Int32](repeating: 0, count: angles.count * bins)
        func vote(_ p: (Int, Int), _ delta: Int32) {
            votes.withUnsafeMutableBufferPointer { v in
                for (n, a) in angles.enumerated() {
                    v[n * bins + Int(Double(p.0) * a.0 + Double(p.1) * a.1 + Double(offset))] += delta
                }
            }
        }
        // Nền rối (lưới sắt, cây) sinh nhiều điểm: lấy thưa cho khỏi chậm.
        var left = points.count > 24000 ? stride(from: 0, to: points.count, by: points.count / 24000 + 1).map { points[$0] } : points
        for p in left { vote(p, 1) }
        var result: [Line] = []
        var tries = 0
        while result.count < count, tries < 40 {
            tries += 1
            var top: Int32 = 0, index = 0
            for i in votes.indices where votes[i] > top { top = votes[i]; index = i }
            guard top >= 25 else { break }
            let (a, b) = angles[index / bins]
            let c = Double(index % bins - offset) + 0.5
            var rest: [(Int, Int)] = [], low = 0
            for p in left {
                if abs(Double(p.0) * a + Double(p.1) * b - c) <= 3 { vote(p, -1); if p.1 > reaching { low += 1 } } else { rest.append(p) }
            }
            left = rest
            // Cột hàng rào nằm trọn phía trên hình thì không thể là vạch dọc sân.
            if reaching == 0 || low >= 8 { result.append(Line(a: a, b: b, c: c)) }
        }
        return result
    }

    private static func cross(_ p: Line, _ q: Line) -> Point2? {
        let d = p.a * q.b - q.a * p.b
        guard abs(d) > 0.02 else { return nil }
        return Point2((p.c * q.b - q.c * p.b) / d, (p.a * q.c - q.a * p.c) / d)
    }

    // MARK: Phép chiếu mặt sân -> ảnh, 9 số theo hàng

    /// Hình vuông đơn vị (0,0) (1,0) (1,1) (0,1) -> bốn điểm.
    private static func squareTo(_ p0: Point2, _ p1: Point2, _ p2: Point2, _ p3: Point2) -> [Double]? {
        let sx = p0.x - p1.x + p2.x - p3.x, sy = p0.y - p1.y + p2.y - p3.y
        let dx1 = p1.x - p2.x, dx2 = p3.x - p2.x, dy1 = p1.y - p2.y, dy2 = p3.y - p2.y
        let d = dx1 * dy2 - dx2 * dy1
        guard abs(d) > 1e-6 else { return nil }
        let g = (sx * dy2 - dx2 * sy) / d, q = (dx1 * sy - sx * dy1) / d
        return [p1.x - p0.x + g * p1.x, p3.x - p0.x + q * p3.x, p0.x,
                p1.y - p0.y + g * p1.y, p3.y - p0.y + q * p3.y, p0.y, g, q, 1]
    }

    private static func compose(_ u: [Double], x0: Double, x1: Double, y0: Double, y1: Double) -> [Double] {
        let kx = 1 / (x1 - x0), ky = 1 / (y1 - y0)
        var r = u
        for n in 0..<3 {
            let a = u[n * 3] * kx, b = u[n * 3 + 1] * ky
            r[n * 3] = a; r[n * 3 + 1] = b
            r[n * 3 + 2] = u[n * 3 + 2] - a * x0 - b * y0
        }
        return r
    }

    private static func apply(_ h: [Double], _ p: Point2) -> Point2? {
        let d = h[6] * p.x + h[7] * p.y + h[8]
        guard d * h[8] > 0, abs(d) > 1e-9 else { return nil }
        return Point2((h[0] * p.x + h[1] * p.y + h[2]) / d, (h[3] * p.x + h[4] * p.y + h[5]) / d)
    }

    /// Tiêu cự / chiều rộng, nil nếu phép chiếu không thể là của một máy quay thật.
    private static func focal(_ h: [Double], _ w: Double, _ hh: Double) -> Double? {
        let cx = w / 2, cy = hh / 2
        let x1 = (h[0] - cx * h[6]) / w, y1 = (h[3] - cy * h[6]) / w, z1 = h[6]
        let x2 = (h[1] - cx * h[7]) / w, y2 = (h[4] - cy * h[7]) / w, z2 = h[7]
        // Chỉ dùng điều kiện "hai trục cùng đơn vị": điều kiện vuông góc mất tác dụng khi máy nhìn thẳng.
        let a = x1 * x1 + y1 * y1 - x2 * x2 - y2 * y2, b = z1 * z1 - z2 * z2
        guard abs(a) > 1e-12 else { return nil }
        let k = -b / a
        guard k > 0 else { return nil }
        // Hai trục phải gần vuông góc.
        let dot = (x1 * x2 + y1 * y2) * k + z1 * z2
        let l1 = (x1 * x1 + y1 * y1) * k + z1 * z1, l2 = (x2 * x2 + y2 * y2) * k + z2 * z2
        guard abs(dot) < 0.08 * (l1 * l2).squareRoot() else { return nil }
        return (1 / k).squareRoot()
    }

    private static func camera(_ h: [Double], _ w: Double, _ hh: Double) -> CameraModel? {
        let p = CalibrationPreset.serviceToBaseline.worldPoints.compactMap { apply(h, $0) }
        guard p.count == 4, let c = CourtCalibration(preset: .serviceToBaseline, imagePoints: p, imageWidth: w, imageHeight: hh).camera,
              c.position.z < 15, c.position.y < 4, c.position.y > -30 else { return nil }
        return c
    }

    private static func score(_ h: [Double], _ near: [Bool], _ w: Int, _ hh: Int) -> (score: Double, match: Double) {
        var score = 0.0, hits = 0.0, all = 0.0
        for s in segments {
            guard let visible = clip(h, s, Double(w), Double(hh)) else { continue }
            let (p, q) = visible
            let n = max(1, Int(p.distance(to: q) / 6))
            var ok = 0, seen = 0
            for i in 0...n {
                let t = Double(i) / Double(n)
                let x = Int(p.x + (q.x - p.x) * t), y = Int(p.y + (q.y - p.y) * t)
                guard x >= 8, y >= 8, x < w - 8, y < hh - 8 else { continue }
                seen += 1
                if near[y * w + x] { ok += 1 }
            }
            guard seen > 0 else { continue }
            if s.optional {
                // Có thì cộng, không có thì gần như bỏ qua.
                score += Double(ok) * 0.8 - Double(seen - ok) * 0.15
            } else {
                score += Double(ok) - Double(seen - ok) * 0.9
                hits += Double(ok); all += Double(seen)
            }
        }
        return (score, all > 60 ? hits / all : 0)
    }

    /// Vạch thật thì mảnh: trên vạch có điểm trắng còn ngay hai bên thì không. Khán giả, lưới sắt, lá cây thì chỗ nào cũng có.
    private static func isClean(_ h: [Double], _ near: [Bool], _ w: Int, _ hh: Int, _ need: Double) -> Bool {
        var on = 0, beside = 0, seen = 0, rows = 0, columns = 0
        for s in segments where !s.optional {
            guard let (p, q) = clip(h, s, Double(w), Double(hh)) else { continue }
            let length = p.distance(to: q)
            guard length > 24 else { continue }
            let nx = -(q.y - p.y) / length * 7, ny = (q.x - p.x) / length * 7
            var ok = 0, off = 0, all = 0
            let n = Int(length / 4)
            for i in 0...n {
                let t = Double(i) / Double(n)
                let x = p.x + (q.x - p.x) * t, y = p.y + (q.y - p.y) * t
                guard x >= 9, y >= 9, x < Double(w - 9), y < Double(hh - 9) else { continue }
                all += 1
                if near[Int(y) * w + Int(x)] { ok += 1 }
                if near[Int(y + ny) * w + Int(x + nx)] { off += 1 }
                if near[Int(y - ny) * w + Int(x - nx)] { off += 1 }
            }
            guard all > 5 else { continue }
            on += ok; beside += off; seen += all
            if Double(2 * ok - off) > Double(all) * 1.0 { if s.from.x == s.to.x { columns += 1 } else { rows += 1 } }
        }
        guard seen > 40, rows >= 2, columns >= 2 else { return false }
        return Double(on) / Double(seen) >= need && (Double(on) - Double(beside) / 2) / Double(seen) >= 0.5
    }

    private static func tape(_ camera: CameraModel, _ near: [Bool], _ w: Int, _ h: Int, _ k: Double) -> Double {
        var score = 0.0
        var last: Point2?
        // Lưới trùng đúng vạch xa nghĩa là một vạch trắng bị tính hai lần: không cộng.
        let ends = [-1.0, 1].compactMap { camera.project(Vec3($0 * Court.singlesHalf, Court.length, 0)) }
        guard ends.count == 2, ends[1].x - ends[0].x > 1 else { return 0 }
        for i in -50...50 {
            let x = Double(i) * 0.1
            guard let p = camera.project(Vec3(x, Court.netY, Court.netHeight(atX: x))) else { continue }
            let q = Point2(p.x / k, p.y / k)
            defer { last = q }
            guard let last, q.x > 8, q.y > 10, q.x < Double(w) - 8, q.y < Double(h) - 10 else { continue }
            let baseline = ends[0].y + (ends[1].y - ends[0].y) * (p.x - ends[0].x) / (ends[1].x - ends[0].x)
            guard abs(baseline - p.y) / k > 5 else { continue }
            let weight = last.distance(to: q) / 6
            // Lưới võng khác nhau nên cho lệch vài điểm.
            let hit = (-3...3).contains { near[(Int(q.y) + $0) * w + Int(q.x)] }
            score += hit ? weight : -weight
        }
        return score
    }

    /// Phần đoạn thẳng nằm trước máy quay, đã chiếu ra ảnh.
    private static func clip(_ h: [Double], _ s: Segment, _ w: Double, _ hh: Double) -> (Point2, Point2)? {
        func d(_ p: Point2) -> Double { (h[6] * p.x + h[7] * p.y + h[8]) * (h[8] < 0 ? -1 : 1) }
        // Dấu "trước máy" lấy theo điểm xa vì gốc sân có thể ở sau máy.
        let ahead = (h[7] * Court.length + h[8]) > 0 ? 1.0 : -1.0
        func depth(_ p: Point2) -> Double { (h[6] * p.x + h[7] * p.y + h[8]) * ahead }
        var a = s.from, b = s.to
        let da = depth(a), db = depth(b), least = abs(h[7]) * 1.0
        if da < least && db < least { return nil }
        func mix(_ t: Double) -> Point2 { Point2(s.from.x + (s.to.x - s.from.x) * t, s.from.y + (s.to.y - s.from.y) * t) }
        if da < least { a = mix((least - da) / (db - da)) }
        if db < least { b = mix((least - da) / (db - da)) }
        func at(_ p: Point2) -> Point2 {
            let z = h[6] * p.x + h[7] * p.y + h[8]
            return Point2((h[0] * p.x + h[1] * p.y + h[2]) / z, (h[3] * p.x + h[4] * p.y + h[5]) / z)
        }
        // Cắt theo khung ảnh để không đếm phần ngoài hình.
        let p = at(a), q = at(b)
        var lo = 0.0, hi = 1.0
        for (from, delta, limit) in [(p.x, q.x - p.x, w), (p.y, q.y - p.y, hh)] {
            if abs(delta) < 1e-9 { if from < 0 || from > limit { return nil }; continue }
            let t0 = -from / delta, t1 = (limit - from) / delta
            lo = max(lo, min(t0, t1)); hi = min(hi, max(t0, t1))
        }
        guard lo < hi else { return nil }
        return (Point2(p.x + (q.x - p.x) * lo, p.y + (q.y - p.y) * lo), Point2(p.x + (q.x - p.x) * hi, p.y + (q.y - p.y) * hi))
    }

    // MARK: Tinh chỉnh

    /// Kéo các vạch chiếu về đúng tâm vạch trắng trên ảnh gốc (Gauss-Newton, 8 ẩn).
    private static func refine(_ start: [Double], _ luma: UnsafePointer<UInt8>, _ stride: Int, _ w: Int, _ hh: Int, reach: Double) -> [Double]? {
        func pixel(_ x: Double, _ y: Double) -> Double? {
            let xi = Int(x), yi = Int(y)
            guard xi >= 0, yi >= 0, xi + 1 < w, yi + 1 < hh else { return nil }
            let fx = x - Double(xi), fy = y - Double(yi)
            let r0 = yi * stride + xi, r1 = r0 + stride
            return (Double(luma[r0]) * (1 - fx) + Double(luma[r0 + 1]) * fx) * (1 - fy) + (Double(luma[r1]) * (1 - fx) + Double(luma[r1 + 1]) * fx) * fy
        }
        // Mỗi mẫu: đường của mẫu sân và điểm vạch trắng đo được trên ảnh.
        var measured: [(line: Vec3, at: Point2)] = []
        for s in segments {
            guard let (p, q) = clip(start, s, Double(w), Double(hh)) else { continue }
            let length = p.distance(to: q)
            guard length > 20 else { continue }
            let nx = -(q.y - p.y) / length, ny = (q.x - p.x) / length
            let n = min(60, Int(length / 12))
            for i in 0...max(1, n) {
                let t = (Double(i) + 0.5) / Double(max(1, n) + 1)
                let x = p.x + (q.x - p.x) * t, y = p.y + (q.y - p.y) * t
                var values: [(Double, Double)] = []
                var o = -reach
                while o <= reach { if let v = pixel(x + nx * o, y + ny * o) { values.append((o, v)) }; o += 0.5 }
                guard Double(values.count) > reach * 3.5, let low = values.map(\.1).min(), let high = values.map(\.1).max(), high - low > 18 else { continue }
                let cut = low + (high - low) * 0.6
                var sum = 0.0, weight = 0.0
                for (off, v) in values where v > cut { sum += off * (v - cut); weight += v - cut }
                let centre = sum / weight
                // Vạch phải mảnh: nếu sáng ở cả mép vùng tìm thì đó là mảng sáng khác.
                guard values.first!.1 < cut, values.last!.1 < cut else { continue }
                // Đường a·X + b·Y = c trên mặt sân.
                let line = s.from.x == s.to.x ? Vec3(1, 0, s.from.x) : Vec3(0, 1, s.from.y)
                measured.append((line, Point2(x + nx * centre, y + ny * centre)))
            }
        }
        guard measured.count >= 30 else { return nil }

        // Ẩn: 8 số của h đã chuẩn hoá quanh tâm ảnh cho ổn định.
        let k = Double(w), cx = Double(w) / 2, cy = Double(hh) / 2
        var h = [Double](repeating: 0, count: 9)
        for n in 0..<3 {
            h[n] = (start[n] - cx * start[6 + n]) / k; h[3 + n] = (start[3 + n] - cy * start[6 + n]) / k; h[6 + n] = start[6 + n]
        }
        let scale = h[8]
        guard abs(scale) > 1e-9 else { return nil }
        h = h.map { $0 / scale }
        func residuals(_ h: [Double]) -> [Double] {
            measured.map { m in
                // Đường trên sân qua hai điểm -> đường trên ảnh -> khoảng cách tới điểm đo.
                let a = m.line.x == 1 ? Point2(m.line.z, 8) : Point2(-2, m.line.z)
                let b = m.line.x == 1 ? Point2(m.line.z, 20) : Point2(2, m.line.z)
                func at(_ p: Point2) -> Vec3 { Vec3(h[0] * p.x + h[1] * p.y + h[2], h[3] * p.x + h[4] * p.y + h[5], h[6] * p.x + h[7] * p.y + h[8]) }
                let l = at(a).cross(at(b))
                let x = (m.at.x - cx) / k, y = (m.at.y - cy) / k
                return (l.x * x + l.y * y + l.z) / hypot(l.x, l.y) * k
            }
        }
        for _ in 0..<6 {
            let r = residuals(h)
            var columns: [[Double]] = []
            for n in 0..<8 {
                var g = h; let e = max(1e-6, abs(h[n]) * 1e-5); g[n] += e
                columns.append(zip(residuals(g), r).map { ($0 - $1) / e })
            }
            let weights = r.map { 1 / (1 + ($0 / 1.5) * ($0 / 1.5)) }   // điểm lệch xa ít ảnh hưởng
            var m = [[Double]](repeating: [Double](repeating: 0, count: 8), count: 8), v = [Double](repeating: 0, count: 8)
            for i in 0..<8 {
                for j in 0..<8 { for q in r.indices { m[i][j] += columns[i][q] * columns[j][q] * weights[q] } }
                for q in r.indices { v[i] -= columns[i][q] * r[q] * weights[q] }
                m[i][i] *= 1 + 1e-6
            }
            guard let d = solve(m, v), d.allSatisfy(\.isFinite) else { return nil }
            for n in 0..<8 { h[n] += d[n] }
        }
        var out = [Double](repeating: 0, count: 9)
        for n in 0..<3 { out[n] = h[n] * k + cx * h[6 + n]; out[3 + n] = h[3 + n] * k + cy * h[6 + n]; out[6 + n] = h[6 + n] }
        return out
    }
}

/// Lời khuyên khi canh khung. Báo từng việc một, việc quan trọng nhất trước.
public enum FramingAdvice: String, Codable, CaseIterable, Sendable {
    case good, noCourt, stepBack, turnLeft, turnRight, tiltUp, tiltDown, level, higher, tooFar

    public var isGood: Bool { self == .good }
    /// Vẫn cắt pha và vẽ được, chỉ kém chính xác.
    public var isUsable: Bool { self == .good || self == .higher || self == .tooFar || self == .tiltUp || self == .level }

    public var title: String {
        switch self {
        case .good: return tr("Đúng khung. Quay được rồi", "Framing is right. Ready to record")
        case .noCourt: return tr("Chưa thấy sân", "Court not found")
        case .stepBack: return tr("Sân bị cắt hai bên", "Both sides are cut off")
        case .turnLeft: return tr("Bên trái bị cắt", "Left side is cut off")
        case .turnRight: return tr("Bên phải bị cắt", "Right side is cut off")
        case .tiltUp: return tr("Thiếu khoảng trống phía trên", "Not enough room above")
        case .tiltDown: return tr("Thiếu phần sân gần máy", "Near court is cut off")
        case .level: return tr("Máy bị nghiêng", "Phone is tilted")
        case .higher: return tr("Máy hơi thấp", "Phone is a bit low")
        case .tooFar: return tr("Máy ở hơi xa", "Phone is a bit far")
        }
    }

    public var fix: String {
        switch self {
        case .good: return tr("Giữ nguyên máy, đừng chạm vào nữa.", "Leave the phone where it is.")
        case .noCourt: return tr("Đặt máy sau vạch cuối sân, ở giữa, thấy được vạch cuối sân bên kia và vạch giao bóng gần.",
                                 "Place the phone behind the baseline, centred, with the far baseline and near service line in view.")
        case .stepBack: return tr("Lùi máy ra sau thêm vài bước.", "Move the phone back a few steps.")
        case .turnLeft: return tr("Xoay máy sang trái một chút.", "Turn the phone slightly left.")
        case .turnRight: return tr("Xoay máy sang phải một chút.", "Turn the phone slightly right.")
        case .tiltUp: return tr("Ngửa máy lên một chút để thấy bóng bay cao.", "Tilt up a little so high balls stay in view.")
        case .tiltDown: return tr("Chúi máy xuống một chút hoặc lùi ra sau.", "Tilt down a little or move back.")
        case .level: return tr("Chỉnh máy cho đường chân trời nằm ngang.", "Rotate the phone until the horizon is level.")
        case .higher: return tr("Nâng máy cao hơn 2 m nếu được, đường bóng sẽ đo chính xác hơn.", "Raise it above 2 m if you can. Ball measurements get more accurate.")
        case .tooFar: return tr("Đưa máy lại gần sân hơn để thấy bóng rõ hơn.", "Move closer so the ball is easier to see.")
        }
    }

    public static func check(_ result: CourtDetector.Result?) -> FramingAdvice {
        guard let result else { return .noCourt }
        let cam = result.camera, w = result.calibration.imageWidth, h = result.calibration.imageHeight
        let p = result.calibration.imagePoints   // gần trái, gần phải, xa phải, xa trái
        let left = min(p[0].x, p[3].x) < w * 0.01, right = max(p[1].x, p[2].x) > w * 0.99
        if left && right { return .stepBack }
        if left { return .turnLeft }
        if right { return .turnRight }
        if max(p[0].y, p[1].y) > h * 0.98 { return .tiltDown }
        // Vạch cuối sân bên kia nghiêng quá 4 độ khi máy nhìn thẳng thì là máy nghiêng.
        if let a = cam.project(Vec3(0, Court.length, 0)), let b = cam.project(Vec3(0, Court.length, 2)) {
            if abs(atan2(b.x - a.x, a.y - b.y)) > 4 * .pi / 180 { return .level }
        }
        if min(p[2].y, p[3].y) < h * 0.18 { return .tiltUp }
        if p[2].x - p[3].x < w * 0.13 { return .tooFar }
        if cam.position.z < 1.4 { return .higher }
        return .good
    }
}
