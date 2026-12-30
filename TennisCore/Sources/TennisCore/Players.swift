import Foundation

public struct Player: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var shirt: [Double]
    public init(id: UUID = UUID(), name: String, shirt: [Double]) {
        self.id = id
        self.name = name
        self.shirt = shirt
    }
}

/// Tìm ai là người vung vợt và người đó là ai, dựa vào màu áo.
/// Hai người mặc áo gần giống nhau sẽ bị nhập làm một; người dùng sửa lại được trong app.
public enum PlayerFinder {
    static let sameShirt = 0.22

    /// Nối các lần nhận diện rời rạc thành đường đi của từng người.
    public static func tracks(_ frames: [[PoseFrame]]) -> [[PoseFrame]] {
        var tracks: [[PoseFrame]] = []
        for people in frames {
            var free = Set(tracks.indices)
            // Ghép cặp gần nhất trước để hai người đứng cạnh nhau không bị tráo.
            var pairs: [(distance: Double, track: Int, person: Int)] = []
            for (p, person) in people.enumerated() {
                guard let c = centre(person), let size = height(person) else { continue }
                for t in tracks.indices {
                    guard let last = tracks[t].last, person.time - last.time < 0.5, let q = centre(last) else { continue }
                    let d = c.distance(to: q)
                    if d < size * 0.6 { pairs.append((d, t, p)) }
                }
            }
            var used = Set<Int>()
            for pair in pairs.sorted(by: { $0.distance < $1.distance })
            where free.contains(pair.track) && !used.contains(pair.person) {
                tracks[pair.track].append(people[pair.person])
                free.remove(pair.track)
                used.insert(pair.person)
            }
            for (p, person) in people.enumerated() where !used.contains(p) && centre(person) != nil && height(person) != nil {
                tracks.append([person])
            }
        }
        return tracks.filter { $0.count >= 5 }
    }

    public static func swings(tracks: [[PoseFrame]], hits: [Double], analyzer: SwingAnalyzer,
                              camera: CameraModel?, players: inout [Player]) -> [Swing] {
        let all = tracks.flatMap { analyzer.analyze(frames: $0, hits: hits, camera: camera) }
        var result: [Swing] = []
        for hit in hits {
            // Tiếng bóng chạm tường hoặc nảy đất ngay sau cú đánh rơi vào lúc tay còn đang vung theo:
            // không ai đánh được hai cú trong 0,7 giây, nên chỉ giữ cú có cổ tay nhanh hơn.
            // Nhiều người cùng cử động: người vung nhanh nhất là người đánh.
            guard var swing = all.filter({ $0.time == hit }).max(by: { $0.wristSpeed < $1.wristSpeed }) else { continue }
            if let shirt = swing.shirt {
                if let known = players.min(by: { distance($0.shirt, shirt) < distance($1.shirt, shirt) }),
                   distance(known.shirt, shirt) < sameShirt || players.count >= 4 {
                    swing.player = known.id
                } else {
                    let player = Player(name: tr("Người \(players.count + 1)", "Player \(players.count + 1)"), shirt: shirt)
                    players.append(player)
                    swing.player = player.id
                }
            }
            if let last = result.last, hit - last.time < 0.7, last.player == swing.player {
                if swing.wristSpeed > last.wristSpeed { result[result.count - 1] = swing }
                continue
            }
            result.append(swing)
        }
        return result
    }

    /// Ít phụ thuộc độ sáng vì nắng và bóng râm đổi trong buổi chơi.
    static func distance(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == 3, b.count == 3 else { return 1 }
        let rg = (a[0] - a[1]) - (b[0] - b[1]), gb = (a[1] - a[2]) - (b[1] - b[2])
        let light = (a.reduce(0, +) - b.reduce(0, +)) / 3 * 0.5
        return (rg * rg + gb * gb + light * light).squareRoot()
    }

    private static func centre(_ f: PoseFrame) -> Point2? {
        guard let a = f.joints[.leftHip], let b = f.joints[.rightHip] else { return nil }
        return Point2((a.x + b.x) / 2, (a.y + b.y) / 2)
    }

    private static func height(_ f: PoseFrame) -> Double? {
        guard let hip = centre(f), let s = f.joints[.leftShoulder] ?? f.joints[.rightShoulder] else { return nil }
        let torso = abs(hip.y - s.y)
        return torso > 5 ? torso * 3 : nil
    }
}

public enum Highlights {
    /// Pha được đánh dấu sao luôn có mặt; còn lại ưu tiên pha nhiều cú và dài. Trả về theo thứ tự thời gian.
    public static func pick(from rallies: [Rally], count: Int, speeds: [UUID: Double] = [:]) -> [Rally] {
        func score(_ r: Rally) -> Double {
            (r.isFavorite ? 1000 : 0) + Double(r.hits.count) + r.duration * 0.3 + (speeds[r.id] ?? 0) / 25
        }
        return rallies.sorted { score($0) > score($1) }.prefix(count).sorted { $0.start < $1.start }
    }
}

/// Số liệu một buổi, dùng cho thẻ tóm tắt và biểu đồ tiến bộ.
public struct SessionStats: Codable, Hashable, Sendable {
    public var rallyCount: Int
    public var playTime: Double
    public var averageHits: Double
    public var longestRally: Int
    public var serveCount: Int
    /// Phần cú có ít nhất một lỗi tư thế, 0...1. nil khi chưa phân tích.
    public var issueRate: Double?
    public var shortRate: Double?
    public var topSpeed: Double?
    /// Số cú của người chơi phía gần máy (hoặc số tiếng bóng khi chưa phân tích).
    public var strokeCount: Int
    /// Phần bóng rơi trong 3 m cuối sân, 0...1.
    public var deepRate: Double?
    public var averageSpeed: Double?

    public init(rallies: [Rally], swings: [Swing], shots: [Shot]) {
        rallyCount = rallies.count
        playTime = rallies.map(\.duration).reduce(0, +)
        averageHits = rallies.isEmpty ? 0 : Double(rallies.map(\.hits.count).reduce(0, +)) / Double(rallies.count)
        longestRally = rallies.map(\.hits.count).max() ?? 0
        serveCount = swings.filter { $0.kind == .serve }.count
        issueRate = swings.count < 5 ? nil : Double(swings.filter { !$0.issues.isEmpty }.count) / Double(swings.count)
        let mine = shots.filter { $0.awayFromCamera == true && $0.depthClass != nil }
        shortRate = mine.count < 5 ? nil : Double(mine.filter { $0.depthClass == .short }.count) / Double(mine.count)
        topSpeed = shots.compactMap(\.speed).max()
        strokeCount = swings.isEmpty ? rallies.map(\.hits.count).reduce(0, +) : swings.count
        deepRate = mine.count < 5 ? nil : Double(mine.filter { $0.depthClass == .deep }.count) / Double(mine.count)
        let speeds = shots.filter { $0.awayFromCamera == true }.compactMap(\.speed)
        averageSpeed = speeds.count < 3 ? nil : speeds.reduce(0, +) / Double(speeds.count)
    }
}
