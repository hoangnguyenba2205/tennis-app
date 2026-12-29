#if DEBUG
import AVFoundation
import Foundation
import TennisCore

/// Chạy thử cả dây chuyền trên máy ảo với video giả. Không có trong bản phát hành.
@MainActor
enum Demo {
    static let video = ProcessInfo.processInfo.environment["DEMO_VIDEO"]
    static let tab = ProcessInfo.processInfo.environment["DEMO_TAB"] ?? ""

    static func run(_ store: Store) async -> UUID? {
        guard let video else { return nil }
        if let done = store.sessions.first { return done.id }
        var log = ""
        func say(_ s: String) { log += s + "\n"; try? log.write(to: Store.documents.appendingPathComponent("demo.txt"), atomically: true, encoding: .utf8) }
        do {
            var s = try await VideoImport.session(fileName: try VideoImport.copy(URL(fileURLWithPath: video)))
            say("VIDEO \(s.videoWidth)x\(s.videoHeight) dai \(s.duration)")
            s.rallies = try await RallyDetector.detect(url: s.videoURL, duration: s.duration, threshold: 12, keepSingleHits: false) { _ in }
            s.detectionDone = true
            for r in s.rallies { say("PHA \(r.start) \(r.end) tieng \(r.hits)") }
            s.calibration = CourtCalibration(preset: .serviceToBaseline, imagePoints: [
                Point2(357, 684), Point2(1366, 684), Point2(1120.9, 457.8), Point2(721.4, 457.8)], imageWidth: 1920, imageHeight: 1080)
            say("MAY QUAY \(String(describing: s.calibration?.camera?.position))")
            store.add(s)
            let clip = try await Exporter.export(s, rallies: Array(s.rallies.prefix(1)), name: "demo")
            say("XUAT 1 PHA \(try await AVURLAsset(url: clip).load(.duration).seconds) giay")
            let all = try await Exporter.export(s, rallies: s.rallies, name: "ghep")
            say("GHEP \(try await AVURLAsset(url: all).load(.duration).seconds) giay")
            for r in s.rallies {
                let began = Date()
                let now = s
                do {
                    let a = try await Task.detached { var p: [Player] = []; return try await RallyAnalyzer(session: now).analyze(r, players: &p) { _ in } }.value
                    say("PHAN TICH \(Date().timeIntervalSince(began)) giay, \(a.shots.count) cu, \(a.swings.count) lan vung")
                    for x in a.shots { say("  CU \(x.start)-\(x.end) diem \(x.points.count) nay \(String(describing: x.landing)) \(x.summary)") }
                    store.update(s.id) { $0.analysis[r.id] = a }
                } catch { say("LOI PHAN TICH \(error)") }
            }
            say("XONG")
            return s.id
        } catch { say("LOI \(error)"); return nil }
    }
}
#endif
