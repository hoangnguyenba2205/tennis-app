import Foundation

/// Đầu sân, đặt theo máy chính: `home` là phía máy chính đứng.
public enum CourtEnd: Int, Codable, Sendable, CaseIterable {
    case home, away
    public var other: CourtEnd { self == .home ? .away : .home }
}

/// Một cú đánh do một máy nhìn thấy, đã đổi về toạ độ sân và giờ của máy chính.
public struct SeenStroke: Codable, Hashable, Sendable {
    public var start: Double, end: Double
    public var from: CourtEnd
    public var landing: Point2?
    /// Sai số chuẩn của chỗ rơi theo chiều ngang và chiều dọc sân, mét.
    public var spread: Point2?
    /// Thấy tận mắt lúc nảy, hay chỉ tính từ đường bay.
    public var sawBounce = false
    /// Bóng mất dấu cách lưới bao nhiêu mét, âm là chưa qua lưới. Chỉ có khi không thấy bóng nảy.
    public var lostPast: Double?
    /// Khoảng cách tới mép lưới. nil: không thấy bóng qua lưới.
    public var netClearance: Double?
    public var speed: Double?
    public var isServe = false
    /// Số máy cùng thấy cú này, và số máy cùng thấy nó nảy gần như một chỗ.
    public var views = 1, bounces = 0

    public init(start: Double, end: Double, from: CourtEnd, landing: Point2? = nil, spread: Point2? = nil, sawBounce: Bool = false,
                netClearance: Double? = nil, speed: Double? = nil, isServe: Bool = false) {
        self.start = start; self.end = end; self.from = from; self.landing = landing; self.spread = spread
        self.sawBounce = sawBounce; self.netClearance = netClearance; self.speed = speed; self.isServe = isServe
    }

    /// nil khi đường bay không đủ rõ để coi là một cú đánh.
    public init?(_ shot: Shot, camera: CameraModel) {
        guard let away = shot.awayFromCamera, (shot.trust ?? 0) >= 0.5 else { return nil }
        self.init(start: shot.start, end: shot.end, from: away ? .home : .away, netClearance: shot.netClearance, speed: shot.speed, isServe: shot.isServe ?? false)
        if let spot = shot.landing, let s = camera.groundSpread(at: spot) {
            landing = spot; spread = s; sawBounce = true; bounces = 1
            return
        }
        lostPast = shot.lost.map { away ? $0.y - Court.netY : Court.netY - $0.y }
        if let spot = shot.reach, let gap = shot.reachGap {
            landing = spot
            // Người ở xa đánh lại phía máy: tính từ đường bay còn khá đúng. Bóng bay ra xa thì sai số gấp mấy lần.
            let far = away ? 2.0 : 1.0
            spread = Point2(0.35 + 1.2 * gap, far * (0.9 + 3 * gap))
        }
    }

    /// Đổi sang toạ độ của máy đứng ở đầu sân bên kia.
    public func flipped() -> SeenStroke {
        var s = self
        s.from = from.other
        s.landing = landing.map { Point2(-$0.x, Court.length - $0.y) }
        return s
    }

    public func shifted(by dt: Double) -> SeenStroke { var s = self; s.start += dt; s.end += dt; return s }
}

extension CameraModel {
    /// Sai số chỗ nảy: lệch vài điểm ảnh khi đánh dấu sân và khi dò bóng, cộng với việc bóng chạm đất giữa hai khung hình.
    /// Càng xa máy thì một điểm ảnh càng ứng với nhiều mét.
    public func groundSpread(at p: Point2, pixels: Double = 1.5) -> Point2? {
        guard let q = project(Vec3(p.x, p.y, 0)), let u = ground(Point2(q.x + 1, q.y)), let v = ground(Point2(q.x, q.y + 1)) else { return nil }
        let sx = hypot(u.x - p.x, v.x - p.x) * pixels, sy = hypot(u.y - p.y, v.y - p.y) * pixels
        // Lúc nảy rơi vào giữa hai khung hình nên bóng còn cao khoảng một gang; nhìn càng xiên thì độ cao đó càng đẩy chỗ rơi ra xa.
        let slant = hypot(p.x - position.x, p.y - position.y) / max(1, position.z)
        return Point2(hypot(sx, 0.08), hypot(sy, 0.1 * slant))
    }
}

