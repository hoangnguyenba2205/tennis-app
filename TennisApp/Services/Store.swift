import Foundation
import Observation
import TennisCore

struct RallyAnalysis: Codable, Hashable {
    var shots: [Shot]
    var swings: [Swing]
}

/// Phần xem hình để cắt pha đang làm dở. Lưu lại để tắt app giữa chừng vẫn làm tiếp được.
struct SightProgress: Codable, Hashable {
    /// Pha cắt chỉ theo tiếng, dùng khi hình không thấy bóng.
    var byEar: [Rally]
    var hits: [Hit]
    /// Các đoạn video cần xem và số đoạn đã xem xong.
    var parts: [ClosedRange<Double>]
    var done = 0
    var shots: [Shot] = []
    /// Các cú đọc theo cách chặt, chỉ dùng để cắt pha.
    var cues: [Shot]?
}

struct Session: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var date: Date
    var videoFile: String
    var duration: Double
    var videoWidth: Double
    var videoHeight: Double
    var rallies: [Rally] = []
    var detectionDone = false
    /// Ngưỡng nghe tiếng bóng, dB. Thấp hơn = bắt được nhiều pha hơn nhưng dễ nhầm hơn.
    var threshold = 12.0
    var keepSingleHits = false
    var rightHanded = true
    var calibration: CourtCalibration?
    /// Người dùng tự đánh dấu hoặc sửa 4 góc sân.
    var courtByHand: Bool?
    var analysis: [UUID: RallyAnalysis] = [:]
    var players: [Player] = []
    /// Góc máy lúc quay hoặc lúc nhập. nil: buổi cũ, chưa kiểm tra.
    var framing: FramingAdvice?
    /// Còn việc xử lý dở, sẽ làm tiếp khi mở app.
    var needsWork: Bool?
    /// nil: chưa nghe tiếng hoặc đã phân tích xong.
    var sight: SightProgress?
    /// Video không có tiếng bóng nên pha được cắt theo hình, kém chính xác hơn.
    var cutBySight: Bool?
    /// Buổi mẫu đi kèm app, không tính vào thống kê.
    var isSample: Bool?
    /// Những lần người dùng cho biết mình đứng phía nào. nil: chưa hỏi.
    var sides: [SideMark]?

    var videoURL: URL { Store.videoFolder.appendingPathComponent(videoFile) }
    var hasVideo: Bool { FileManager.default.fileExists(atPath: videoURL.path) }
    /// Số giây máy đã chạy để xử lý buổi này.
    var workSeconds: Double?
    /// Các pha máy chưa chắc không tính vào số liệu cho tới khi người dùng giữ lại.
    var unsure: [Rally] { rallies.filter { $0.isUnsure == true } }
    var sure: [Rally] { rallies.filter { $0.isUnsure != true } }
    /// Từng pha, bên người dùng có đứng phía gần máy không. Rỗng khi chưa biết.
    var teamSides: [UUID: SideFinder.Side] {
        guard let sides, !sides.isEmpty else { return [:] }
        let list = rallies.map { r in
            SideFinder.RallyInfo(start: r.start, end: r.end, players: Dictionary((analysis[r.id]?.swings ?? []).compactMap { $0.player.map { ($0, 1) } }, uniquingKeysWith: +))
        }
        return Dictionary(zip(rallies, SideFinder.sides(list, marks: sides)).compactMap { r, v in v.map { (r.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }
    /// Người dùng cho biết ở pha này mình đứng phía nào.
    mutating func mark(_ rally: Rally, isNear: Bool) {
        var all = (sides ?? []).filter { $0.time < rally.start || $0.time > rally.end }
        all.append(SideMark(time: (rally.start + rally.end) / 2, isNear: isNear))
        sides = all
    }

    /// Những cú được tính vào số liệu và lỗi lặp lại.
    struct Counted {
        /// false: chưa biết người dùng là ai nên đang tính người ở phía gần máy.
        var isKnown = false
        var swings: [Swing] = [], shots: [Shot] = []
        /// Các pha chưa chắc người dùng ở phía nào, không tính.
        var unsure: [Rally] = []
        /// Số pha người dùng ở phía gần máy và phía xa.
        var near = 0, far = 0
    }
    var counted: Counted {
        let sides = teamSides
        var c = Counted(isKnown: !sides.isEmpty)
        for r in sure {
            guard let a = analysis[r.id] else { continue }
            var isNear = true
            if c.isKnown {
                guard let side = sides[r.id], side.isSure else { c.unsure.append(r); continue }
                isNear = side.isNear
            }
            // Tư thế chỉ xem được ở người phía gần máy; bóng thì biết của cả hai phía.
            if isNear { c.swings += a.swings; c.near += 1 } else { c.far += 1 }
            c.shots += a.shots.filter { $0.awayFromCamera == isNear }
        }
        return c
    }
    var stats: SessionStats { stats(counted) }
    func stats(_ c: Counted) -> SessionStats { SessionStats(rallies: sure, swings: c.swings, shots: c.shots) }
    var analyzedCount: Int { rallies.filter { analysis[$0.id] != nil }.count }
}

struct Backup: Codable {
    var version = 1
    var sessions: [Session]
    var matches: [Match]
}

@MainActor @Observable
final class Store {
    private(set) var sessions: [Session] = []
    private(set) var matches: [Match] = []
    var errorText: String?

    nonisolated static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    nonisolated static var videoFolder: URL { documents.appendingPathComponent("Videos", isDirectory: true) }
    nonisolated static let recordingPrefix = "quay-"
    private static var dataFile: URL { documents.appendingPathComponent("data.json") }

    init() {
        try? FileManager.default.createDirectory(at: Self.videoFolder, withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: Self.dataFile.path) else { return }
        do {
            let backup = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: Self.dataFile))
            sessions = backup.sessions
            matches = backup.matches
        } catch {
            // Giữ lại file lỗi, không ghi đè lên dữ liệu cũ.
            let copy = Self.documents.appendingPathComponent("data-loi-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: Self.dataFile, to: copy)
            errorText = "Không đọc được dữ liệu cũ. Bản gốc được giữ trong \(copy.lastPathComponent)."
        }
    }

    private func save() {
        do { try backupData().write(to: Self.dataFile, options: .atomic) } catch { errorText = "Không lưu được: \(error.localizedDescription)" }
    }

    func backupData() throws -> Data { try JSONEncoder().encode(Backup(sessions: sessions, matches: matches)) }

    func restore(from data: Data) throws -> Int {
        let backup = try JSONDecoder().decode(Backup.self, from: data)
        let newSessions = backup.sessions.filter { s in !sessions.contains { $0.id == s.id } }
        let newMatches = backup.matches.filter { m in !matches.contains { $0.id == m.id } }
        sessions = (sessions + newSessions).sorted { $0.date > $1.date }
        matches = (matches + newMatches).sorted { $0.startedAt > $1.startedAt }
        save()
        return newSessions.count + newMatches.count
    }

    /// Video đang quay dở khi app bị tắt ngang: đưa vào danh sách thay vì để mất.
    func recoverRecordings() async {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Self.videoFolder.path)) ?? []
        for name in files where name.hasPrefix(Self.recordingPrefix) && !sessions.contains(where: { $0.videoFile == name }) {
            let made = (try? FileManager.default.attributesOfItem(atPath: Self.videoFolder.appendingPathComponent(name).path))?[.creationDate] as? Date
            guard var s = try? await VideoImport.session(fileName: name, date: made, removesBadFile: false), s.duration > 3 else { continue }
            s.needsWork = true
            add(s)
        }
    }

    func session(_ id: UUID) -> Session? { sessions.first { $0.id == id } }

    func add(_ session: Session) {
        sessions.append(session)
        sessions.sort { $0.date > $1.date }
        save()
    }

    func update(_ id: UUID, _ change: (inout Session) -> Void) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        change(&sessions[i])
        save()
    }

    func delete(_ session: Session) {
        try? FileManager.default.removeItem(at: session.videoURL)
        sessions.removeAll { $0.id == session.id }
        save()
    }

    func match(_ id: UUID) -> Match? { matches.first { $0.id == id } }
    func add(_ match: Match) { matches.insert(match, at: 0); save() }
    func delete(_ match: Match) { matches.removeAll { $0.id == match.id }; save() }
    func update(match id: UUID, _ change: (inout Match) -> Void) {
        guard let i = matches.firstIndex(where: { $0.id == id }) else { return }
        change(&matches[i])
        save()
    }
}
