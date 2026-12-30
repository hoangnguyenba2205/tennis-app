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
    /// Tốc độ lúc rời vợt, km/h. Ước lượng.
    public var speed: Double?
    /// Gia tốc dọc do xoáy, m/s²; chỉ có khi thấy điểm nảy.
    public var spin: Double?
    /// Độ tin đây là một cú đánh thật, dùng khi cắt pha: cao khi thấy rõ bóng nảy, âm khi đường bay không giống cú đánh.
    /// nil: không biết sân nên không xét được.
    public var trust: Double?
    /// Chỗ bóng sẽ rơi nếu bay tiếp, tính từ đường bay khi không thấy lúc nảy. Kém chắc hơn `landing` nhiều.
    public var reach: Point2?
    /// Khoảng thời gian phải đoán từ lúc mất dấu bóng tới lúc rơi, giây.
    public var reachGap: Double?
    /// Chỗ bóng ở trên mặt sân lúc mất dấu, khi không thấy bóng nảy.
    public var lost: Point2?
    /// Bóng rời vợt trên cao như giao bóng.
    public var isServe: Bool?
    /// Lúc bóng nảy.
    public var bounceTime: Double?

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

/// Ghép các đoạn bay trên ảnh thành cú đánh: đoạn nào bắt đầu từ vợt, nảy ở đâu, đoạn nào là bóng bật lên sau khi nảy.
/// Mỗi đoạn được thử nhiều cách hiểu (người gần hay người xa đánh, cú thường hay giao bóng, có nảy ở giữa hay không);
/// cách nào khớp hình nhất mà vẫn hợp với chuyện đánh tennis thì chọn.
public struct ShotBuilder: Sendable {
    public var camera: CameraModel?
    public var imageWidth: Double
    public init(camera: CameraModel?, imageWidth: Double) {
        self.camera = camera
        self.imageWidth = imageWidth
    }

    /// Các mức chỉnh trên video thật có nhãn tốc độ.
    package struct Tuning: Sendable {
        package var noise = 1.0
        /// Người đánh đứng quanh vạch cuối sân, mét.
        package var nearY = -1.5, farY = 23.3, spreadY = 1.5
        package var contactZ = 1.0, spreadZ = 0.45, serveZ = 2.6, spreadServe = 0.3
        /// Xoáy thường gặp, m/s²: cú thường và giao bóng.
        package var spin = -1.0, spreadSpin = 3.0, serveSpin = -6.0, spreadServeSpin = 4.0, side = 3.0
        /// Tốc độ thường gặp, m/s. Để rộng, chỉ nhằm loại những cách hiểu vô lý.
        package var speed = 20.0, spreadSpeed = 9.0, serveSpeed = 28.0, spreadServeSpeed = 10.0
        /// Người ở xa đánh thì mấy khung đầu bóng lẫn vào người, thường thấy bóng muộn cỡ này.
        package var farLate = 0.3
        package var leastForward = 7.0, leastSeen = 0.3, leastHeard = 0.12
        package var servePenalty = 6.5, bouncePenalty = 20.0, junctionPenalty = -6.0, latePenalty = 10.0, reboundPenalty = 4.0
        /// Sai lệch tối đa mỗi điểm để còn tin là bóng.
        package var worst = 9.0
        package var trace = false
        package init() {}
    }
    package var tuning = Tuning()

    private struct Reading {
        var flight: BallFlight
        var score: Double
        /// Chỗ nảy và số điểm của đoạn nằm trước lúc nảy.
        var landing: (time: Double, spot: Point2, count: Int)?
        var usesNext = false
        var contact: Double
        var isHeard = false
        /// Thấy rõ bóng đi xuống rồi bật lên trên ảnh.
        var bounceSeen = false
        var isServe = false
    }

