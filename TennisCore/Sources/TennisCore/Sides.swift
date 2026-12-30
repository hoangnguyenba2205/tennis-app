import Foundation

/// Người dùng cho biết: ở pha quanh giây này, mình đứng phía gần máy hay phía bên kia.
public struct SideMark: Codable, Hashable, Sendable {
    public var time: Double
    public var isNear: Bool
    public init(time: Double, isNear: Bool) { self.time = time; self.isNear = isNear }
}

/// Suy ra từng pha người dùng đứng phía nào, để tô màu theo người chứ không theo phía sân.
/// Đổi sân thì người ở phía gần máy mặc áo khác, nên dựa vào người mà app nhận ra ở phía đó.
public enum SideFinder {
    public struct Side: Hashable, Sendable {
        /// Bên người dùng đứng phía gần máy.
        public var isNear: Bool
        /// false: chỉ là đoán theo pha bên cạnh, không nên tính vào số liệu.
        public var isSure: Bool
    }

    /// Không nhận ra ai mà pha đã biết gần nhất cách quá chừng này giây thì có thể hai bên đã đổi sân.
    static let reach = 120.0

    public struct RallyInfo: Sendable {
        public var start: Double, end: Double
        /// Số cú của từng người nhận ra được ở phía gần máy.
        public var players: [UUID: Int]
        public init(start: Double, end: Double, players: [UUID: Int]) { self.start = start; self.end = end; self.players = players }
        var middle: Double { (start + end) / 2 }
    }

    /// Theo thứ tự các pha. nil khi người dùng chưa cho biết lần nào.
    public static func sides(_ rallies: [RallyInfo], marks: [SideMark]) -> [Side?] {
        guard !marks.isEmpty else { return rallies.map { _ in nil } }
        let team = teams(rallies)
        let own: [UUID?] = rallies.map { r in
            r.players.max { ($0.value, $0.key.uuidString) < ($1.value, $1.key.uuidString) }.map { team[$0.key] ?? $0.key }
        }
        /// Pha chứa giây này, hoặc pha gần nhất nếu pha đó đã bị cắt lại.
        func place(_ t: Double) -> Int? {
            rallies.indices.min { away(rallies[$0], t) < away(rallies[$1], t) }
        }
        var fixed: [Int: Bool] = [:]
        for m in marks { if let i = place(m.time), away(rallies[i], m.time) < 5 { fixed[i] = m.isNear } }
        guard !fixed.isEmpty else { return rallies.map { _ in nil } }

        func nearest(_ i: Int, _ list: [Int]) -> Int? { list.min { abs(rallies[$0].middle - rallies[i].middle) < abs(rallies[$1].middle - rallies[i].middle) } }
        let known = fixed.keys.sorted()
        // Có người thứ ba thì "không phải mình" chưa chắc đã là đối thủ. Người chỉ thấy ở một pha thì coi là nhận nhầm.
        let regular = Set(Dictionary(grouping: own.compactMap { $0 }, by: { $0 }).filter { $0.value.count >= 2 }.keys)
        var result: [Side?] = rallies.indices.map { i in
            if let v = fixed[i] { return Side(isNear: v, isSure: true) }
            guard let me = own[i] else { return nil }
            if let j = nearest(i, known.filter { own[$0] == me }) { return Side(isNear: fixed[j]!, isSure: true) }
            // Phía gần máy giờ là người khác: hai bên đã đổi sân.
            return nearest(i, known.filter { own[$0] != nil }).map { Side(isNear: !fixed[$0]!, isSure: regular.union([me, own[$0]!]).count <= 2) }
        }
        let sure = result.indices.filter { result[$0] != nil }
        for i in result.indices where result[i] == nil {
            guard let j = nearest(i, sure), let near = result[j] else { continue }
            let before = sure.last { $0 < i }.flatMap { result[$0] }, after = sure.first { $0 > i }.flatMap { result[$0] }
            // Hai pha hai bên giống nhau thì ở giữa cũng vậy.
            let isBetween = before != nil && before == after
            let gap = max(0, rallies[i].start - rallies[j].end, rallies[j].start - rallies[i].end)
            result[i] = Side(isNear: near.isNear, isSure: near.isSure && (isBetween || before?.isNear == near.isNear && after == nil && gap < reach || before == nil && gap < reach))
        }
        return result
    }

    private static func away(_ r: RallyInfo, _ t: Double) -> Double { max(0, r.start - t, t - r.end) }

    /// Hai người cùng đánh ở phía gần máy trong nhiều pha là một đội (đánh đôi).
    private static func teams(_ rallies: [RallyInfo]) -> [UUID: UUID] {
        var seen: [UUID: Int] = [:]
        for r in rallies { for p in r.players.keys { seen[p, default: 0] += 1 } }
        let all = seen.keys.sorted { $0.uuidString < $1.uuidString }
        var team = Dictionary(uniqueKeysWithValues: all.map { ($0, $0) })
        for (i, a) in all.enumerated() {
            for b in all[(i + 1)...] {
                let both = rallies.filter { $0.players[a] != nil && $0.players[b] != nil }.count
                // Lâu lâu nhận nhầm một cú thì chưa phải là cùng đội.
                guard both >= 2, both * 4 >= min(seen[a]!, seen[b]!), let from = team[b], let to = team[a] else { continue }
                for k in all where team[k] == from { team[k] = to }
            }
        }
        return team
    }
}