/// Gộp cú đánh hai máy cùng thấy thành một.
public enum StrokeMerger {
    public static func merge(_ mine: [SeenStroke], _ other: [SeenStroke]) -> [SeenStroke] {
        var rest = other, result: [SeenStroke] = []
        for a in mine {
            // Máy ở xa người đánh thường thấy bóng muộn hơn, tới khoảng 0,5 giây.
            guard let i = rest.indices.filter({ rest[$0].from == a.from && abs(rest[$0].start - a.start) < 0.55 })
                .min(by: { abs(rest[$0].start - a.start) < abs(rest[$1].start - a.start) }) else { result.append(a); continue }
            result.append(join(a, rest.remove(at: i)))
        }
        // Một máy có khi chẻ một cú làm hai mảnh: mảnh nào nằm lọt trong cú cùng chiều thì nhập vào.
        var out: [SeenStroke] = []
        for s in (result + rest).sorted(by: { $0.start < $1.start }) {
            if let i = out.indices.last, out[i].from == s.from, min(out[i].end, s.end) - s.start > 0.5 * min(out[i].end - out[i].start, s.end - s.start) {
                out[i] = join(out[i], s)
            } else { out.append(s) }
        }
        return out
    }

    private static func join(_ a: SeenStroke, _ b: SeenStroke) -> SeenStroke {
        var s = a
        s.start = min(a.start, b.start); s.end = max(a.end, b.end); s.views = a.views + b.views
        s.isServe = a.isServe || b.isServe
        // Máy ở phía người đánh đo tốc độ và độ cao qua lưới chắc hơn.
        let near = a.from == .home ? a : b, far = a.from == .home ? b : a
        s.speed = near.speed ?? far.speed
        s.lostPast = [a.lostPast, b.lostPast].compactMap { $0 }.max()
        s.netClearance = near.netClearance ?? far.netClearance
        if a.sawBounce != b.sawBounce {
            let c = a.sawBounce ? a : b
            s.landing = c.landing; s.spread = c.spread; s.sawBounce = true; s.lostPast = nil; s.bounces = c.bounces
        } else if let p = a.landing, let q = b.landing, let u = a.spread, let v = b.spread {
            func mix(_ p: Double, _ q: Double, _ u: Double, _ v: Double) -> (Double, Double) {
                let wu = 1 / (u * u), wv = 1 / (v * v), m = (p * wu + q * wv) / (wu + wv)
                // Hai máy nói khác nhau nhiều thì tăng sai số lên cho đúng mức nghi ngờ.
                return (m, abs(p - q) > 2.5 * hypot(u, v) ? abs(p - q) / 2 : (1 / (wu + wv)).squareRoot())
            }
            let x = mix(p.x, q.x, u.x, v.x), y = mix(p.y, q.y, u.y, v.y)
            s.landing = Point2(x.0, y.0); s.spread = Point2(x.1, y.1)
            if a.sawBounce, b.sawBounce { s.bounces = abs(p.y - q.y) < 2.5 * hypot(u.y, v.y) ? a.bounces + b.bounces : 1 }
        } else if s.landing == nil { s.landing = b.landing; s.spread = b.spread }
        return s
    }
}

/// Kết luận của trọng tài về một pha.
public struct Call: Codable, Hashable, Sendable {
    public enum Verdict: Codable, Hashable, Sendable { case point(CourtEnd), fault }
    public enum Reason: String, Codable, Sendable { case ace, unreturned, out, net, serveOut, serveNet, unclear }
    public var verdict: Verdict
    public var reason: Reason
    /// false: vẫn đoán một bên nhưng nên hỏi lại người chơi.
    public var isSure: Bool
    public var start: Double, end: Double
    public var strokes: Int
    public var server: CourtEnd
    /// Cách vạch gần nhất bao nhiêu mét ở cú quyết định, dương là ra ngoài.
    public var margin: Double?

    public init(verdict: Verdict, reason: Reason, isSure: Bool, start: Double, end: Double, strokes: Int, server: CourtEnd, margin: Double?) {
        self.verdict = verdict; self.reason = reason; self.isSure = isSure; self.start = start; self.end = end
        self.strokes = strokes; self.server = server; self.margin = margin
    }
}

/// Quyết định ai thắng pha từ chuỗi cú đánh. Người thắng là người đánh quả cuối cùng rơi trong sân.
public struct Referee: Sendable {
    public var isDoubles = false
    /// Bóng nảy xong mà chừng này giây không ai đánh nữa thì pha đã hết.
    public var quiet = 1.6
    /// Còn nghe tiếng bóng thì có thể máy vừa bỏ sót một cú: chờ thêm tới chừng này giây.
    public var patience = 3.6
    /// Phải cách vạch bao nhiêu lần sai số mới dám khẳng định.
    public var certainty = 2.0
    public init(isDoubles: Bool = false) { self.isDoubles = isDoubles }

