import Foundation

/// Dò bóng bằng cách so ba khung hình liên tiếp: vật nhỏ, chuyển động nhanh và mượt thì là bóng.
/// Máy quay phải đứng yên. Chỉ cần kênh độ sáng.
public struct BallTracker {
    public struct Settings: Sendable {
        /// Chênh lệch độ sáng tối thiểu so với khung trước và sau.
        public var contrast: UInt8 = 14
        public var maxSize = 44
        public var maxCandidates = 80
        public var maxMisses = 4
        /// So với khung cách bao xa, tính theo khung hình. Ở cuối sân bóng chỉ nhích 1 pixel mỗi khung nên phải so xa hơn.
        public var gap = 3
        /// Hàng pixel của vạch cuối sân bên kia, nếu biết. Dưới hàng này nền là mặt sân, bóng luôn sáng hơn nền
        /// nên vật tối đi là bóng đổ của người.
        public var groundFrom: Double?
        public init() {}
    }

    struct Candidate {
        var position: Point2
        var weight: Double
        /// Xung quanh không có chuyển động nào khác. Tay chân người chơi hầu như không bao giờ đứng riêng.
        var isolated: Bool
    }
    private struct Track { var frames: [Int]; var points: [Point2]; var alone: Int; var misses = 0 }

    private let settings: Settings
    private let width: Int, height: Int
    private var history: [[UInt8]] = []
    private var times: [Double] = []
    private var motion: [UInt8]
    private var active: [Track] = []
    private var done: [Track] = []
    /// Ứng viên chưa thuộc đường nào ở hai khung gần nhất, để bắt đầu đường mới.
    private var loose: [[Candidate]] = []

    public init(width: Int, height: Int, settings: Settings = Settings()) {
        self.width = width
        self.height = height
        self.settings = settings
        motion = [UInt8](repeating: 0, count: width * height)
    }

    /// `luma` là mặt phẳng độ sáng 8 bit, mỗi hàng dài `stride` byte.
    public mutating func add(luma: UnsafePointer<UInt8>, stride: Int, time: Double) {
        var frame = history.count == 2 * settings.gap + 1 ? history.removeFirst() : [UInt8](repeating: 0, count: width * height)
        frame.withUnsafeMutableBufferPointer { out in
            for y in 0..<height { (out.baseAddress! + y * width).update(from: luma + y * stride, count: width) }
        }
        history.append(frame)
        times.append(time)
        guard history.count == 2 * settings.gap + 1 else { return }
        link(candidates(), frame: times.count - 1 - settings.gap)
    }

    /// Các đoạn bay, đã tách tại chỗ nảy hoặc chỗ đánh.
    public mutating func finish() -> [[TrackPoint]] {
        done += active
        active = []
        return done.filter(isBall).flatMap { split($0.frames, $0.points) }.filter { $0.0.count >= 6 }
            .map { zip($0.0, $0.1).map { TrackPoint(time: times[$0], position: $1) } }
            .pickedAsOneBall().joined(frame: times.count > 1 ? (times[times.count - 1] - times[0]) / Double(times.count - 1) : 1 / 60)
    }

    // MARK: Tìm vật chuyển động

    private struct Run { var x0: Int; var x1: Int; var y: Int; var label: Int }