    /// `hits`: thời điểm các tiếng va, dùng để biết bóng rời vợt lúc nào khi mấy khung đầu bị khuất.
    public func build(arcs: [[TrackPoint]], hits: [Double] = []) -> [Shot] {
        let sorted = arcs.filter { $0.count >= 5 }.sorted { $0[0].time < $1[0].time }
        guard let camera else { return sorted.map { Shot(points: $0) } }
        var previous: (arc: [TrackPoint], reading: Reading)?
        var shots: [Shot] = [], used = Set<Int>()
        for (i, piece) in sorted.enumerated() where !used.contains(i) {
            let next = i + 1 < sorted.count ? sorted[i + 1] : nil
            var arc = piece
            if let last = previous, continues(piece, last, camera) {
                // Nối xong mà không còn khớp đường bay nào thì thôi, để hai đoạn riêng.
                if read(last.arc + piece, next, heard: [], mayServe: true, camera) != nil {
                    arc = last.arc + piece
                    shots.removeLast()
                }
            }
            previous = nil
            // Lâu không có bóng thì cú này có thể là giao bóng.
            let starts = shots.last.map { arc[0].time - $0.end > 2.5 } ?? true
            let heard = hits.filter { $0 > arc[0].time - 0.4 && $0 < arc[0].time + 0.1 }
            let reading = read(arc, next, heard: heard, mayServe: starts, camera)
            let rebound = asRebound(arc, camera)
            if tuning.trace {
                let last = arc[arc.count - 1].time
                print(String(format: "TRACE %.2f-%.2f n%d chạm %.2f", arc[0].time, last, arc.count, reading?.contact ?? 0), "đọc", reading.map { String(format: "%.1f v%.0f nảy %@ kế %@", $0.score / Double(arc.count), $0.flight.velocity(at: $0.contact).length * 3.6 * ($0.flight.v0.y > 0 ? 1 : -1), $0.landing.map { String(format: "%.2f", $0.time) } ?? "-", $0.usesNext ? "có" : "-") } ?? "không",
                      "bật", rebound.map { String(format: "%.1f v%.0f", $0.score / Double(arc.count), $0.flight.v0.length * 3.6) } ?? "không")
            }
            if let rebound, rebound.score < (reading?.score ?? .infinity) {
                // Bóng bật lên từ mặt sân: phần sau của cú trước.
                if let last = shots.indices.last, arc[0].time - shots[last].end < 0.6,
                   shots[last].awayFromCamera == nil || shots[last].awayFromCamera == (rebound.flight.v0.y > 0) {
                    let before = shots[last].points.suffix(3)
                    let falling = before.last!.position.y - before.first!.position.y
                    if falling > 0, arc[2].position.y - arc[0].position.y < falling, shots[last].trust == 0.5 { shots[last].trust = 1 }
                    shots[last].points += arc
                    if shots[last].landing == nil, let spot = rebound.landing?.spot { shots[last].landing = spot }
                } else {
                    var lone = Shot(points: arc, awayFromCamera: rebound.flight.v0.y > 0, landing: rebound.landing?.spot)
                    lone.trust = -0.4
                    shots.append(lone)
                }
                continue
            }
            guard let reading else { continue }
            shots.append(shot(arc, reading, camera))
            previous = (arc, reading)
            if reading.usesNext, let next { shots[shots.count - 1].points += next; used.insert(i + 1) }
        }
        // Người ở xa đánh mà không thấy bóng nảy thì sai số quá lớn (1/3 số cú lệch trên 30 km/h), nên không đưa ra.
        for i in shots.indices where shots[i].awayFromCamera == false && shots[i].landing == nil { shots[i].speed = nil }
        return shots
    }

    /// Bóng khuất sau lưới hoặc trùng nền thì một đường bay bị đứt làm hai. Đoạn sau nằm đúng trên đường bay đã tính
    /// của đoạn trước thì là cùng một cú, nối lại để không đếm thành hai.
    private func continues(_ arc: [TrackPoint], _ before: (arc: [TrackPoint], reading: Reading), _ camera: CameraModel) -> Bool {
        let end = before.arc[before.arc.count - 1].time, gap = arc[0].time - end
        guard before.reading.landing == nil, gap > 0, gap < 0.3 else { return false }
        let head = arc.prefix(8), places = before.reading.flight.positions(at: head.map(\.time))
        return zip(head, places).allSatisfy { p, q in
            // Càng xa chỗ đứt thì phần kéo dài càng kém chắc.
            q.z > -0.2 && (camera.project(q).map { $0.distance(to: p.position) } ?? .infinity) < imageWidth * (0.003 + 0.02 * (p.time - end))
        }
    }

