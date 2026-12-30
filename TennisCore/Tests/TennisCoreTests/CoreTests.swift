import XCTest
@testable import TennisCore

struct Rng: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
}

final class CoreTests: XCTestCase {
    let rate = 16000.0

    /// Âm thanh giả: nhiễu nền + tiếng nói (chuỗi hài điều biên chậm) + tiếng va tắt dần.
    func audio(duration: Double, hits: [(Double, Double)], talk: ClosedRange<Double>? = nil) -> [Float] {
        var rng = Rng(s: 42)
        var x = (0..<Int(duration * rate)).map { _ in Float.random(in: -0.004...0.004, using: &rng) }
        if let talk {
            for i in Int(talk.lowerBound * rate)..<Int(talk.upperBound * rate) {
                let t = Double(i) / rate
                let am = 0.5 + 0.5 * sin(2 * .pi * 3 * t)
                x[i] += Float(0.05 * am * (sin(2 * .pi * 180 * t) + 0.5 * sin(2 * .pi * 1500 * t)))
            }
        }
        for (time, amp) in hits {
            let s = Int(time * rate)
            for k in 0..<Int(0.06 * rate) where s + k < x.count {
                let t = Double(k) / rate
                x[s + k] += Float(amp * exp(-t / 0.008) * (sin(2 * .pi * 2300 * t) + Double.random(in: -0.6...0.6, using: &rng)))
            }
        }
        return x
    }

    func detect(_ x: [Float]) -> [Hit] {
        var d = AudioHitDetector(sampleRate: rate)
        for s in stride(from: 0, to: x.count, by: 5000) { d.append(Array(x[s..<min(s + 5000, x.count)])) }
        return d.finish()
    }

