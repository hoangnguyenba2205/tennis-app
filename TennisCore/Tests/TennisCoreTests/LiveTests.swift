import XCTest
@testable import TennisCore

/// Trọng tài hai máy: trận giả lập có đáp án, hai máy quay ở hai đầu sân.
final class LiveTests: XCTestCase {
    typealias Rng = SystemLike
    struct SystemLike: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    }

    static func image(_ p: Vec3) -> Point2 {
        let f = 1450.0, a = 9 * Double.pi / 180
        let d = p - Vec3(0.8, -6, 3), zc = d.y * cos(a) - d.z * sin(a), yc = -(d.z * cos(a) + d.y * sin(a))
        return Point2(960 + f * d.x / zc, 540 + f * yc / zc)
    }
    static func turned(_ p: Vec3) -> Vec3 { Vec3(-p.x, Court.length - p.y, p.z) }

    /// Máy quay với 4 góc sân đánh dấu lệch vài điểm ảnh.
    func camera(_ tap: Double, _ rng: inout Rng) -> CameraModel {
        let preset = CalibrationPreset.serviceToBaseline
        let pts = preset.worldPoints.map { w -> Point2 in
            let p = Self.image(Vec3(w.x, w.y, 0))
            return Point2(p.x + .random(in: -tap...tap, using: &rng), p.y + .random(in: -tap...tap, using: &rng))
        }
        return CourtCalibration(preset: preset, imagePoints: pts, imageWidth: 1920, imageHeight: 1080).camera!
    }

    struct Truth { var verdict: Call.Verdict; var arcs: [[(t: Double, p: Vec3)]]; var hits: [Double]; var margin: Double }

    /// Một pha: giao bóng rồi đánh qua lại tới khi có người đánh hỏng hoặc không đỡ được.
    func rally(at t0: Double, server: CourtEnd, _ rng: inout Rng) -> Truth {
        var arcs: [[(t: Double, p: Vec3)]] = [], hits: [Double] = [], t = t0, from = server
        var p = Vec3(server == .home ? 1 : -1, server == .home ? 0 : Court.length, 2.6)
        let length = Int.random(in: 1...7, using: &rng)
        for i in 0..<length {
            let serve = i == 0, last = i == length - 1, dir = from == .home ? 1.0 : -1.0
            // Kết cục của cú cuối: ra ngoài, vào lưới, hay rơi trong sân mà không ai đỡ được.
            let fate = last ? Int.random(in: 0...2, using: &rng) : 2
            let depth = serve ? (fate == 0 ? 6.4 + Double.random(in: 0.1...1.5, using: &rng) : .random(in: 3.5...6.2, using: &rng))
                : (fate == 0 ? Court.netY + Double.random(in: 0.05...2, using: &rng) : .random(in: 5...11.7, using: &rng))
            let target = Vec3(.random(in: -3.6...3.6, using: &rng), Court.netY + dir * depth, 0.033)
            let speed = serve ? Double.random(in: 24...36, using: &rng) : .random(in: 17...27, using: &rng)
            let spin = serve ? -5.0 : [-6.0, -1, 4].randomElement(using: &rng)!
            // Tìm vận tốc để rơi đúng chỗ.
            let time = (target - p).length / speed * 1.15
            var v = Vec3((target.x - p.x) / time, (target.y - p.y) / time, -p.z / time + (9.81 - spin) * time / 2)
            for _ in 0..<8 {
                let f = BallFlight(t0: 0, p0: p, v0: v, spin: spin, error: 0), q = f.position(at: time)
                v = v + (target - q) * (1 / time)
            }
            if fate == 1 { v.z -= Double.random(in: 2.5...5, using: &rng) }
            hits.append(t + (from == .home ? 0.02 : 0.09))
            var arc: [(t: Double, p: Vec3)] = [], q = p, u = v, netted = false
            func fly(until stop: (Vec3) -> Bool) {
                while !stop(q) {
                    arc.append((t, q))
                    let old = q
                    for _ in 0..<4 { BallFlight.step(&q, &u, 1.0 / 240, spin: arcs.count >= 0 && u.z < 100 ? spin : 0) }
                    t += 1.0 / 60
                    if (old.y - Court.netY) * (q.y - Court.netY) <= 0, q.z < Court.netHeight(atX: q.x) { netted = true; return }
                }
            }
            fly { $0.z <= 0.033 }
            arcs.append(arc)
            if fate == 1, !netted { return rally(at: t0, server: server, &rng) }
            if netted {
                let v: Call.Verdict = serve ? .fault : .point(from.other)
                return Truth(verdict: v, arcs: arcs, hits: hits, margin: 9)
            }
            if fate == 0 {
                let m = depth - (serve ? 6.4 : Court.netY)
                // Bóng nảy tiếp ra sau.
                let bounce = after(q, u, t, 0.5); arcs.append(bounce)
                return Truth(verdict: serve ? .fault : .point(from.other), arcs: arcs, hits: hits, margin: m)
            }
            let bounce = after(q, u, t, last ? 0.7 : 0.45)
            arcs.append(bounce)
            t = bounce.last!.t + 0.03
            p = bounce.last!.p
            if last { return Truth(verdict: .point(from), arcs: arcs, hits: hits, margin: (serve ? 6.4 : Court.netY) - depth) }
            from = from.other
        }
        fatalError()
    }

    func after(_ q: Vec3, _ u: Vec3, _ t: Double, _ seconds: Double) -> [(t: Double, p: Vec3)] {
        var p = Vec3(q.x, q.y, 0.04), v = Vec3(u.x * 0.7, u.y * 0.65, -u.z * 0.75), t = t, out: [(t: Double, p: Vec3)] = []
        let end = t + seconds
        while t < end, p.z > 0.03 { out.append((t, p)); for _ in 0..<4 { BallFlight.step(&p, &v, 1.0 / 240) }; t += 1.0 / 60 }
        return out
    }

    /// Những gì một máy thấy. `miss`: phần đoạn bay mất hẳn; đầu đoạn hay bị khuất vài khung.
    func watch(_ r: Truth, _ cam: CameraModel, away: Bool, miss: Double, clock: Double, _ rng: inout Rng) -> [SeenStroke] {
        let arcs = r.arcs.compactMap { arc -> [TrackPoint]? in
            guard Double.random(in: 0...1, using: &rng) > miss else { return nil }
            let skip = Int.random(in: 0...8, using: &rng)
            let pts = arc.dropFirst(skip).compactMap { s -> TrackPoint? in
                let q = Self.image(away ? Self.turned(s.p) : s.p)
                guard q.x > 0, q.x < 1920, q.y > 0, q.y < 1080 else { return nil }
                return TrackPoint(time: s.t + clock, position: Point2(q.x + .random(in: -1...1, using: &rng), q.y + .random(in: -1...1, using: &rng)))
            }
            return pts.count >= 5 ? pts : nil
        }
        let near = r.hits.map { $0 + clock }
        return ShotBuilder(camera: cam, imageWidth: 1920).build(arcs: arcs, hits: near).compactMap { SeenStroke($0, camera: cam) }
    }

    private func dump(_ r: Truth, _ mine: [SeenStroke], _ theirs: [SeenStroke], _ c: Call) {
        func line(_ s: SeenStroke) -> String {
            String(format: "%.2f-%.2f ", s.start, s.end) + "\(s.from) " + (s.landing.map { String(format: "(%.1f %.1f ±%.2f)", $0.x, $0.y, s.spread?.y ?? 0) } ?? "-") + (s.sawBounce ? "nảy" : "") + (s.netClearance.map { String(format: " lưới %.2f", $0) } ?? "") + (s.lostPast.map { String(format: " mất %.1f", $0) } ?? "") + (s.isServe ? " GIAO" : "") + (s.speed.map { String(format: " %.0f", $0) } ?? "")
        }
        print("SAI \(r.verdict) lề \(r.margin) gọi \(c.verdict) \(c.reason) chắc \(c.isSure); cú thật", zip(r.hits, r.arcs.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)).map { String(format: "%.2f(%.1f %.1f)", $0, $1.last!.p.x, $1.last!.p.y) })
        for s in mine { print("SAI    chính", line(s)) }
        for s in theirs { print("SAI    phụ  ", line(s)) }
        for s in StrokeMerger.merge(mine, theirs) { print("SAI    gộp  ", line(s)) }
    }

    func testTwoPhonesBeatOne() {
        var all = (one: 0, two: 0, sure: 0, good: 0)
        for miss in (ProcessInfo.processInfo.environment["XEM"] != nil ? [0.0] : [0.0, 0.15, 0.3]) {
            let rallies = Int(ProcessInfo.processInfo.environment["SO_PHA"] ?? "") ?? 30, began = Date()
            var rng = Rng(s: 77), one = (right: 0, sure: 0, sureRight: 0), two = one, silent = 0, n = 0, wrong: [String] = []
            for i in 0..<rallies {
                let server: CourtEnd = i % 2 == 0 ? .home : .away
                let r = rally(at: 10, server: server, &rng)
                let a = camera(2, &rng), b = camera(2, &rng)
                let mine = watch(r, a, away: false, miss: miss, clock: 0, &rng)
                let theirs = watch(r, b, away: true, miss: miss, clock: 500.004, &rng).map { $0.flipped().shifted(by: -500) }
                n += 1
                let end = r.arcs.last!.last!.t + 5
                if let c = Referee().call(mine, hits: r.hits, server: server, through: end) {
                    let ok = c.verdict == r.verdict
                    one.right += ok ? 1 : 0; one.sure += c.isSure ? 1 : 0; one.sureRight += c.isSure && ok ? 1 : 0
                }
                if let c = Referee().call(StrokeMerger.merge(mine, theirs), hits: r.hits, server: server, through: end, isPair: true) {
                    let ok = c.verdict == r.verdict
                    if !ok, ProcessInfo.processInfo.environment["XEM"] != nil { dump(r, mine, theirs, c) }
                    two.right += ok ? 1 : 0; two.sure += c.isSure ? 1 : 0; two.sureRight += c.isSure && ok ? 1 : 0
                    if c.isSure, !ok { wrong.append("\(r.verdict) \(String(format: "%.2f", r.margin)) -> \(c.verdict) \(c.reason) \(String(format: "%.2f", c.margin ?? 0)) cú \(c.strokes)/\(r.hits.count)") }
                } else { silent += 1 }
            }
            print("SAISO sót \(miss): một máy đúng \(one.right)/\(n), chắc \(one.sureRight)/\(one.sure); hai máy đúng \(two.right)/\(n), chắc \(two.sureRight)/\(two.sure), im \(silent), \(Int(Date().timeIntervalSince(began))) giây"); fflush(stdout)
            for w in wrong.prefix(12) { print("SAISO    sai mà chắc:", w) }
            all.one += one.right; all.two += two.right; all.sure += two.sure; all.good += two.sureRight
        }
        XCTAssertGreaterThan(all.two, all.one)
        XCTAssertGreaterThan(Double(all.good), 0.93 * Double(all.sure))
        XCTAssertGreaterThan(all.sure, 15)
    }

    func testClocksAgreeDespiteSlowReplies() {
        var sync = ClockSync(), rng = Rng(s: 3)
        XCTAssertNil(sync.offset)
        for i in 0..<40 {
            let sent = Double(i), go = Double.random(in: 0.003...0.2, using: &rng), back = Double.random(in: 0.003...0.2, using: &rng)
            sync.add(sent: sent, remote: sent + go + 1234.5, received: sent + go + back)
        }
        XCTAssertEqual(sync.offset!, 1234.5, accuracy: sync.error!)
        XCTAssertLessThan(sync.error!, 0.04)
    }

    func testPacketsSurviveBrokenStream() throws {
        let score = LiveScore(match: Match(names: ["An", "Bình"]))
        let list: [LivePacket] = [.ping(sent: 1.5), .seen(strokes: [SeenStroke(start: 1, end: 2, from: .away, landing: Point2(1, 2))], hits: [1], through: 3), .score(score, closed: 2)]
        let all = try list.map { try $0.framed() }.reduce(Data(), +)
        var buffer = Data(), got = 0
        for byte in all { buffer.append(byte); got += try LivePacket.take(from: &buffer).count }
        XCTAssertEqual(got, 3)
        var junk = Data([255, 255, 255, 255, 0])
        XCTAssertThrowsError(try LivePacket.take(from: &junk))
    }

    func call(_ v: Call.Verdict, sure: Bool = true) -> Call { Call(verdict: v, reason: .out, isSure: sure, start: 0, end: 1, strokes: 2, server: .home, margin: nil) }

    /// Đổi sân sau game đầu thì cùng một đầu sân là điểm của người khác; sửa một điểm cũ thì tính lại hết.
    func testEndsChangeAndFixes() {
        var s = LiveScore(match: Match(names: ["An", "Bình"], rules: .init(setsToWin: 1)))
        XCTAssertEqual(s.serverEnd, .home)
        for _ in 0..<4 { s.add(call(.point(.home))) }
        XCTAssertEqual(s.match.state.games, [1, 0])
        XCTAssertEqual(s.end(of: .a), .away)
        XCTAssertEqual(s.serverEnd, .home, "Bình giao ở phía máy chính sau khi đổi sân")
        s.add(call(.point(.home)))
        XCTAssertEqual(s.match.state.points, [0, 1])
        s.fix(s.entries[4].id, .point(.a))
        XCTAssertEqual(s.match.state.points, [1, 0])
        s.fix(s.entries[4].id, nil)
        XCTAssertEqual(s.match.state.points, [0, 0])
        s.apply(.undo)
        XCTAssertEqual(s.entries.count, 4)
        XCTAssertEqual(s.add(call(.fault)).map { s.announcement(after: $0) }, "Ra ngoài. Giao quả hai")
        XCTAssertEqual(s.add(call(.point(.away), sure: false)).map { s.announcement(after: $0) }, "Ra ngoài. Chưa chắc, tạm tính cho An. không, 15")
    }

    func testTiebreakChangesEndsEverySixPoints() {
        var m = Match(rules: .init(setsToWin: 1))
        for g in 0..<12 { for _ in 0..<4 { m.point(to: g % 2 == 0 ? .a : .b) } }
        XCTAssertTrue(m.state.inTiebreak)
        XCTAssertEqual(m.state.endChanges, 6)
        for i in 0..<6 { m.point(to: i % 2 == 0 ? .a : .b) }
        XCTAssertEqual(m.state.endChanges, 7)
    }

    /// Chưa hết pha thì chưa gọi; bóng chuyền nhẹ lúc nghỉ không phải là pha.
    func testWaitsForTheEnd() {
        let serve = SeenStroke(start: 5, end: 6, from: .home, landing: Point2(-1, 17), spread: Point2(0.05, 0.1), sawBounce: true, netClearance: 0.4, speed: 120, isServe: true)
        XCTAssertNil(Referee().call([serve], server: .home, through: 7))
        XCTAssertEqual(Referee().call([serve], server: .home, through: 8)?.verdict, .point(.home))
        XCTAssertNil(Referee().call([serve], hits: [6.6], server: .home, through: 8), "còn nghe tiếng bóng thì chờ thêm")
        XCTAssertEqual(Referee().call([serve], hits: [6.6], server: .home, through: 10)?.isSure, false)
        XCTAssertNil(Referee().call([SeenStroke(start: 5, end: 6, from: .away, speed: 35)], server: .home, through: 20))
    }
}