    // MARK: Các cách hiểu một đoạn bay

    private func read(_ arc: [TrackPoint], _ next: [TrackPoint]?, heard: [Double], mayServe: Bool, _ camera: CameraModel) -> Reading? {
        let k = tuning
        var best: Reading?
        for near in [true, false] {
            // Tiếng tới micro muộn: người gần cách máy khoảng 7 m, người xa khoảng 30 m.
            let start = arc[0].time, travel = near ? 0.02 : 0.09
            let contacts = heard.map { min($0 - travel, start) } + (heard.isEmpty ? (near ? [start - 0.03] : [start - 0.03, start - k.farLate]) : [])
                + (k.latePenalty < 50 ? [start - 0.2, start - 0.4] : [])
            for contact in contacts { for serve in [false, true] {
                let hints = [BallFlight.Hint(time: contact, axis: 1, value: near ? k.nearY : k.farY, spread: k.spreadY),
                             BallFlight.Hint(time: contact, axis: 2, value: serve ? k.serveZ : k.contactZ, spread: serve ? k.spreadServe : k.spreadZ)]
                // Không nghe thấy gì ở lúc đó mà cho rằng bóng đã bay một quãng rồi mới thấy: phải khớp hơn hẳn mới tin.
                let isGuess = contact < start - 0.1 && !heard.contains { abs($0 - travel - contact) < 0.01 } && !(contact == start - k.farLate && !near)
                let base = (serve && !mayServe ? k.servePenalty : 0) + (isGuess ? k.latePenalty : 0)
                func consider(_ count: Int, _ bounce: TrackPoint?, _ after: ArraySlice<TrackPoint>, usesNext: Bool) {
                    guard count >= 4 else { return }
                    var all = hints, landing: Point2?
                    if let bounce {
                        guard let spot = camera.ground(bounce.position), spot.y > -6, spot.y < Court.length + 6, abs(spot.x) < 8 else { return }
                        landing = spot
                        all += [(0, spot.x), (1, spot.y), (2, 0.033)].map { BallFlight.Hint(time: bounce.time, axis: $0, value: $1, spread: 0.05) }
                    }
                    guard let fit = BallFlight.fit(arc[..<count], camera: camera, forward: near, hints: all, spin: serve ? (k.serveSpin, k.spreadServeSpin) : (k.spin, k.spreadSpin), side: k.side,
                                                       speed: serve ? (k.serveSpeed, k.spreadServeSpeed) : (k.speed, k.spreadSpeed), noise: k.noise),
                          (fit.flight.v0.y > 0) == near else { return }
                    var cost = fit.cost + base
                    if let bounce, let spot = landing {
                        cost += usesNext ? k.junctionPenalty : k.bouncePenalty
                        if after.count >= 4 {
                            guard let up = self.rebound(after, at: bounce.time, spot, from: fit.flight, camera) else { return }
                            // Đoạn kế là đoạn riêng, cách hiểu không nảy khỏi phải giải thích nó, nên chỉ tính phần lệch hơn mức nhiễu.
                            let usual = max(1, fit.cost / Double(count)) * Double(min(40, after.count))
                            cost += up.shape + (usesNext ? max(0, up.misfit - usual) : up.misfit)
                        }
                    }
                    if cost < best?.score ?? .infinity {
                        best = Reading(flight: fit.flight, score: cost, landing: bounce.flatMap { b in landing.map { (b.time, $0, count) } }, usesNext: usesNext, contact: contact, isHeard: !heard.isEmpty, isServe: serve)
                    }
                }
                consider(arc.count, nil, [], usesNext: false)
                // Nảy ngay trong đoạn: thử những chỗ bóng đang xuống rồi lên trên ảnh.
                for i in kinks(arc) { consider(i + 1, arc[i], arc[(i + 1)...], usesNext: false) }
                if let next {
                    for b in junctions(arc, next) { consider(arc.count, b, next[...], usesNext: true) }
                }
            } }
        }
        if best?.usesNext == true, let next {
            let falling = arc[arc.count - 1].position.y - arc[arc.count - 3].position.y
            best!.bounceSeen = falling > 0 && next[2].position.y - next[0].position.y < falling
        }
        guard let best, best.score / Double(arc.count) < k.worst, isPlausible(best, arc) else { return nil }
        return best
    }