    private struct Spot { var margin: Double; var isSure: Bool; var isIn: Bool { margin <= 0 } }

    /// `x`, `far`: nửa bề rộng và độ sâu tối đa tính từ lưới.
    private func judge(_ s: SeenStroke, half: Double, depth: Double) -> Spot? {
        guard let p = s.landing, let e = s.spread else { return nil }
        // Bóng chạm mép vạch vẫn là trong, nên cộng bán kính bóng.
        let away = s.from == .home ? p.y - Court.netY : Court.netY - p.y
        let dx = abs(p.x) - half - 0.033, dy = away - depth - 0.033, short = -away
        // Chỉ một máy thấy thì không có gì để đối chiếu, nên đòi cách vạch xa hơn.
        let certainty = s.views > 1 ? self.certainty : self.certainty * 1.75
        let list = [(dx, e.x), (dy, e.y), (short, e.y)]
        let worst = list.max { $0.0 < $1.0 }!
        if worst.0 > 0 { return Spot(margin: worst.0, isSure: list.contains { $0.0 > certainty * $0.1 }) }
        return Spot(margin: worst.0, isSure: list.allSatisfy { $0.0 < -certainty * $0.1 })
    }

    /// `through`: đã xem hình tới giây này. `server` nil: chưa biết ai giao, lấy theo cú đầu.
    /// Trả về nil khi pha chưa xong hoặc chưa thấy pha nào.
    /// `hits`: các tiếng bóng nghe được, để biết có cú nào máy không nhìn thấy.
    /// `isPair`: có hai máy, nên chỉ nói chắc khi cả hai cùng thấy chỗ nảy.
    public func call(_ seen: [SeenStroke], hits: [Double] = [], server expected: CourtEnd?, through now: Double, isPair: Bool = false) -> Call? {
        // Bóng nảy lên sau cú trước hay bị đọc thành một cú mới: không qua lưới, không nảy, không có tiếng vợt.
        let all = hits.isEmpty ? seen : seen.filter { s in
            s.sawBounce || s.netClearance != nil || s.isServe || heard(hits, from: s.start - 0.15, to: s.start + 0.2)
        }
        // Pha bắt đầu ở quả giao. Bóng chuyền qua lại lúc nghỉ thường nhẹ và không từ trên cao.
        guard let first = all.firstIndex(where: { opens($0, expected) }) ?? missedServe(all, expected) else { return nil }
        var rally = [all[first]]
        for s in all[(first + 1)...] {
            let end = rally[rally.count - 1].end, gap = s.start - end
            // Khoảng trống dài chỉ là một pha khi giữa chừng có tiếng đánh; quả giao mới thì luôn là pha mới.
            if gap > patience || gap > 1.8 && (opens(s, expected) || !heard(hits, from: end + 0.1, to: s.start - 0.2)) { break }
            rally.append(s)
        }
        let last = rally[rally.count - 1]
        let missed = heard(hits, from: last.end + 0.1, to: last.end + quiet)
        guard now - last.end >= (missed ? patience : quiet) else { return nil }
        let opening = rally[0], server = expected ?? opening.from
        func call(_ v: Call.Verdict, _ r: Call.Reason, _ sure: Bool, _ m: Double? = nil) -> Call {
            Call(verdict: v, reason: r, isSure: sure && !missed && (!isPair || r == .net || r == .serveNet || rally[rally.count - 1].bounces > 1), start: opening.start, end: last.end, strokes: rally.count, server: server, margin: m)
        }

        let half = isDoubles ? Court.doublesHalf : Court.singlesHalf
        if opening.from == server {
            let box = judge(opening, half: Court.singlesHalf, depth: Court.serviceFromNet)
            // Quả giao hỏng thường vẫn được đánh trả một cái rồi mới dừng.
            if let box, !box.isIn, box.isSure && opening.sawBounce ? rally.count <= 2 : rally.count == 1 && !missed { return call(.fault, .serveOut, box.isSure && opening.sawBounce && box.margin < 2.5 && rally.count == 1, box.margin) }
            if rally.count == 1, !missed {
                if stopped(opening) { return call(.fault, .serveNet, opening.views > 1 && !opening.sawBounce) }
                guard let box else { return call(.fault, .unclear, false) }
                return call(.point(server), .ace, box.isSure && opening.sawBounce, box.margin)
            }
        }
        if stopped(last) { return call(.point(last.from.other), .net, last.views > 1 || (last.netClearance ?? 0) < -0.1) }
        guard let spot = judge(last, half: half, depth: Court.netY) else { return call(.point(last.from.other), .unclear, false) }
        let clear = spot.isSure && last.sawBounce
        return spot.isIn ? call(.point(last.from), .unreturned, clear, spot.margin) : call(.point(last.from.other), .out, clear, spot.margin)
    }

