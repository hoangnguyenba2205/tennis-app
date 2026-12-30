import Foundation
import TennisCore

// Thử trên máy tính, không cần iPhone.
// Cắt pha:
//   ffmpeg -i tran.mp4 -vn -ac 1 -ar 16000 -f f32le - | swift run -c release rallycut
// Dò bóng trong một đoạn (1920x1080, 60 hình/giây; thêm 8 số là toạ độ 4 điểm serviceToBaseline nếu có):
//   ffmpeg -ss 10 -t 8 -i tran.mp4 -vf scale=1920:1080,extractplanes=y -f rawvideo - | swift run -c release rallycut ball 1920 1080 60
//   thêm AUDIO=tieng.f32 để cắt pha bằng cả tiếng lẫn hình như app
// Tìm sân trong từng khung hình xám nối tiếp nhau (hai số cuối: khoảng tiêu cự / chiều rộng, có thể bỏ):
//   ffmpeg -i tran.mp4 -vf fps=1/60,extractplanes=y -f rawvideo - | swift run -c release rallycut court 1920 1080
let args = CommandLine.arguments
if args.count >= 4, args[1] == "court", let w = Int(args[2]), let h = Int(args[3]) {
    var n = 0
    while true {
        let data = FileHandle.standardInput.readData(ofLength: w * h)
        if data.count < w * h { break }
        let began = Date()
        let found = data.withUnsafeBytes { raw -> CourtDetector.Result? in
            let p = raw.bindMemory(to: UInt8.self).baseAddress!
            if args.count >= 6, let lo = Double(args[4]), let hi = Double(args[5]) {
                return CourtDetector().detect(luma: p, stride: w, width: w, height: h, focalRange: lo...hi)
            }
            return CourtDetector().detect(luma: p, stride: w, width: w, height: h)
        }
        let ms = Int(Date().timeIntervalSince(began) * 1000)
        if let r = found {
            let pts = r.calibration.imagePoints.map { String(format: "%.1f %.1f", $0.x, $0.y) }.joined(separator: " ")
            print(n, FramingAdvice.check(r), String(format: "%.2f cao %.1f lui %.1f f %.2f", r.match, r.camera.position.z, -r.camera.position.y, r.camera.focalLength / Double(w)), "\(ms)ms", pts, separator: " | ")
        } else { print(n, "khong thay", "\(ms)ms", separator: " | ") }
        n += 1
    }
    exit(0)
}
if args.count >= 5, args[1] == "ball", let w = Int(args[2]), let h = Int(args[3]), let fps = Double(args[4]) {
    var settings = BallTracker.Settings()
    settings.gap = max(1, Int((fps * 0.05).rounded()))   // như trong app
    let xy = args.dropFirst(5).compactMap(Double.init)
    if xy.count == 8 { settings.groundFrom = min(xy[5], xy[7]) }
    settings.frameRate = fps
    let camera = xy.count == 8 ? CourtCalibration(preset: .serviceToBaseline, imagePoints: stride(from: 0, to: 8, by: 2).map { Point2(xy[$0], xy[$0 + 1]) },
                                                  imageWidth: Double(w), imageHeight: Double(h)).camera : nil
    settings.camera = camera
    var tracker = BallTracker(width: w, height: h, settings: settings)
    var n = 0, spent = 0.0
    // CANDS=tep: ghi vật chuyển động từng khung. REPLAY=tep: đọc lại tệp đó thay cho video, nhanh hơn nhiều khi chỉnh phần nối đường.
    let env = ProcessInfo.processInfo.environment
    var saved: [Float] = []
    if let path = env["REPLAY"], let data = FileManager.default.contents(atPath: path) {
        let v = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var i = 0
        while i < v.count {
            let count = Int(v[i]); i += 1
            let found = count < 0 ? nil : (0..<count).map { k -> BallTracker.Candidate in
                let o = i + k * 4
                return .init(position: Point2(Double(v[o]), Double(v[o + 1])), weight: Double(v[o + 2]), isolated: v[o + 3] > 0)
            }
            i += max(0, count) * 4
            tracker.add(candidates: found, time: Double(n) / fps)
            n += 1
        }
    } else { while true {
        let data = FileHandle.standardInput.readData(ofLength: w * h)
        if data.count < w * h { break }
        let t = Date()
        data.withUnsafeBytes { tracker.add(luma: $0.bindMemory(to: UInt8.self).baseAddress!, stride: w, time: Double(n) / fps) }
        spent += Date().timeIntervalSince(t)
        n += 1
        if env["CANDS"] != nil {
            saved.append(Float(tracker.latest?.count ?? -1))
            for c in tracker.latest ?? [] { saved += [Float(c.position.x), Float(c.position.y), Float(c.weight), c.isolated ? 1 : 0] }
        }
    } }
    if let path = env["CANDS"] { FileManager.default.createFile(atPath: path, contents: saved.withUnsafeBytes { Data($0) }) }
    let arcs = tracker.finish()
    print(String(format: "%d khung, %.1f ms mỗi khung, %d đoạn bay", n, spent / Double(max(n, 1)) * 1000, arcs.count))
    for a in arcs { print(String(format: "  đoạn %.2f-%.2f  %d điểm  (%.0f,%.0f)->(%.0f,%.0f)", a[0].time, a.last!.time, a.count, a[0].position.x, a[0].position.y, a.last!.position.x, a.last!.position.y))
        if camera == nil, ProcessInfo.processInfo.environment["POINTS"] != nil { print("   ·", a.map { String(format: "%.3f %.1f %.1f", $0.time, $0.position.x, $0.position.y) }.joined(separator: ";")) } }
    let shots = ShotBuilder(camera: camera, imageWidth: Double(w)).build(arcs: arcs)
    // AUDIO=tieng.f32 (16 kHz, f32le): cắt pha bằng cả tiếng lẫn hình, như app.
    do {
        var ear = AudioHitDetector(sampleRate: 16000)
        if let path = ProcessInfo.processInfo.environment["AUDIO"], let data = FileManager.default.contents(atPath: path) {
            ear.append(data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
        }
        let hits = ear.finish(), parts = RallyRefiner.parts(around: hits, duration: Double(n) / fps)
        let seen = shots.filter { s in parts.contains { $0.contains(s.start) } }   // app chỉ xem hình ở các đoạn này
        for r in RallyRefiner().refine(shots: seen, hits: hits, duration: Double(n) / fps) {
            print(String(format: "  pha %.2f-%.2f", r.start, r.end), "tiếng:", r.hits.map { String(format: "%.2f", $0) }.joined(separator: " "))
        }
    }
    for s in shots {
        print("  cú \(s.start)-\(s.end) xa=\(String(describing: s.awayFromCamera)) lưới=\(String(describing: s.netClearance)) nảy=\(String(describing: s.landing)) km/h=\(String(describing: s.speed)) xoáy=\(String(describing: s.spinClass))")
        if camera != nil, ProcessInfo.processInfo.environment["POINTS"] != nil { print("   ·", s.points.map { String(format: "%.3f %.1f %.1f", $0.time, $0.position.x, $0.position.y) }.joined(separator: ";")) }
    }
    exit(0)
}

var detector = AudioHitDetector(sampleRate: 16000)
var count = 0
var rest = Data()
while true {
    let chunk = FileHandle.standardInput.readData(ofLength: 1 << 20)
    if chunk.isEmpty { break }
    rest.append(chunk)
    let n = rest.count / 4
    var samples = [Float](repeating: 0, count: n)
    _ = samples.withUnsafeMutableBytes { rest.copyBytes(to: $0, count: n * 4) }
    detector.append(samples)
    count += n
    rest = Data(rest.suffix(rest.count - n * 4))
}
let duration = Double(count) / 16000
let hits = detector.finish()
let rallies = RallySegmenter().segment(hits: hits, duration: duration)
print("Thời lượng \(Int(duration)) s, \(hits.count) tiếng va, \(rallies.count) pha")
for (i, r) in rallies.enumerated() {
    print(String(format: "%3d  %8.1f -> %8.1f  (%d tiếng)", i + 1, r.start, r.end, r.hits.count))
    print("     tiếng:", r.hits.map { String(format: "%.2f", $0) }.joined(separator: " "))
}
if ProcessInfo.processInfo.environment["POINTS"] != nil { print("mạnh:", hits.map { String(format: "%.2f:%.0f", $0.time, $0.strength) }.joined(separator: " ")) }