    /// Bóng bật lên từ mặt sân mà không thấy lúc nảy.
    private func asRebound(_ arc: [TrackPoint], _ camera: CameraModel) -> Reading? {
        let k = tuning, start = arc[0]
        var best: Reading?
        for dt in [0.0, 0.05] { for forward in [true, false] {
            guard let fit = BallFlight.fit(arc[...], camera: camera, forward: forward, hints: [.init(time: start.time - dt, axis: 2, value: 0.033, spread: 0.05),
                                           .init(time: start.time - dt, axis: 1, value: forward ? 18 : 6, spread: 5)],
                                           spin: (0, k.spreadSpin), side: k.side, speed: (12, 6), noise: k.noise) else { continue }
            let spot = fit.flight.position(at: start.time - dt), v = fit.flight.velocity(at: start.time - dt)
            guard v.z > 1, v.z < 11, abs(v.y) < 25, v.length > 3, spot.y > -4, spot.y < Court.length + 4, abs(spot.x) < 8 else { continue }
            // Hai điều biết trước của cú đánh cũng tốn cỡ 2 điểm, nên cộng cho công bằng.
            let score = fit.cost + k.reboundPenalty
            if score < best?.score ?? .infinity {
                best = Reading(flight: fit.flight, score: score, landing: (start.time - dt, Point2(spot.x, spot.y), 0), contact: start.time)
            }
        } }
        guard let best, best.score / Double(arc.count) < k.worst else { return nil }
        return best
    }

    /// Đoạn sau khi nảy phải bật lên từ đúng chỗ đó, cùng hướng, chậm lại vừa phải. Trả về phần cộng vào điểm lệch.
    private func rebound(_ after: ArraySlice<TrackPoint>, at time: Double, _ spot: Point2, from before: BallFlight, _ camera: CameraModel) -> (misfit: Double, shape: Double)? {
        let hints = [(0, spot.x), (1, spot.y), (2, 0.033)].map { BallFlight.Hint(time: time, axis: $0, value: $1, spread: 0.1) }
        guard let fit = BallFlight.fit(after.prefix(40), camera: camera, forward: before.v0.y > 0, hints: hints,
                                       spin: (0, tuning.spreadSpin), side: tuning.side, speed: (12, 6), noise: tuning.noise) else { return nil }
        let v = before.velocity(at: time), u = fit.flight.velocity(at: time)
        guard v.z < 0, u.z > 0, v.y * u.y > 0 else { return nil }
        let flatIn = hypot(v.x, v.y), flatOut = hypot(u.x, u.y)
        let lift: Double = u.z / abs(v.z), keep: Double = flatOut / flatIn
        let up: Double = (lift - 0.75) / 0.2, slow: Double = (keep - 0.65) / 0.2
        let turnIn: Double = v.x / v.y, turnOut: Double = u.x / u.y, turn: Double = (turnOut - turnIn) / 0.15
        let limit = tuning.worst * Double(after.prefix(40).count)
        return (min(fit.cost, limit), up * up + slow * slow + turn * turn)
    }

    /// Chỗ có thể là điểm nảy bên trong một đoạn: vận tốc dọc trên ảnh đổi lên phía trên rõ nhất.
    private func kinks(_ a: [TrackPoint]) -> [Int] {
        guard a.count >= 10 else { return [] }
        func slope(_ r: Range<Int>) -> Double {
            let t = r.map { a[$0].time - a[r.lowerBound].time }
            return BallTracker.polynomial(t, r.map { a[$0].position.y }, 1)[1]
        }
        var scored: [(Int, Double)] = []
        for i in 4..<(a.count - 5) {
            let turn = slope(max(0, i - 4)..<(i + 1)) - slope((i + 1)..<min(a.count, i + 6))
            if turn > 60 { scored.append((i, turn)) }
        }
        var picked: [Int] = []
        for (i, _) in scored.sorted(by: { $0.1 > $1.1 }) where picked.allSatisfy({ abs($0 - i) > 3 }) && picked.count < 3 { picked.append(i) }
        return picked.flatMap { [$0 - 1, $0, $0 + 1] }.filter { $0 >= 3 && $0 < a.count - 4 }
    }