    mutating func candidates() -> [Candidate] {
        var runs: [Run] = []
        let t = settings.contrast, gap = settings.gap
        history[0].withUnsafeBufferPointer { a in history[gap].withUnsafeBufferPointer { b in history[2 * gap].withUnsafeBufferPointer { c in
            motion.withUnsafeMutableBufferPointer { m in
                Self.difference(a.baseAddress!, b.baseAddress!, c.baseAddress!, m.baseAddress!, count: width * height, limit: t)
                let bytes = UnsafeRawPointer(m.baseAddress!)
                for y in 0..<height {
                    let row = y * width
                    var x = 0, open = -1
                    while x < width {
                        // Phần lớn hình đứng yên nên nhảy 8 pixel một lần.
                        if open < 0, x + 8 <= width, bytes.loadUnaligned(fromByteOffset: row + x, as: UInt64.self) == 0 {
                            x += 8
                            continue
                        }
                        if m[row + x] != 0 {
                            if open < 0 { open = x }
                        } else if open >= 0 {
                            runs.append(Run(x0: open, x1: x - 1, y: y, label: -1)); open = -1
                        }
                        x += 1
                    }
                    if open >= 0 { runs.append(Run(x0: open, x1: width - 1, y: y, label: -1)) }
                    // Cả hình cùng đổi: máy rung hoặc đổi sáng, bỏ khung này.
                    if runs.count > 20000 { return }
                }
            }
        } } }
        guard runs.count <= 20000 else { return [] }

        // Nối các đoạn kề nhau (cách tối đa 1 pixel) thành vật.
        var parent = Array(runs.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        var from = 0
        for i in runs.indices {
            while runs[from].y < runs[i].y - 2 { from += 1 }
            var j = from
            while j < i {
                if runs[j].y < runs[i].y, runs[j].x0 <= runs[i].x1 + 2, runs[i].x0 <= runs[j].x1 + 2 { parent[root(i)] = root(j) }
                j += 1
            }
        }
        struct Blob { var x0 = Int.max, x1 = 0, y0 = Int.max, y1 = 0, sum = 0.0, sx = 0.0, sy = 0.0, area = 0 }
        var blobs: [Int: Blob] = [:]
        for i in runs.indices {
            let r = runs[i]
            var blob = blobs[root(i)] ?? Blob()
            blob.x0 = min(blob.x0, r.x0); blob.x1 = max(blob.x1, r.x1)
            blob.y0 = min(blob.y0, r.y); blob.y1 = max(blob.y1, r.y)
            for x in r.x0...r.x1 {
                let k = r.y * width + x
                let w = Double(motion[k])
                blob.sum += w; blob.sx += w * Double(x); blob.sy += w * Double(r.y)
            }
            blob.area += r.x1 - r.x0 + 1
            blobs[root(i)] = blob
        }
        // Lưới thô 16 pixel ghi tổng diện tích chuyển động, để biết vật nào đứng riêng.
        let cols = width / 16 + 1, lines = height / 16 + 1
        var grid = [Int](repeating: 0, count: cols * lines)
        for r in runs { grid[(r.y / 16) * cols + (r.x0 + r.x1) / 32] += r.x1 - r.x0 + 1 }
        func isolated(_ b: Blob) -> Bool {
            let cx = Int(b.sx / b.sum) / 16, cy = Int(b.sy / b.sum) / 16
            var total = 0
            for y in max(0, cy - 3)...min(lines - 1, cy + 3) {
                for x in max(0, cx - 3)...min(cols - 1, cx + 3) { total += grid[y * cols + x] }
            }
            return total - b.area <= max(4, b.area / 2)
        }
        func isShadow(_ b: Blob) -> Bool {
            guard let ground = settings.groundFrom, b.sy / b.sum > ground else { return false }
            let k = Int(b.sy / b.sum) * width + Int(b.sx / b.sum)
            return history[gap][k] < min(history[0][k], history[2 * gap][k])
        }
        return blobs.values.filter { b in
            let w = b.x1 - b.x0 + 1, h = b.y1 - b.y0 + 1
            return b.area >= 3 && max(w, h) <= settings.maxSize && Double(b.area) > 0.3 * Double(w * h) && !isShadow(b)
        }
        .map { Candidate(position: Point2($0.sx / $0.sum, $0.sy / $0.sum), weight: $0.sum, isolated: isolated($0)) }
        .sorted { ($0.isolated ? 1 : 0, $0.weight, $0.position.x) > ($1.isolated ? 1 : 0, $1.weight, $1.position.x) }
        .prefix(settings.maxCandidates).map { $0 }
    }

    /// Vòng lặp phẳng để trình biên dịch tự chạy song song nhiều pixel. Dưới ngưỡng thì ghi 0.
    private static func difference(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, _ c: UnsafePointer<UInt8>,
                                   _ out: UnsafeMutablePointer<UInt8>, count: Int, limit: UInt8) {
        for i in 0..<count {
            let x = a[i], y = b[i], z = c[i]
            let low = x < z ? x : z, high = x < z ? z : x
            let up = y > high ? y &- high : 0, down = low > y ? low &- y : 0
            let v = up | down
            out[i] = v >= limit ? v : 0
        }
    }

    // MARK: Nối thành đường

    private mutating func link(_ found: [Candidate], frame: Int) {
        var free = found
        // Đường dài được chọn trước.
        active.sort { $0.points.count > $1.points.count }
        var still: [Track] = []
        for var track in active {
            let (guess, speed) = predict(track, at: frame)
            let gate = max(4, speed * 0.3) * (1 + 0.4 * Double(track.misses))
            if let i = free.indices.min(by: { free[$0].position.distance(to: guess) < free[$1].position.distance(to: guess) }),
               free[i].position.distance(to: guess) <= gate {
                track.frames.append(frame)
                let c = free.remove(at: i)
                track.points.append(c.position)
                if c.isolated { track.alone += 1 }
                track.misses = 0
                still.append(track)
            } else {
                track.misses += 1
                if track.misses > settings.maxMisses { done.append(track) } else { still.append(track) }
            }
        }
        active = still

        // Vật dính vào người chỉ được nối dài đường có sẵn, không được mở đường mới.
        free.removeAll { !$0.isolated }
        if loose.count == 2 {
            let reach = Double(width) * 0.05
            var used = Set<Int>()
            for b in loose[1] {
                for a in loose[0] {
                    let dx = b.position.x - a.position.x, dy = b.position.y - a.position.y, d = hypot(dx, dy)
                    guard d > 1.2, d < reach else { continue }
                    let guess = Point2(b.position.x + dx, b.position.y + dy)
                    guard let k = free.indices.filter({ !used.contains($0) })
                        .min(by: { free[$0].position.distance(to: guess) < free[$1].position.distance(to: guess) }),
                          free[k].position.distance(to: guess) < max(1.5, d * 0.25) else { continue }
                    used.insert(k)
                    active.append(Track(frames: [frame - 2, frame - 1, frame], points: [a.position, b.position, free[k].position], alone: 3))
                    break
                }
            }
            free = free.indices.filter { !used.contains($0) }.map { free[$0] }
            loose.removeFirst()
        }
        loose.append(free)
    }

    private func predict(_ t: Track, at frame: Int) -> (Point2, Double) {
        let n = min(7, t.points.count)
        let fs = t.frames.suffix(n).map(Double.init), ps = t.points.suffix(n)
        let base = fs.last!, ahead = Double(frame) - base
        let xs = fs.map { $0 - base }
        // Ít điểm thì chỉ dùng đường thẳng cho đỡ nhiễu.
        let order = n >= 5 ? 2 : 1
        let cx = Self.polynomial(xs, ps.map(\.x), order), cy = Self.polynomial(xs, ps.map(\.y), order)
        func at(_ c: [Double]) -> Double { c[0] + c[1] * ahead + (order == 2 ? c[2] * ahead * ahead : 0) }
        return (Point2(at(cx), at(cy)), hypot(cx[1], cy[1]))
    }

    static func polynomial(_ t: [Double], _ v: [Double], _ order: Int) -> [Double] {
        var m = [[Double]](repeating: [Double](repeating: 0, count: order + 1), count: order + 1)
        var r = [Double](repeating: 0, count: order + 1)
        for (x, y) in zip(t, v) {
            var p = [1.0]
            for _ in 0..<order { p.append(p.last! * x) }
            for i in 0...order {
                r[i] += p[i] * y
                for j in 0...order { m[i][j] += p[i] * p[j] }
            }
        }
        return solve(m, r) ?? [v.last ?? 0] + [Double](repeating: 0, count: order)
    }

    private static func residual(_ t: ArraySlice<Double>, _ v: ArraySlice<Double>) -> (sse: Double, c: [Double], base: Double) {
        let base = t.first!, x = t.map { $0 - base }
        let c = polynomial(x, Array(v), 2)
        return (zip(x, v).reduce(0) { $0 + pow(c[0] + c[1] * $1.0 + c[2] * $1.0 * $1.0 - $1.1, 2) }, c, base)
    }

    private func isBall(_ t: Track) -> Bool {
        guard t.points.count >= 7, t.alone * 2 >= t.points.count else { return false }
        let xs = t.points.map(\.x), ys = t.points.map(\.y)
        guard hypot(xs.max()! - xs.min()!, ys.max()! - ys.min()!) > Double(max(width, height)) * 0.02 else { return false }
        // Tay chân chuyển động giật cục; bóng thì mượt.
        var rough = 0.0
        for i in 2..<t.points.count where t.frames[i] - t.frames[i - 2] == 2 {
            let a = t.points[i - 2], b = t.points[i - 1], c = t.points[i]
            let turn = hypot(a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y)
            if turn > 2 + 0.35 * a.distance(to: c) / 2 { rough += 1 }
        }
        return rough / Double(t.points.count) < 0.2
    }

    /// Tách tại chỗ vận tốc đổi đột ngột.
    private func split(_ frames: [Int], _ points: [Point2]) -> [([Int], [Point2])] {
        let n = points.count
        guard n >= 12 else { return [(frames, points)] }
        let t = frames.map(Double.init), x = points.map(\.x), y = points.map(\.y)
        // So hai bên trong cửa sổ ngắn để phối cảnh không bị nhầm là chỗ gãy.
        var best = (score: 0.0, at: -1)
        for k in 5...(n - 5) {
            let l = max(0, k - 8)..<k, r = k..<min(n, k + 8), all = l.lowerBound..<r.upperBound
            let one = Self.residual(t[all], x[all]).sse + Self.residual(t[all], y[all]).sse
            let ly = Self.residual(t[l], y[l]), ry = Self.residual(t[r], y[r])
            let two = Self.residual(t[l], x[l]).sse + Self.residual(t[r], x[r]).sse + ly.sse + ry.sse
            let end = t[k - 1] - ly.base, start = t[k] - ry.base
            let kink = (ly.c[1] + 2 * ly.c[2] * end) - (ry.c[1] + 2 * ry.c[2] * start)
            let gain = one / (two + 0.3 * Double(all.count))
            // Trên ảnh y hướng xuống: nảy là đang xuống bỗng đi lên, nên kink dương.
            if kink > 1.2, gain > 1.8, gain > best.score { best = (gain, k) }
        }
        guard best.at > 0 else { return [(frames, points)] }
        let k = best.at
        return split(Array(frames[..<k]), Array(points[..<k])) + split(Array(frames[k...]), Array(points[k...]))
    }
}

private extension [[TrackPoint]] {
    /// Bóng gần như đứng yên trên ảnh ở đỉnh đường bay nên hay mất dấu vài khung; nối lại nếu hướng bay liền mạch.
    func joined(frame: Double) -> [[TrackPoint]] {
        func motion(_ a: ArraySlice<TrackPoint>, at t: Double) -> (Point2, Point2) {
            let ts = a.map { ($0.time - t) / frame }
            let x = BallTracker.polynomial(ts, a.map(\.position.x), 2), y = BallTracker.polynomial(ts, a.map(\.position.y), 2)
            return (Point2(x[0], y[0]), Point2(x[1], y[1]))
        }
        var result: [[TrackPoint]] = []
        for arc in self {
            guard let last = result.last, let end = last.last, arc[0].time - end.time < 0.2 else { result.append(arc); continue }
            let middle = (end.time + arc[0].time) / 2
            let (p, v) = motion(last.suffix(10), at: middle), (q, w) = motion(arc.prefix(10), at: middle)
            if p.distance(to: q) < 12, v.distance(to: w) < 2 { result[result.count - 1] += arc } else { result.append(arc) }
        }
        return result
    }

