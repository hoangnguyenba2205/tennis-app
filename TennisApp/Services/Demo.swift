#if DEBUG
import AVFoundation
import Foundation
import TennisCore

/// Chạy thử cả dây chuyền trên máy ảo với video giả. Không có trong bản phát hành.
@MainActor
enum Demo {
    static let video = ProcessInfo.processInfo.environment["DEMO_VIDEO"]
    static let tab = ProcessInfo.processInfo.environment["DEMO_TAB"] ?? ""

    static func run(_ store: Store, _ work: WorkQueue) async -> UUID? {
        guard let video else { return nil }
        if let done = store.sessions.first { return done.id }
        var log = ""
        func say(_ s: String) { log += s + "\n"; try? log.write(to: Store.documents.appendingPathComponent("demo.txt"), atomically: true, encoding: .utf8) }
        do {
            var s = try await VideoImport.session(fileName: try VideoImport.copy(URL(fileURLWithPath: video)))
            say("VIDEO \(s.videoWidth)x\(s.videoHeight) dai \(s.duration)")
            let truth = [Point2(355.6, 683.4), Point2(1367.4, 683.4), Point2(1121.1, 457.8), Point2(720.4, 457.8)]
            store.add(s)
            work.add(s.id)
            let began = Date()
            var lastStep = ""
            while let now = work.status, Date().timeIntervalSince(began) < 120 {
                let line = "\(now.step) \(Int(now.fraction * 10) * 10)% \(now.remainingText)"
                if line != lastStep { say(String(format: "%.1f ", Date().timeIntervalSince(began)) + line); lastStep = line }
                try await Task.sleep(for: .seconds(0.1))
            }
            s = store.session(s.id) ?? s
            say("XU LY \(Date().timeIntervalSince(began)) giay, loi \(work.errors)")
            for r in s.rallies { say("PHA \(r.start) \(r.end) tieng \(r.hits) \(r.isUnsure == true ? "chua chac" : "")") }
            if let c = s.calibration { say("SAN \(String(describing: s.framing)) lech \(zip(c.imagePoints, truth).map { $0.distance(to: $1) }.max() ?? -1) px") } else { say("KHONG THAY SAN") }
            for a in s.rallies.compactMap({ s.analysis[$0.id] }) {
                say("PHAN TICH \(a.shots.count) cu, \(a.swings.count) lan vung")
                for x in a.shots { say("  CU \(x.start)-\(x.end) diem \(x.points.count) nay \(String(describing: x.landing)) \(x.summary)") }
            }
            let clip = try await Exporter.export(s, rallies: Array(s.rallies.prefix(1)), name: "demo")
            say("XUAT 1 PHA \(try await AVURLAsset(url: clip).load(.duration).seconds) giay")
            let all = try await Exporter.export(s, rallies: s.rallies, name: "ghep")
            say("GHEP \(try await AVURLAsset(url: all).load(.duration).seconds) giay")
            // Cùng video nhưng coi như không có tiếng bóng (ngưỡng nghe đặt cao tới mức không nghe thấy gì).
            var mute = try await VideoImport.session(fileName: try VideoImport.copy(URL(fileURLWithPath: video)), date: Date(timeIntervalSince1970: 0))
            mute.threshold = 500
            store.add(mute)
            work.add(mute.id)
            let start = Date()
            while work.status != nil, Date().timeIntervalSince(start) < 120 { try await Task.sleep(for: .seconds(0.2)) }
            let cut = store.session(mute.id)
            say("MAT TIENG \(Date().timeIntervalSince(start)) giay, theo hinh \(String(describing: cut?.cutBySight)), pha \(cut?.rallies.map { "\($0.start)-\($0.end)" } ?? []), loi \(work.errors)")
            store.delete(cut ?? mute)
            say("XONG")
            return s.id
        } catch { say("LOI \(error)"); return nil }
    }
}
#endif