    /// Chỗ nảy nằm giữa hai đoạn: kéo dài cả hai tới lúc gặp nhau.
    private func junctions(_ a: [TrackPoint], _ b: [TrackPoint]) -> [TrackPoint] {
        let end = a[a.count - 1], start = b[0], gap = start.time - end.time
        guard gap > -0.05, gap < 0.45, end.position.distance(to: start.position) < imageWidth * (0.03 + 0.25 * max(0, gap)) else { return [] }
        let tail = a.suffix(8), head = b.prefix(8)
        func at(_ p: ArraySlice<TrackPoint>, _ t: Double) -> Point2 {
            let ts = p.map { $0.time - end.time }, order = 1
            let x = BallTracker.polynomial(ts, p.map(\.position.x), order), y = BallTracker.polynomial(ts, p.map(\.position.y), order)
            return Point2(x[0] + x[1] * (t - end.time), y[0] + y[1] * (t - end.time))
        }
        if gap < 0.03 { return [end, start] }
        // Lúc hai đường gần nhau nhất, và hai lúc ở hai bên.
        let times = stride(from: end.time, through: start.time, by: max(0.008, gap / 12)).map { $0 }
        guard let meet = times.min(by: { at(tail, $0).distance(to: at(head, $0)) < at(tail, $1).distance(to: at(head, $1)) }) else { return [] }
        return [meet, meet - gap / 5, meet + gap / 5].filter { $0 >= end.time && $0 <= start.time }.map { t in
            let p = at(tail, t), q = at(head, t), w = (t - end.time) / gap
            return TrackPoint(time: t, position: Point2(p.x * (1 - w) + q.x * w, p.y * (1 - w) + q.y * w))
        }
    }

    private func isPlausible(_ r: Reading, _ arc: [TrackPoint]) -> Bool {
        let end = r.landing?.time ?? arc[arc.count - 1].time
        let p = r.flight.position(at: r.contact), q = r.flight.position(at: end), v = r.flight.velocity(at: r.contact)
        return v.length > 4 && v.length < 70 && p.z > -0.3 && p.z < 4 && q.z > -0.6 && abs(p.x) < 9 && abs(q.x) < 9
            && p.y > -8 && p.y < Court.length + 8 && abs(r.flight.spin) < 20
    }

    private func shot(_ arc: [TrackPoint], _ r: Reading, _ camera: CameraModel) -> Shot {
        var s = Shot(points: arc, landing: r.landing?.spot)
        let flight = r.flight
        s.awayFromCamera = flight.v0.y > 0
        s.trust = -0.4
        // Tốc độ lúc rời vợt, không phải lúc bắt đầu thấy bóng: bóng chậm đi khoảng 1/5 chỉ trong nửa giây đầu.
        // Đoạn quá ngắn hoặc bóng gần như chỉ lên xuống (tung bóng, nhồi bóng) thì không phải cú đánh đáng đo.
        let v = flight.velocity(at: r.contact), seen = (r.landing?.time ?? arc[arc.count - 1].time) - arc[0].time
        guard abs(v.y) > tuning.leastForward, seen >= (r.isHeard ? tuning.leastHeard : tuning.leastSeen) else { s.landing = nil; return s }
        s.trust = 0.5 + (r.bounceSeen ? 0.5 : 0)
        s.speed = v.length * 3.6
        s.isServe = r.isServe
        s.bounceTime = r.landing?.time
        if r.landing != nil { s.spin = flight.spin } else {
            let last = arc[arc.count - 1].time
            var time = last, p = flight.position(at: last), u = flight.velocity(at: last)
            while p.z > 0.033, time < last + 1.5 { BallFlight.step(&p, &u, 0.01, spin: flight.spin, side: flight.side); time += 0.01 }
            let gone = flight.position(at: last)
            s.lost = Point2(gone.x, gone.y)
            if p.z <= 0.05 { s.reach = Point2(p.x, p.y); s.reachGap = time - last }
        }
        // Lúc bóng qua mặt phẳng lưới, chỉ trong đoạn thực sự nhìn thấy (nới 0,15 s).
        let end = (r.landing?.time ?? arc[arc.count - 1].time) + 0.15
        var t = r.contact, previous = flight.position(at: t)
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
}