    /// Mỗi lúc chỉ có một quả bóng: chọn các đoạn không chồng thời gian sao cho tổng quãng đường lớn nhất.
    func pickedAsOneBall() -> [[TrackPoint]] {
        let arcs = sorted { $0[$0.count - 1].time < $1[$1.count - 1].time }
        guard !arcs.isEmpty else { return [] }
        func value(_ a: [TrackPoint]) -> Double {
            // Cộng theo số điểm để đoạn dài và mượt thắng các mẩu nhiễu ngắn.
            a[0].position.distance(to: a[a.count - 1].position) + 4 * Double(a.count)
        }
        var best = [Double](repeating: 0, count: arcs.count + 1)
        var previous = [Int](repeating: 0, count: arcs.count)
        for i in arcs.indices {
            let start = arcs[i][0].time + 0.035
            previous[i] = (0..<i).last { arcs[$0][arcs[$0].count - 1].time <= start }.map { $0 + 1 } ?? 0
            best[i + 1] = Swift.max(best[i], best[previous[i]] + value(arcs[i]))
        }
        var result: [[TrackPoint]] = [], i = arcs.count
        while i > 0 {
            if best[i] == best[i - 1] { i -= 1 } else { result.append(arcs[i - 1]); i = previous[i - 1] }
        }
        return result.reversed()
    }
}
