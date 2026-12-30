import Foundation

public enum Side: Int, Codable, Sendable, CaseIterable {
    case a, b
    public var other: Side { self == .a ? .b : .a }
}

public struct SetScore: Codable, Hashable, Sendable {
    public var a: Int, b: Int
    /// Điểm tie-break nếu có.
    public var tiebreak: [Int]?
    public init(a: Int, b: Int, tiebreak: [Int]? = nil) {
        self.a = a
        self.b = b
        self.tiebreak = tiebreak
    }
}

/// Trận đấu lưu dưới dạng chuỗi sự kiện; tỉ số luôn tính lại từ đầu nên hoàn tác không bao giờ lệch.
public struct Match: Identifiable, Codable, Hashable, Sendable {
    public struct Rules: Codable, Hashable, Sendable {
        /// 1 hoặc 2 set thắng.
        public var setsToWin: Int
        public var noAd: Bool
        /// Set quyết định thay bằng tie-break 10 điểm.
        public var superTiebreak: Bool
        public init(setsToWin: Int = 2, noAd: Bool = false, superTiebreak: Bool = false) {
            self.setsToWin = setsToWin
            self.noAd = noAd
            self.superTiebreak = superTiebreak
        }
    }

    public enum Event: Codable, Hashable, Sendable {
        case point(Side)
        case fault
    }

    public var id = UUID()
    public var names: [String]
    public var rules: Rules
    public var firstServer: Side
    public var startedAt: Date
    public var endedAt: Date?
    public private(set) var events: [Event] = []

    public init(names: [String] = ["Mình", "Đối thủ"], rules: Rules = Rules(), firstServer: Side = .a, startedAt: Date = Date()) {
        self.names = names
        self.rules = rules
        self.firstServer = firstServer
        self.startedAt = startedAt
    }

    public mutating func point(to side: Side) { if state.winner == nil { events.append(.point(side)) } }
    public mutating func fault() { if state.winner == nil { events.append(.fault) } }
    public mutating func undo() { _ = events.popLast() }
    /// Ghi lại toàn bộ diễn biến, dùng khi sửa một điểm ở giữa.
    public mutating func replay(_ new: [Event]) { events = new }

    public var state: MatchState {
        var s = MatchState(rules: rules, server: firstServer)
        for event in events { s.apply(event) }
        return s
    }
}

public struct MatchState: Hashable, Sendable {
    let rules: Match.Rules
    public private(set) var sets: [SetScore] = []
    public private(set) var games = [0, 0]
    public private(set) var points = [0, 0]
    public private(set) var secondServe = false
    public private(set) var winner: Side?
    public private(set) var serves = [0, 0]
    public private(set) var doubleFaults = [0, 0]
    public private(set) var totalPoints = 0
    /// Số lần hai bên đã đổi sân theo luật: sau các game lẻ, và mỗi 6 điểm trong tie-break.
    public private(set) var endChanges = 0
    /// Người giao đầu game hiện tại; trong tie-break thì đổi theo điểm.
    private var gameServer: Side

    init(rules: Match.Rules, server: Side) {
        self.rules = rules
        gameServer = server
    }

    public func setsWon(_ side: Side) -> Int {
        sets.filter { side == .a ? $0.a > $0.b : $0.b > $0.a }.count
    }

    private var isSuperTiebreak: Bool {
        rules.superTiebreak && rules.setsToWin > 1
            && setsWon(.a) == rules.setsToWin - 1 && setsWon(.b) == rules.setsToWin - 1
    }

    public var inTiebreak: Bool { winner == nil && (games == [6, 6] || isSuperTiebreak) }

    /// Tie-break: người đầu giao 1 quả, sau đó mỗi bên 2 quả.
    public var server: Side {
        guard inTiebreak else { return gameServer }
        return ((points[0] + points[1] + 1) / 2) % 2 == 0 ? gameServer : gameServer.other
    }

    public func pointText(_ side: Side) -> String {
        let p = points[side.rawValue], q = points[side.other.rawValue]
        if inTiebreak { return String(p) }
        if p >= 3, q >= 3 { return p > q ? "Lợi" : "40" }
        return ["0", "15", "30", "40"][min(p, 3)]
    }

    mutating func apply(_ event: Match.Event) {
        guard winner == nil else { return }
        let serving = server
        serves[serving.rawValue] += 1
        switch event {
        case .fault:
            if secondServe {
                doubleFaults[serving.rawValue] += 1
                score(serving.other)
            } else {
                secondServe = true
            }
        case .point(let side):
            score(side)
        }
    }

    private mutating func score(_ side: Side) {
        secondServe = false
        totalPoints += 1
        let i = side.rawValue, j = side.other.rawValue
        points[i] += 1
        if inTiebreak {
            let superTiebreak = isSuperTiebreak
            guard points[i] >= (superTiebreak ? 10 : 7), points[i] - points[j] >= 2 else {
                if (points[0] + points[1]) % 6 == 0 { endChanges += 1 }
                return
            }
            let final = points
            games[i] += 1
            if (games[0] + games[1]) % 2 == 1 { endChanges += 1 }
            finishSet(tiebreak: final)
        } else {
            guard points[i] >= 4, points[i] - points[j] >= (rules.noAd ? 1 : 2) else { return }
            games[i] += 1
            if (games[0] + games[1]) % 2 == 1 { endChanges += 1 }
            if games[i] >= 6, games[i] - games[j] >= 2 { finishSet(tiebreak: nil) }
        }
        points = [0, 0]
        gameServer = gameServer.other
    }

    private mutating func finishSet(tiebreak: [Int]?) {
        sets.append(SetScore(a: games[0], b: games[1], tiebreak: tiebreak))
        games = [0, 0]
        if let side = Side.allCases.first(where: { setsWon($0) >= rules.setsToWin }) { winner = side }
    }
}