    private func heard(_ hits: [Double], from: Double, to: Double) -> Bool { hits.contains { $0 > from && $0 < to } }

    private func opens(_ s: SeenStroke, _ server: CourtEnd?) -> Bool {
        (server == nil || s.from == server) && (s.isServe && (s.speed ?? 60) >= 45 || (s.speed ?? 0) >= 75)
    }

    /// Không thấy quả giao nhưng thấy bóng qua lại: vẫn là một pha.
    private func missedServe(_ all: [SeenStroke], _ server: CourtEnd?) -> Int? {
        all.indices.dropLast().first { i in
            let a = all[i], b = all[i + 1]
            return a.from != b.from && b.start - a.end < 1.2 && (a.speed ?? 60) >= 45 && (b.speed ?? 60) >= 45
        }
    }

    /// Bóng không qua được lưới.
    private func stopped(_ s: SeenStroke) -> Bool {
        if s.sawBounce, let p = s.landing { return s.from == .home ? p.y < Court.netY : p.y > Court.netY }
        guard let c = s.netClearance else { return true }
        if c < -0.05 { return true }
        // Đang bay tự nhiên mất hút quanh lưới, không máy nào thấy nảy.
        if let past = s.lostPast, abs(past) < 1.5, c < 0.6 { return true }
        // Sát mép lưới rồi mất hút ngay gần lưới: gần như chắc là vướng lưới.
        guard !s.sawBounce, c < 0.15, let p = s.landing, let e = s.spread else { return false }
        return (s.from == .home ? p.y - Court.netY : Court.netY - p.y) < 1.5 * e.y
    }
}

/// Bảng điểm sống: mỗi pha một dòng, sửa dòng nào thì tính lại từ đầu.
public struct LiveScore: Codable, Hashable, Sendable {
    public struct Entry: Identifiable, Codable, Hashable, Sendable {
        public var id = UUID()
        /// Kết luận của app; nil là người chơi tự bấm.
        public var call: Call?
        /// nil: đánh lại, không tính.
        public var event: Match.Event?
        public var isConfirmed: Bool
    }

    public private(set) var match: Match
    public private(set) var entries: [Entry] = []
    /// Bên A đứng ở đầu sân nào lúc bắt đầu.
    public var firstEnd: CourtEnd
    /// Người chơi có đổi sân sau các game lẻ không.
    public var changesEnds: Bool

    public init(match: Match, firstEnd: CourtEnd = .home, changesEnds: Bool = true) {
        self.match = match
        self.firstEnd = firstEnd
        self.changesEnds = changesEnds
    }

    public func end(of side: Side) -> CourtEnd { end(of: side, in: match.state) }
    private func end(of side: Side, in state: MatchState) -> CourtEnd {
        let a = changesEnds && state.endChanges % 2 == 1 ? firstEnd.other : firstEnd
        return side == .a ? a : a.other
    }
    public func side(at end: CourtEnd) -> Side { self.end(of: .a) == end ? .a : .b }
    public var serverEnd: CourtEnd { end(of: match.state.server) }

    @discardableResult public mutating func add(_ call: Call) -> Entry? {
        guard match.state.winner == nil else { return nil }
        let event: Match.Event
        switch call.verdict {
        case .fault: event = .fault
        case .point(let end): event = .point(side(at: end))
        }
        return append(Entry(call: call, event: event, isConfirmed: call.isSure))
    }

    @discardableResult public mutating func add(_ event: Match.Event) -> Entry? {
        guard match.state.winner == nil else { return nil }
        return append(Entry(call: nil, event: event, isConfirmed: true))
    }

    private mutating func append(_ e: Entry) -> Entry { entries.append(e); replay(); return e }

    /// Sửa kết quả một pha. `event` nil là đánh lại.
    public mutating func fix(_ id: UUID, _ event: Match.Event?) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].event = event
        entries[i].isConfirmed = true
        replay()
    }

    public mutating func undo() { if entries.popLast() != nil { replay() } }
    public mutating func finish(at date: Date) { match.endedAt = date }

    private mutating func replay() { match.replay(entries.compactMap(\.event)) }
}