    func testCutsRalliesAndSkipsTalking() {
        let a = [10.0, 11.3, 12.7, 14.0, 15.4], b = [50.0, 51.2, 52.5]
        let x = audio(duration: 80, hits: (a + b).map { ($0, 0.4) }, talk: 25...40)
        let r = RallySegmenter().segment(hits: detect(x), duration: 80)
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r[0].start, 8, accuracy: 0.1)
        XCTAssertEqual(r[0].end, 16.9, accuracy: 0.1)
        XCTAssertEqual(r[0].hits.count, 5)
        XCTAssertEqual(r[1].hits.count, 3)
    }

    func testQuietNeighbourCourtIsDropped() {
        let mine = [(10.0, 0.5), (11.4, 0.1), (12.8, 0.5), (14.1, 0.1)]
        let other = [(40.0, 0.04), (41.3, 0.04), (42.6, 0.04)]
        let hits = detect(audio(duration: 60, hits: mine + other))
        XCTAssertGreaterThan(hits.count, 5, "phải nghe được cả sân bên thì test mới có ý nghĩa")
        XCTAssertEqual(RallySegmenter().segment(hits: hits, duration: 60).count, 1)
    }

    func testServeBouncesAreTrimmed() {
        let hits = [5.0, 5.6, 6.2, 6.8].map { Hit(time: $0, strength: 16) }
            + [9.5, 10.8, 12.1].map { Hit(time: $0, strength: 35) }
        let r = RallySegmenter().segment(hits: hits, duration: 30)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].start, 7.5, accuracy: 0.01)
    }

    func testRalliesNeverOverlap() {
        let hits = [5.0, 6.2, 10.0, 11.2].map { Hit(time: $0, strength: 30) }
        var s = RallySegmenter(); s.maxGap = 3; s.postRoll = 3; s.preRoll = 3
        let r = s.segment(hits: hits, duration: 30)
        XCTAssertEqual(r.count, 2)
        XCTAssertLessThanOrEqual(r[0].end, r[1].start)
    }

    // MARK: Camera

    /// Máy quay sau vạch cuối sân 6 m, cao `height` m, chúi xuống `pitch` độ, lệch `yaw` độ.
    func project(_ p: Vec3, height: Double = 3, pitch: Double = 9, yaw: Double = 3) -> Point2 {
        let f = 1450.0, a = pitch * .pi / 180, b = yaw * .pi / 180
        let d = p - Vec3(0.8, -6, height)
        let x1 = d.x * cos(b) - d.y * sin(b), y1 = d.x * sin(b) + d.y * cos(b)
        let zc = y1 * cos(a) - d.z * sin(a), yc = -(d.z * cos(a) + y1 * sin(a))
        return Point2(960 + f * x1 / zc, 540 + f * yc / zc)
    }

    func camera(_ preset: CalibrationPreset = .singles, height: Double = 3, tapError: Double = 0) -> CameraModel? {
        var rng = Rng(s: 9)
        let pts = preset.worldPoints.map { w -> Point2 in
            let p = project(Vec3(w.x, w.y, 0), height: height)
            return Point2(p.x + .random(in: -1...1, using: &rng) * tapError, p.y + .random(in: -1...1, using: &rng) * tapError)
        }
        return CourtCalibration(preset: preset, imagePoints: pts, imageWidth: 1920, imageHeight: 1080).camera
    }

    func testCameraRecovery() throws {
        for preset in CalibrationPreset.allCases {
            let c = try XCTUnwrap(camera(preset))
            XCTAssertEqual(c.focalLength, 1450, accuracy: 1)
            XCTAssertEqual(c.position.z, 3, accuracy: 0.01)
            let q = Vec3(2, 15, 1.7)
            XCTAssertLessThan(try XCTUnwrap(c.project(q)).distance(to: project(q)), 0.5)
            let g = try XCTUnwrap(c.ground(project(Vec3(-1, 20, 0))))
            XCTAssertEqual(g.x, -1, accuracy: 0.01)
            XCTAssertEqual(g.y, 20, accuracy: 0.01)
        }
    }

    func testNonsenseTapsAreRejected() {
        let same = [Point2](repeating: Point2(5, 5), count: 4)
        XCTAssertNil(CourtCalibration(preset: .singles, imagePoints: same, imageWidth: 1920, imageHeight: 1080).camera)
    }

    // MARK: Đường bóng

    /// Bay có lực cản, `spin` là gia tốc kéo xuống thêm do xoáy lên (m/s²).
    func fly(from p: Vec3, v: Vec3, start: Double, spin: Double = 0, noise: Double, height: Double = 3,
             rng: inout Rng) -> (points: [TrackPoint], landing: Vec3, clearance: Double) {
        var p = p, v = v, t = start, out: [TrackPoint] = [], clearance = Double.nan, n = 0
        while p.z > 0.033 {
            if n % 16 == 0 {   // 1/960 s mỗi bước -> 60 hình/giây
                let q = project(p, height: height)
                out.append(TrackPoint(time: t, position: Point2(q.x + .random(in: -noise...noise, using: &rng),
                                                                q.y + .random(in: -noise...noise, using: &rng))))
            }
            let old = p
            BallFlight.step(&p, &v, 1.0 / 960)
            v.z -= spin / 960
            if (old.y - Court.netY) * (p.y - Court.netY) <= 0 { clearance = p.z - Court.netHeight(atX: p.x) }
            t += 1.0 / 960; n += 1
        }
        return (out, p, clearance)
    }

    func testShotHeightDepthAndRebound() throws {
        var rng = Rng(s: 7)
        let a = fly(from: Vec3(1, 0.5, 0.9), v: Vec3(-1, 24, 6), start: 1, noise: 1, rng: &rng)
        let b = fly(from: Vec3(a.landing.x, a.landing.y, 0.04), v: Vec3(-0.6, 11, 5), start: a.points.last!.time + 1 / 60,
                    noise: 1, rng: &rng)
        let shots = ShotBuilder(camera: camera(tapError: 2), imageWidth: 1920).build(arcs: [a.points, b.points])
        XCTAssertEqual(shots.count, 1, "đoạn sau khi nảy thuộc cùng cú đánh")
        let s = try XCTUnwrap(shots.first)
        XCTAssertEqual(s.awayFromCamera, true)
        XCTAssertEqual(try XCTUnwrap(s.netClearance), a.clearance, accuracy: 0.4)
        XCTAssertEqual(try XCTUnwrap(s.landing).y, a.landing.y, accuracy: 1.0)
        XCTAssertNotNil(s.depthClass)
        XCTAssertEqual(try XCTUnwrap(s.speed) / 3.6, Vec3(-1, 24, 6).length, accuracy: 2.5)
    }

    /// Bóng khuất một đoạn giữa đường bay: vẫn là một cú.
    func testBrokenFlightIsOneShot() throws {
        var rng = Rng(s: 5)
        let p = fly(from: Vec3(1, 0, 1), v: Vec3(-1, 24, 6), start: 1, noise: 0.5, rng: &rng).points
        let shots = ShotBuilder(camera: camera(), imageWidth: 1920).build(arcs: [Array(p.prefix(30)), Array(p.dropFirst(38))], hits: [1.02])
        XCTAssertEqual(shots.count, 1)
        XCTAssertEqual(try XCTUnwrap(shots.first?.speed) / 3.6, 24.8, accuracy: 3.5)
    }

    /// Không thấy bóng nảy: người ở gần vẫn có tốc độ, người ở xa thì không đưa ra vì sai số quá lớn.
    func testSpeedWithoutBounce() throws {
        var rng = Rng(s: 5)
        let near = fly(from: Vec3(1, 0, 1), v: Vec3(-1, 24, 6), start: 1, noise: 0.5, rng: &rng).points
        let far = fly(from: Vec3(1, 23, 1), v: Vec3(-1, -24, 6), start: 5, noise: 0.5, rng: &rng).points
        let shots = ShotBuilder(camera: camera(), imageWidth: 1920).build(arcs: [Array(near.prefix(40)), Array(far.prefix(40))], hits: [1.02, 5.09])
        XCTAssertEqual(shots.map(\.awayFromCamera), [true, false])
        XCTAssertEqual(try XCTUnwrap(shots.first?.speed) / 3.6, 24.8, accuracy: 3.5)
        XCTAssertNil(shots.last?.speed)
    }

    /// In sai số trong nhiều điều kiện để biết giới hạn thật của phương pháp.
    func testReportAccuracy() throws {
        // tên, độ cao máy, nhiễu điểm bóng (px), lệch khi chạm góc sân (px), phần đầu cú bị mất, có thấy nảy không
        let cases: [(String, Double, Double, Double, Double, Bool)] = [
            ("lý tưởng", 3, 0.3, 0, 0, true), ("thường", 3, 1, 3, 0, true), ("mất 30% đầu", 3, 1, 3, 0.3, true),
            ("máy thấp 1,5 m", 1.5, 1, 3, 0, true), ("không thấy nảy", 3, 1, 3, 0, false)]
        for (name, height, noise, tap, lost, seesBounce) in cases {
            var rng = Rng(s: 11), net: [Double] = [], depth: [Double] = [], speed: [Double] = [], total = 0, right = 0, spins = 0
            let cam = try XCTUnwrap(camera(height: height, tapError: tap))
            for i in 0..<120 {
                let spin = [-6.0, 0, 5][i % 3]
                let v = Vec3(.random(in: -3...3, using: &rng), .random(in: 18...30, using: &rng), .random(in: 2.5...6.5, using: &rng))
                let a = fly(from: Vec3(.random(in: -3...3, using: &rng), 0.5, 0.9), v: v, start: Double(i) * 5,
                            spin: -spin, noise: noise, height: height, rng: &rng)
                guard a.clearance > 0.05, a.landing.y < Court.length + 3 else { continue }
                total += 1
                let b = fly(from: Vec3(a.landing.x, a.landing.y, 0.04), v: Vec3(v.x / 2, 11, 5),
                            start: a.points.last!.time + 1 / 60, noise: noise, height: height, rng: &rng)
                let seen = Array(a.points.dropFirst(Int(Double(a.points.count) * lost)))
                let part = seesBounce ? [seen, b.points] : [Array(seen.prefix(seen.count * 2 / 3))]
                guard let s = ShotBuilder(camera: cam, imageWidth: 1920).build(arcs: part).first else { continue }
                if let c = s.netClearance { net.append(abs(c - a.clearance)) }
                if let l = s.landing { depth.append(abs(l.y - a.landing.y)) }
                if let k = s.speed, lost == 0 { speed.append(abs(k / 3.6 / v.length - 1) * 100) }
                if let k = s.spinClass { spins += 1; if k == [.topspin, .flat, .slice][i % 3] { right += 1 } }
            }
            func q(_ x: [Double]) -> String {
                let y = x.sorted()
                return y.isEmpty ? "-" : String(format: "%.2f/%.2f (n=%d)", y[y.count / 2], y[y.count * 9 / 10], y.count)
            }
            print("SAISO \(name) [\(total)]: lưới m \(q(net)); sâu m \(q(depth)); tốc độ % \(q(speed)); xoáy đúng \(right)/\(spins)")
            XCTAssertGreaterThan(net.count, total / 3, name)
        }
    }

    func testWithoutCourtStillDrawsArcs() {
        let arc = (0..<8).map { TrackPoint(time: Double($0) / 60, position: Point2(Double($0) * 10, 100)) }
        let shots = ShotBuilder(camera: nil, imageWidth: 1920).build(arcs: [arc])
        XCTAssertEqual(shots.count, 1)
        XCTAssertNil(shots[0].netClearance)
    }

    func testTracksBallNextToMovingPerson() {
        let w = 640, h = 360
        var tracker = BallTracker(width: w, height: h)
        func ball(_ i: Int) -> Point2 {   // bay lên rồi rơi, nảy ở khung 40
            let t = Double(i)
            return i <= 40 ? Point2(100 + 5 * t, 250 - 8 * t + 0.2 * t * t) : Point2(300 + 4 * (t - 40), 250 - 6 * (t - 40) + 0.2 * pow(t - 40, 2))
        }
        for i in 0..<66 {
            var frame = [UInt8](repeating: 90, count: w * h)
            func box(_ x: Int, _ y: Int, _ bw: Int, _ bh: Int, _ v: UInt8) {
                for yy in max(0, y)..<min(h, y + bh) { for xx in max(0, x)..<min(w, x + bw) { frame[yy * w + xx] = v } }
            }
            let sway = Int(20 * sin(Double(i) / 6))
            box(500 + sway, 150, 40, 90, 160); box(480 + 2 * sway, 180, 18, 8, 200); box(545 - sway, 190, 18, 8, 40)
            let p = ball(i)
            box(Int(p.x.rounded()) - 2, Int(p.y.rounded()) - 2, 5, 5, 220)
            tracker.add(luma: frame, stride: w, time: Double(i) / 60)
        }
        let arcs = tracker.finish()
        XCTAssertEqual(arcs.count, 2, "một cung trước và một cung sau khi nảy")
        for p in arcs.flatMap({ $0 }) {
            XCTAssertLessThan(p.position.distance(to: ball(Int((p.time * 60).rounded()))), 2)
        }
        XCTAssertGreaterThan(arcs.map(\.count).reduce(0, +), 45)
    }

    /// Video 30 hình/giây, sân bên cạnh cũng đang đánh, có người vung tay ngay chỗ bóng bay tới.
    func testFollowsOwnCourtAtThirtyFrames() throws {
        var rng = Rng(s: 3)
        let main = fly(from: Vec3(-1, 22, 1), v: Vec3(1.2, -20, 5.5), start: 0.4, noise: 0, rng: &rng)
        let rebound = fly(from: Vec3(main.landing.x, main.landing.y, 0.04), v: Vec3(0.8, -10, 5), start: main.points.last!.time + 1 / 60, noise: 0, rng: &rng)
        let other = fly(from: Vec3(16, 2, 1), v: Vec3(-0.5, 16, 7), start: 0.2, noise: 0, rng: &rng)
        let own = main.points + rebound.points
        let w = 1920, h = 1080, cam = try XCTUnwrap(camera())
        var settings = BallTracker.Settings()
        settings.gap = 2; settings.frameRate = 30; settings.camera = cam
        var tracker = BallTracker(width: w, height: h, settings: settings)
        for i in 0..<75 {
            let t = Double(i) / 30
            var frame = [UInt8](repeating: 90, count: w * h)
            func box(_ c: Point2, _ bw: Int, _ bh: Int, _ v: UInt8) {
                let x = Int(c.x.rounded()) - bw / 2, y = Int(c.y.rounded()) - bh / 2
                for yy in max(0, y)..<max(0, y, min(h, y + bh)) { for xx in max(0, x)..<max(0, x, min(w, x + bw)) { frame[yy * w + xx] = v } }
            }
            let end = own.last!.position
            box(Point2(end.x + 40 + 25 * sin(Double(i) / 3), end.y + 150), 90, 260, 170)
            for points in [own, other.points] {
                if let p = points.min(by: { abs($0.time - t) < abs($1.time - t) }), abs(p.time - t) < 0.01 { box(p.position, 7, 7, 225) }
            }
            tracker.add(luma: frame, stride: w, time: t)
        }
        let arcs = tracker.finish()
        let found = arcs.flatMap { $0 }
        XCTAssertGreaterThan(found.count, 25)
        for p in found {
            let near = own.min { abs($0.time - p.time) < abs($1.time - p.time) }!
            XCTAssertLessThan(p.position.distance(to: near.position), 25, "lúc \(p.time) bám nhầm vật khác")
        }
        let shot = try XCTUnwrap(ShotBuilder(camera: cam, imageWidth: Double(w)).build(arcs: arcs).first { $0.landing != nil })
        XCTAssertEqual(shot.landing!.y, main.landing.y, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(shot.speed) / 3.6, Vec3(1.2, -20, 5.5).length, accuracy: 4)
    }

    func testCourtMustAgreeAcrossFrames() throws {
        func result(_ dx: Double, _ match: Double) throws -> CourtDetector.Result {
            let points = CalibrationPreset.serviceToBaseline.worldPoints.map { p -> Point2 in
                let q = project(Vec3(p.x, p.y, 0)); return Point2(q.x + dx, q.y)
            }
            let c = CourtCalibration(preset: .serviceToBaseline, imagePoints: points, imageWidth: 1920, imageHeight: 1080)
            return CourtDetector.Result(calibration: c, camera: try XCTUnwrap(c.camera), match: match, score: match)
        }
        let picked = try XCTUnwrap(CourtDetector.agreed([result(0, 0.7), result(3, 0.72), result(200, 0.9)]))
        XCTAssertEqual(picked.match, 0.72, "hai khung giống nhau đáng tin hơn một khung lẻ")
        XCTAssertNil(CourtDetector.agreed([try result(0, 0.62)]))
        XCTAssertNotNil(CourtDetector.agreed([try result(0, 0.8)]))
        XCTAssertNil(CourtDetector.agreed([]))
    }

    /// Chân máy tụt giữa buổi: theo sân mới. Sân khác hẳn (sân bên cạnh) thì không theo.
    func testFollowsCourtWhenPhoneSlips() throws {
        func seen(pitch: Double, height: Double = 3, match: Double = 0.95) throws -> CourtDetector.Result {
            let points = CalibrationPreset.serviceToBaseline.worldPoints.map { project(Vec3($0.x, $0.y, 0), height: height, pitch: pitch) }
            let c = CourtCalibration(preset: .serviceToBaseline, imagePoints: points, imageWidth: 1920, imageHeight: 1080)
            return CourtDetector.Result(calibration: c, camera: try XCTUnwrap(c.camera), match: match, score: match)
        }
        let old = try seen(pitch: 9).calibration
        let new = try XCTUnwrap(CourtDetector.moved(from: old, seen: [seen(pitch: 5)]))
        XCTAssertGreaterThan(old.imagePoints[0].distance(to: new.calibration.imagePoints[0]), 80)
        XCTAssertNil(CourtDetector.moved(from: old, seen: [try seen(pitch: 5, height: 6)]))
        XCTAssertNil(CourtDetector.moved(from: old, seen: [try seen(pitch: 5, match: 0.65)]))
        XCTAssertNil(CourtDetector.moved(from: old, seen: []))
    }

    // MARK: Tư thế

    func pose(_ t: Double, wrist: Point2, elbow: Point2 = Point2(150, 160), bentKnee: Bool) -> PoseFrame {
        PoseFrame(time: t, joints: [
            .leftShoulder: Point2(80, 100), .rightShoulder: Point2(120, 100), .leftHip: Point2(85, 200), .rightHip: Point2(115, 200),
            .leftKnee: Point2(bentKnee ? 55 : 85, 260), .rightKnee: Point2(bentKnee ? 145 : 115, 260),
            .leftAnkle: Point2(85, 330), .rightAnkle: Point2(115, 330), .rightWrist: wrist, .rightElbow: elbow])
    }

    func testSwingIssues() {
        func swing(low: Bool, bent: Bool, followHigh: Bool) -> [PoseFrame] {
            (0..<60).map { i in
                let t = Double(i) / 30
                let y = t > 1.15 ? (followHigh ? 90.0 : 180.0) : (low ? 230.0 : 160.0)
                return pose(t, wrist: Point2(210 - max(0, min(1, (t - 0.9) / 0.2)) * 160, y), elbow: Point2(125, 130), bentKnee: bent)
            }
        }
        let a = SwingAnalyzer(rightHanded: true)
        let good = a.analyze(frames: swing(low: false, bent: true, followHigh: true), hits: [1.0])
        XCTAssertEqual(good.map(\.issues), [[]])
        XCTAssertEqual(good.map(\.kind), [.forehand])
        XCTAssertEqual(SwingAnalyzer(rightHanded: false).analyze(frames: swing(low: false, bent: true, followHigh: true), hits: [1.0]).count, 0)
        let bad = a.analyze(frames: swing(low: true, bent: false, followHigh: false), hits: [1.0])
        XCTAssertEqual(Set(bad[0].issues), [.lowContact, .straightKnees, .shortFollowThrough])
        // Đứng yên: tiếng đánh là của người khác.
        let still = (0..<60).map { pose(Double($0) / 30, wrist: Point2(180, 160), bentKnee: true) }
        XCTAssertTrue(a.analyze(frames: still, hits: [1.0]).isEmpty)
    }

    func testReportNeedsRepetition() {
        let s = { (n: Int, bad: Int) in (0..<n).map { i in
            Swing(time: Double(i), kind: .forehand, kneeAngle: nil, elbowAngle: nil, contactHeight: 0.5,
                  issues: i < bad ? [.lowContact] : []) } }
        XCTAssertTrue(Report.findings(swings: s(4, 2), shots: []).isEmpty)
        XCTAssertTrue(Report.findings(swings: s(20, 4), shots: []).isEmpty)
        XCTAssertEqual(Report.findings(swings: s(8, 4), shots: []).first?.count, 4)
    }

    // MARK: Người chơi

    func testFindsWhoHitInDoubles() {
        // Hai người cùng phía, đứng cách nhau; áo đỏ đánh ở 1 s, áo xanh ở 3 s.
        func person(_ t: Double, dx: Double, swingAt: Double, shirt: [Double]) -> PoseFrame {
            let p = pose(t, wrist: Point2(100 + max(0, min(1, (t - swingAt + 0.1) / 0.2)) * 160, 160), bentKnee: true)
            return PoseFrame(time: t, joints: p.joints.mapValues { Point2($0.x + dx, $0.y) }, shirt: shirt)
        }
        let frames = (0..<120).map { i -> [PoseFrame] in
            let t = Double(i) / 30
            let both = [person(t, dx: 0, swingAt: 1, shirt: [0.8, 0.1, 0.1]), person(t, dx: 700, swingAt: 3, shirt: [0.1, 0.2, 0.8])]
            return i % 2 == 0 ? both : both.reversed()   // thứ tự nhận diện đổi liên tục
        }
        let tracks = PlayerFinder.tracks(frames)
        XCTAssertEqual(tracks.count, 2)
        var players: [Player] = []
        let swings = PlayerFinder.swings(tracks: tracks, hits: [1, 2, 3], analyzer: SwingAnalyzer(rightHanded: true),
                                         camera: nil, players: &players)
        XCTAssertEqual(swings.map(\.time), [1, 3], "tiếng ở giây 2 không ai vung vợt")
        XCTAssertEqual(players.count, 2)
        XCTAssertNotEqual(swings[0].player, swings[1].player)
        // Pha sau, cùng áo đỏ: vẫn là người cũ.
        let again = PlayerFinder.swings(tracks: [tracks[0]], hits: [1], analyzer: SwingAnalyzer(rightHanded: true),
                                        camera: nil, players: &players)
        XCTAssertEqual(players.count, 2)
        XCTAssertEqual(again.first?.player, swings[0].player)
    }

    func testHighlightsKeepOrderAndFavourites() {
        let r = [3, 9, 2, 12].enumerated().map { i, n in
            Rally(start: Double(i) * 30, end: Double(i) * 30 + Double(n), hits: (0..<n).map(Double.init), isFavorite: i == 2)
        }
        XCTAssertEqual(Highlights.pick(from: r, count: 2).map(\.start), [60, 90])
    }

    // MARK: Tính điểm

    func play(_ m: inout Match, _ side: Side, points: Int) { for _ in 0..<points { m.point(to: side) } }

    func testGameDeuceAndUndo() {
        var m = Match()
        play(&m, .a, points: 3); play(&m, .b, points: 3)
        XCTAssertEqual(m.state.pointText(.a), "40")
        m.point(to: .b)
        XCTAssertEqual(m.state.pointText(.b), "Lợi")
        m.point(to: .a)
        XCTAssertEqual(m.state.pointText(.b), "40")
        play(&m, .a, points: 2)
        XCTAssertEqual(m.state.games, [1, 0])
        XCTAssertEqual(m.state.server, .b)
        m.undo()
        XCTAssertEqual(m.state.games, [0, 0])
        XCTAssertEqual(m.state.pointText(.a), "Lợi")
    }

    func testNoAdGame() {
        var m = Match(rules: .init(noAd: true))
        play(&m, .a, points: 3); play(&m, .b, points: 4)
        XCTAssertEqual(m.state.games, [0, 1])
    }

    func testTiebreakServeOrderAndWin() {
        var m = Match()
        for i in 0..<12 { play(&m, i % 2 == 0 ? .a : .b, points: 4) }
        XCTAssertEqual(m.state.games, [6, 6])
        XCTAssertTrue(m.state.inTiebreak)
        var order: [Side] = []
        for i in 0..<12 { order.append(m.state.server); m.point(to: i % 2 == 0 ? .a : .b) }
        XCTAssertEqual(order, [.a, .b, .b, .a, .a, .b, .b, .a, .a, .b, .b, .a])
        m.point(to: .a)
        XCTAssertTrue(m.state.inTiebreak, "7-6 chưa thắng, phải hơn 2 điểm")
        m.point(to: .a)
        XCTAssertEqual(m.state.sets, [SetScore(a: 7, b: 6, tiebreak: [8, 6])])
        XCTAssertEqual(m.state.server, .b, "người đỡ quả đầu tie-break giao trước ở set sau")
    }

    func testDoubleFaultServeCountAndSuperTiebreak() {
        var m = Match(rules: .init(superTiebreak: true))
        m.fault()
        XCTAssertTrue(m.state.secondServe)
        m.fault()
        XCTAssertEqual(m.state.pointText(.b), "15")
        XCTAssertFalse(m.state.secondServe)
        m.point(to: .a)
        XCTAssertEqual(m.state.serves, [3, 0])
        XCTAssertEqual(m.state.doubleFaults, [1, 0])
        var n = Match(rules: .init(superTiebreak: true))
        play(&n, .a, points: 24); play(&n, .b, points: 24)
        XCTAssertTrue(n.state.inTiebreak)
        play(&n, .b, points: 9)
        XCTAssertNil(n.state.winner)
        n.point(to: .b)
        XCTAssertEqual(n.state.winner, .b)
        n.point(to: .a)
        XCTAssertEqual(n.state.totalPoints, 58, "trận xong thì không nhận thêm điểm")
    }

    // MARK: Tìm sân

    /// Vẽ sân giả: nền nhiễu, vạch trắng dày 5 cm, vài mảng sáng và người.
    func courtFrame(pos: Vec3, pitch: Double, yaw: Double, roll: Double = 0, focal: Double = 1450, doubles: Bool,
                    rng: inout Rng) -> (luma: [UInt8], at: (Vec3) -> Point2?) {
        let w = 1920, h = 1080
        let a = pitch * .pi / 180, b = yaw * .pi / 180, r = roll * .pi / 180
        func at(_ p: Vec3) -> Point2? {
            let d = p - pos
            let x1 = d.x * cos(b) - d.y * sin(b), y1 = d.x * sin(b) + d.y * cos(b)
            let zc = y1 * cos(a) - d.z * sin(a), yc = -(d.z * cos(a) + y1 * sin(a))
            guard zc > 0.3 else { return nil }
            let u = focal * x1 / zc, v = focal * yc / zc
            return Point2(960 + u * cos(r) - v * sin(r), 540 + u * sin(r) + v * cos(r))
        }
        var img = [UInt8](repeating: 0, count: w * h)
        for i in img.indices { img[i] = UInt8(95 + Int.random(in: -10...10, using: &rng)) }
        func box(_ x: Int, _ y: Int, _ bw: Int, _ bh: Int, _ v: UInt8) {
            for yy in max(0, y)..<max(0, min(h, y + bh)) { for xx in max(0, x)..<max(0, min(w, x + bw)) { img[yy * w + xx] = v } }
        }
        func line(_ p: Vec3, _ q: Vec3, _ width: Double) {
            for i in 0...6000 {
                let t = Double(i) / 6000
                let m = Vec3(p.x + (q.x - p.x) * t, p.y + (q.y - p.y) * t, p.z + (q.z - p.z) * t)
                guard let c = at(m) else { continue }
                let r = max(0.8, focal * width / 2 / max(1, (m - pos).length))
                for yy in Int(c.y - r)...Int(c.y + r) { for xx in Int(c.x - r)...Int(c.x + r) where xx >= 0 && yy >= 0 && xx < w && yy < h {
                    img[yy * w + xx] = 215
                } }
            }
        }
        // Hàng rào phía sau: sọc sáng đứng và ngang.
        for x in stride(from: 30, to: w, by: 90) { box(x, 0, 3, 300, 150) }
        for y in [60, 180] { box(0, y, w, 4, 150) }
        let s = Court.singlesHalf, d = Court.doublesHalf, L = Court.length, n = Court.netY - 6.4, f = Court.netY + 6.4
        let out = doubles ? d : s
        for x in doubles ? [-d, -s, s, d] : [-s, s] { line(Vec3(x, 0, 0), Vec3(x, L, 0), 0.05) }
        for y in [0, L] { line(Vec3(-out, y, 0), Vec3(out, y, 0), 0.08) }
        for y in [n, f] { line(Vec3(-s, y, 0), Vec3(s, y, 0), 0.05) }
        line(Vec3(0, n, 0), Vec3(0, f, 0), 0.05)
        line(Vec3(-6, Court.netY, 0.95), Vec3(6, Court.netY, 0.95), 0.06)
        if let p = at(Vec3(-2, 1, 1.7)) { box(Int(p.x) - 60, Int(p.y), 120, 420, 60) }
        return (img, at)
    }

    func testFindsCourt() throws {
        var rng = Rng(s: 5), found = 0, errors: [Double] = [], total = 0
        for i in 0..<40 {
            let pos = Vec3(.random(in: -1.5...1.5, using: &rng), .random(in: -8 ... -3, using: &rng), .random(in: 1.5...4, using: &rng))
            let shot = courtFrame(pos: pos, pitch: 4 + pos.z * 1.8, yaw: .random(in: -5...5, using: &rng), roll: .random(in: -2...2, using: &rng),
                                  doubles: i % 2 == 0, rng: &rng)
            total += 1
            let began = Date()
            guard let r = CourtDetector().detect(luma: shot.luma, stride: 1920, width: 1920, height: 1080) else { print("SAN \(i) \(pos) khong thay"); continue }
            let truth = CalibrationPreset.serviceToBaseline.worldPoints.map { shot.at(Vec3($0.x, $0.y, 0))! }
            let e = zip(truth, r.calibration.imagePoints).map { $0.distance(to: $1) }.max()!
            print("SAN \(i) doi=\(i % 2 == 0) lech \(String(format: "%.1f", e)) px, khop \(String(format: "%.2f", r.match)), \(FramingAdvice.check(r)), \(String(format: "%.0f", Date().timeIntervalSince(began) * 1000)) ms")
            if e > 10 { print("   that", truth.map { "\(Int($0.x)),\(Int($0.y))" }, "may", r.calibration.imagePoints.map { "\(Int($0.x)),\(Int($0.y))" }, pos, r.camera.position, r.camera.focalLength) }
            if e < 12 { found += 1; errors.append(e) }
        }
        XCTAssertGreaterThanOrEqual(found, total - 2)
    }

    func testNoCourtInNoise() {
        var rng = Rng(s: 3)
        var img = [UInt8](repeating: 90, count: 1920 * 1080)
        for i in img.indices { img[i] = UInt8.random(in: 80...100, using: &rng) }
        XCTAssertNil(CourtDetector().detect(luma: img, stride: 1920, width: 1920, height: 1080))
        // Chỉ có hàng rào kẻ ô.
        for x in stride(from: 20, to: 1900, by: 70) { for y in 0..<1080 { for k in 0..<4 { img[y * 1920 + x + k] = 200 } } }
        for y in stride(from: 20, to: 1060, by: 70) { for x in 0..<1920 { for k in 0..<4 { img[(y + k) * 1920 + x] = 200 } } }
        XCTAssertNil(CourtDetector().detect(luma: img, stride: 1920, width: 1920, height: 1080))
    }

    func testReadsVersion01Strokes() throws {
        let old = #"{"time":3,"kind":"smash","wristSpeed":7,"contactHeight":1.6,"issues":["serveNotExtended"]}"#
        let s = try JSONDecoder().decode(Swing.self, from: Data(old.utf8))
        XCTAssertEqual(s.kind, .special)
        XCTAssertEqual(s.detail, .smash)
        XCTAssertNil(s.isEdited)
        let again = try JSONDecoder().decode(Swing.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(again, s)
    }

    func testTrimStaysBetweenNeighbours() {
        let all = [Rally(start: 0, end: 10, hits: [2, 9]), Rally(start: 12, end: 20, hits: [13, 15, 19]), Rally(start: 25, end: 30)]
        let limits = all.limits(of: all[1].id, duration: 40)
        XCTAssertEqual(limits, 10...25)
        let wide = all[1].trimmed(start: 5, end: 28, within: limits)
        XCTAssertEqual([wide.start, wide.end], [10, 25])
        let narrow = all[1].trimmed(start: 14, end: 16, within: limits)
        XCTAssertEqual(narrow.hits, [15])
        let crossed = all[1].trimmed(start: 19.9, end: 20, within: limits)
        XCTAssertEqual(crossed.duration, 1, accuracy: 1e-9)
        XCTAssertEqual(all.limits(of: all[2].id, duration: 40), 20...40)
    }

    private func flight(_ a: Double, _ b: Double, landing: Point2? = nil) -> Shot {
        Shot(points: [TrackPoint(time: a, position: Point2(0, 0)), TrackPoint(time: b, position: Point2(9, 9))], landing: landing)
    }

    /// Sân bên cạnh đánh liên tục: chỉ nghe thì cả buổi dính thành một pha, thêm đường bóng thì tách đúng hai pha.
    func testBallSeparatesRalliesWhenNeighboursKeepPlaying() {
        let mine = [10.0, 11.4, 12.8, 30.0, 31.5].map { Hit(time: $0, strength: 25) }
        let other = stride(from: 0.7, to: 45, by: 1.6).map { Hit(time: $0, strength: 18) }
        let hits = (mine + other).sorted { $0.time < $1.time }
        XCTAssertEqual(RallySegmenter().segment(hits: hits, duration: 45).count, 1)
        let shots = [flight(10.05, 11.2, landing: Point2(0, 20)), flight(11.45, 12.6), flight(12.85, 13.9), flight(21, 21.15),
                     flight(30.1, 31.3), flight(31.6, 32.5)]
        let r = RallyRefiner().refine(shots: shots, cues: shots, hits: hits, duration: 45)
        XCTAssertEqual(r.count, 2, "đoạn bay 0,15 giây ở giây 21 không phải pha")
        guard r.count == 2 else { return }
        XCTAssertEqual(r[0].start, 8.85, accuracy: 0.01)
        XCTAssertEqual(r[0].end, 15.1, accuracy: 0.01)
        XCTAssertEqual(r[0].hits, [10, 11.4, 12.8])
        XCTAssertEqual(r[1].hits, [30, 31.5])
    }

    func testRefinedRalliesNeverOverlap() {
        let shots = [flight(5, 6), flight(6.1, 7), flight(10.1, 11), flight(11.2, 12)]
        let r = RallyRefiner().refine(shots: shots, cues: shots, hits: [], duration: 12.5)
        XCTAssertEqual(r.count, 2)
        XCTAssertLessThanOrEqual(r[0].end, r[1].start)
        XCTAssertEqual(r.last?.end, 12.5)
    }

    /// Cách đọc chặt không thấy gì nhưng vẫn có đường bay đáng ngờ: giữ lại, đánh dấu chưa chắc.
    func testUncertainRalliesAreKeptAndMarked() {
        var weak = flight(20, 20.6)
        weak.trust = 0.5
        let sure = [flight(5, 6), flight(6.1, 7)]
        let r = RallyRefiner().refine(shots: sure + [weak], cues: sure, hits: [], duration: 40)
        XCTAssertEqual(r.map { $0.isUnsure == true }, [false, true])
        weak.trust = -0.4
        XCTAssertEqual(RallyRefiner().refine(shots: sure + [weak], cues: sure, hits: [], duration: 40).count, 1)
    }

    func testStrokeKindFromHandPath() {
        func swing(_ from: Double, _ to: Double, height: @escaping (Double) -> Double, toss: Double? = nil, mirrored: Bool = false) -> StrokeKind? {
            let frames = (0..<60).map { i -> PoseFrame in
                let t = Double(i) / 30, k = max(0, min(1, (t - 0.9) / 0.2))
                var f = pose(t, wrist: Point2(100 + from + (to - from) * k, height(t)), bentKnee: true)
                if let toss { f.joints[.leftWrist] = Point2(90, toss) }
                guard mirrored else { return f }
                let swap: [BodyJoint: BodyJoint] = [.rightWrist: .leftWrist, .rightElbow: .leftElbow, .leftWrist: .rightWrist]
                f.joints = Dictionary(uniqueKeysWithValues: f.joints.map { (swap[$0] ?? $0, Point2(200 - $1.x, $1.y)) })
                return f
            }
            return SwingAnalyzer(rightHanded: !mirrored).analyze(frames: frames, hits: [1.0]).first?.kind
        }
        let level: (Double) -> Double = { _ in 160 }
        XCTAssertEqual(swing(120, -60, height: level), .forehand)
        XCTAssertEqual(swing(-90, 70, height: level), .backhand)
        XCTAssertEqual(swing(120, -60, height: level, mirrored: true), .forehand)
        // Tay tung bóng giơ cao, vợt từ ngang vai lên quá đầu.
        XCTAssertEqual(swing(-20, 20, height: { t in t < 0.85 ? 90 : -40 }, toss: 0), .serve)
    }

    func testContactsBelongToNearPlayer() {
        func shot(_ t: Double, away: Bool) -> Shot { var s = flight(t, t + 0.8); s.awayFromCamera = away; s.speed = 80; s.trust = 0.5; return s }
        let shots = [shot(1.05, away: true), shot(2.5, away: false), shot(4, away: true)]
        let times = SwingAnalyzer.contacts(hits: [1, 2.4, 7], shots: shots)
        XCTAssertEqual(times.count, 3)
        for (a, b) in zip(times, [1, 3.97, 7]) { XCTAssertEqual(a, b, accuracy: 0.001) }
    }

    func testPartsToWatch() {
        let hits = [2.0, 5, 40].map { Hit(time: $0, strength: 20) }
        XCTAssertEqual(RallyRefiner.parts(around: hits, duration: 42), [0...8, 37...42])
        let all = RallyRefiner.parts(around: [], duration: 300)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all.last?.upperBound, 300)
    }

    func testSwingTimesWithoutSound() {
        let frames = (0..<150).map { i -> PoseFrame in
            let t = Double(i) / 30
            let x = [1.0, 3.5].reduce(100.0) { $0 + max(0, min(1, (t - $1 + 0.1) / 0.2)) * 160 }
            return pose(t, wrist: Point2(x, 160), bentKnee: true)
        }
        let times = SwingAnalyzer(rightHanded: true).swingTimes(frames: frames)
        XCTAssertEqual(times.count, 2)
        for (a, b) in zip(times, [1.0, 3.5]) { XCTAssertEqual(a, b, accuracy: 0.12) }
    }

    func testFindsCourtInPortraitVideo() throws {
        var rng = Rng(s: 8)
        let shot = courtFrame(pos: Vec3(0.3, -7, 2.4), pitch: 8, yaw: 1, focal: 850, doubles: true, rng: &rng)
        // Cắt phần giữa thành khung dọc 608x1080 như video đăng mạng.
        let w = 608, x0 = 656
        var tall = [UInt8](repeating: 0, count: w * 1080)
        for y in 0..<1080 { for x in 0..<w { tall[y * w + x] = shot.luma[y * 1920 + x + x0] } }
        let r = try XCTUnwrap(CourtDetector().detect(luma: tall, stride: w, width: w, height: 1080))
        XCTAssertEqual(r.camera.position.z, 2.4, accuracy: 0.15)
        XCTAssertEqual(r.camera.focalLength, 850, accuracy: 40)
    }

    /// Mốc đo từ một video tập tường thật: tiếng vợt rồi tiếng tường sau 0,38 giây, hai cú đầu nhỏ hơn.
    func testWallPractice() {
        let real = [1.74, 2.12, 3.47, 3.89, 5.13, 5.52, 6.76, 7.13, 8.31, 8.67]
        let r = RallySegmenter().segment(hits: real.map { Hit(time: $0, strength: $0 < 3 ? 18 : 32) }, duration: 12)
        XCTAssertEqual(r.first?.hits.first, 1.74, "không được bỏ nhầm cú đầu vì tưởng là nhồi bóng")
        // Tay vung dài từ lúc chạm bóng tới lúc bóng chạm tường: vẫn chỉ là một cú.
        let frames = (0..<60).map { i -> [PoseFrame] in
            let t = Double(i) / 30
            var f = pose(t, wrist: Point2(100 + max(0, min(1, (t - 0.9) / 0.6)) * 480, 160), bentKnee: true)
            f.shirt = [0.9, 0.9, 0.9]
            return [f]
        }
        var players: [Player] = []
        let swings = PlayerFinder.swings(tracks: PlayerFinder.tracks(frames), hits: [1.0, 1.38], analyzer: SwingAnalyzer(rightHanded: true), camera: nil, players: &players)
        XCTAssertEqual(swings.count, 1)
    }
}