/// Gói tin giữa hai máy. Danh sách cú đánh luôn gửi lại nguyên cả đoạn đang xét nên mất một gói cũng không sao.
public enum LivePacket: Codable, Sendable {
    case hello(version: Int)
    case ping(sent: Double)
    case pong(sent: Double, remote: Double)
    /// Giờ và toạ độ theo máy gửi. `through`: đã xem hình tới giây này.
    case seen(strokes: [SeenStroke], hits: [Double], through: Double)
    /// Bảng điểm từ máy chính.
    case score(LiveScore, closed: Double)
    case command(LiveCommand)
    /// Máy chính đã bắt đầu hoặc đã dừng trận.
    case running(Bool)
    /// Máy phụ báo tình trạng của mình.
    case ready(seesCourt: Bool, isRecording: Bool)

    public static let version = 1

    /// 4 byte độ dài rồi tới JSON.
    public func framed() throws -> Data {
        let body = try JSONEncoder().encode(self)
        return withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
    }

    /// Lấy các gói đã đủ khỏi `buffer`. Gói hỏng thì bỏ qua; độ dài vô lý thì ném lỗi để nối lại.
    public static func take(from buffer: inout Data) throws -> [LivePacket] {
        var result: [LivePacket] = []
        while buffer.count >= 4 {
            let size = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard size < 4_000_000 else { throw CocoaError(.coderReadCorrupt) }
            guard buffer.count >= 4 + size else { break }
            let body = Data(buffer.dropFirst(4).prefix(size))
            buffer = Data(buffer.dropFirst(4 + size))
            if let p = try? JSONDecoder().decode(LivePacket.self, from: body) { result.append(p) }
        }
        return result
    }
}

/// Điều người chơi bấm, ở máy nào cũng được.
public enum LiveCommand: Codable, Hashable, Sendable {
    case point(Side), fault, undo, swapEnds
    /// Sửa kết quả một pha; `to` nil là đánh lại.
    case fix(UUID, to: Match.Event?)
}

extension LiveScore {
    public mutating func apply(_ c: LiveCommand) {
        switch c {
        case .point(let side): add(.point(side))
        case .fault: add(.fault)
        case .undo: undo()
        case .swapEnds: firstEnd = firstEnd.other
        case .fix(let id, let side): fix(id, side)
        }
    }

    /// Câu đọc to sau mỗi pha: lý do trước, tỉ số sau, điểm người giao đọc trước như trọng tài.
    public func announcement(after entry: Entry) -> String {
        let s = match.state
        var words: [String] = []
        if let c = entry.call {
            switch c.reason {
            case .ace: words.append(tr("Giao bóng ăn điểm", "Ace"))
            case .out: words.append(tr("Ra ngoài", "Out"))
            case .net: words.append(tr("Chạm lưới", "Net"))
            case .serveOut, .serveNet: words.append(entry.event == .fault ? tr("Giao hỏng", "Fault") : "")
            case .unreturned, .unclear: break
            }
            if !entry.isConfirmed {
                if case .point(let side)? = entry.event { words.append(tr("Chưa chắc, tạm tính cho \(match.names[side.rawValue])", "Not sure, point to \(match.names[side.rawValue]) for now")) }
                else { words.append(tr("Chưa chắc", "Not sure")) }
            }
        }
        if let w = s.winner { words.append(tr("\(match.names[w.rawValue]) thắng trận", "Game, set and match, \(match.names[w.rawValue])")) }
        else if entry.event == .fault, s.secondServe { words.append(tr("Giao quả hai", "Second serve")) }
        else { words.append(scoreWords(s)) }
        return words.filter { !$0.isEmpty }.joined(separator: ". ")
    }

    private func scoreWords(_ s: MatchState) -> String {
        let a = s.server, b = a.other
        if s.points == [0, 0] {
            guard s.games != [0, 0] else { return s.sets.isEmpty ? "" : tr("Hết set", "Set") }
            return tr("Hết game. \(match.names[0]) \(s.games[0]), \(match.names[1]) \(s.games[1])", "Game. \(match.names[0]) \(s.games[0]), \(match.names[1]) \(s.games[1])")
        }
        let x = s.pointText(a), y = s.pointText(b)
        if x == "Lợi" || y == "Lợi" { let n = match.names[(x == "Lợi" ? a : b).rawValue]; return tr("Lợi \(n)", "Advantage \(n)") }
        if x == y { return x == "40" ? tr("40 đều", "Deuce") : tr("\(x) đều", "\(x) all") }
        let zero = tr("không", "love")
        return "\(x == "0" ? zero : x), \(y == "0" ? zero : y)"
    }
}
