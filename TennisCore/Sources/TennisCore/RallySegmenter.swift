import Foundation

public struct Rally: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var hits: [Double]
    public var isFavorite: Bool
    /// Máy không chắc đây là pha bóng: giữ lại để người dùng quyết định, thay vì lặng lẽ bỏ mất.
    public var isUnsure: Bool?

    public init(id: UUID = UUID(), start: Double, end: Double, hits: [Double] = [], isFavorite: Bool = false) {
        self.id = id
        self.start = start
        self.end = end
        self.hits = hits
        self.isFavorite = isFavorite
    }

    public var duration: Double { end - start }

    /// Pha sau khi kéo mép: ngắn nhất 1 giây, không chồm sang pha bên cạnh, bỏ tiếng bóng nằm ngoài.
    public func trimmed(start: Double, end: Double, within limits: ClosedRange<Double>) -> Rally {
        var r = self
        r.start = max(limits.lowerBound, min(start, self.end - 1))
        r.end = min(limits.upperBound, max(end, r.start + 1))
        r.hits = hits.filter { $0 >= r.start && $0 <= r.end }
        return r
    }
}

extension Array where Element == Rally {
    /// Khoảng một pha được phép nới tới: hết pha trước tới đầu pha sau.
    public func limits(of id: UUID, duration: Double) -> ClosedRange<Double> {
        guard let r = first(where: { $0.id == id }) else { return 0...Swift.max(0, duration) }
        let before = filter { $0.id != id && $0.end <= r.start + 0.01 }.map(\.end).max() ?? 0
        let after = filter { $0.id != id && $0.start >= r.end - 0.01 }.map(\.start).min() ?? duration
        return Swift.min(before, r.start)...Swift.max(after, r.end)
    }
}

/// Gom tiếng đánh bóng thành từng pha.
public struct RallySegmenter: Sendable {
    /// Im lâu hơn mức này thì coi như pha đã xong. Bóng lốp có thể bay gần 3 s.
    public var maxGap = 3.5
    /// 1 = giữ cả quả giao hỏng, 2 = bỏ tiếng đơn lẻ.
    public var minHits = 2
    public var preRoll = 2.0
    public var postRoll = 1.5
    /// Mỗi pha phải có ít nhất một tiếng gần mức to nhất buổi (cú của người đứng gần máy).
    /// Nhờ vậy bỏ được phần lớn tiếng sân bên cạnh.
    public var nearHitMargin = 14.0
    public init() {}

    public func segment(hits: [Hit], duration: Double) -> [Rally] {
        guard !hits.isEmpty else { return [] }
        let strengths = hits.map(\.strength).sorted()
        let loud = strengths[min(strengths.count - 1, Int(Double(strengths.count) * 0.9))]

        var groups: [[Hit]] = []
        for hit in hits.sorted(by: { $0.time < $1.time }) {
            if let last = groups.last?.last, hit.time - last.time <= maxGap {
                groups[groups.count - 1].append(hit)
            } else {
                groups.append([hit])
            }
        }

        var rallies: [Rally] = []
        for var group in groups {
            trimServeBounces(&group)
            guard group.count >= max(1, minHits),
                  let peak = group.map(\.strength).max(), peak >= loud - nearHitMargin
            else { continue }
            let start = max(0, group[0].time - preRoll)
            let end = min(duration, group[group.count - 1].time + postRoll)
            if let last = rallies.last, start < last.end {
                // Hai pha sát nhau: chia đôi khoảng giữa, không để chồng lên nhau.
                let middle = ((last.hits.last ?? last.end) + group[0].time) / 2
                rallies[rallies.count - 1].end = middle
                rallies.append(Rally(start: middle, end: end, hits: group.map(\.time)))
            } else {
                rallies.append(Rally(start: start, end: end, hits: group.map(\.time)))
            }
        }
        return rallies
    }

    /// Bỏ chuỗi đập bóng xuống sân trước khi giao: các tiếng đầu yếu hơn hẳn tiếng to nhất và nối nhau nhanh.
    /// Nhồi bóng bằng tay không thể nhanh hơn 0,42 giây một nhịp; nhanh hơn là tiếng vợt rồi tiếng tường.
    private func trimServeBounces(_ group: inout [Hit]) {
        guard let peak = group.map(\.strength).max() else { return }
        var drop = 0
        while drop + 1 < group.count,
              group[drop].strength < peak - 10,
              drop == 0 || (0.42..<1.0).contains(group[drop].time - group[drop - 1].time) {
            drop += 1
        }
        // Một tiếng yếu đứng đầu có thể là cú của người bên kia lưới, nên chỉ cắt khi có từ 2 tiếng.
        if drop >= 2 { group.removeFirst(drop) }
    }
}

/// Xem lại các pha cắt theo tiếng bằng đường bóng trên sân mình.
/// Tiếng sân bên cạnh hoặc tiếng nói làm nhiều pha dính vào nhau; bóng trên sân mình thì ngắt đúng lúc hết pha.
/// Các mức dưới đây chỉnh trên 6 buổi quay thật (khoảng 90 phút, 210 pha), điểm mốc là nhãn từng cú có sẵn trong video.
public struct RallyRefiner: Sendable {
    /// Không thấy bóng bay lâu hơn mức này là hết pha.
    public var maxGap = 3.0
    public var preRoll = 1.2
    public var postRoll = 1.2
    /// Tổng độ tin của các đoạn bay để tính là một pha. Mặc định: một cú dài có tiếng vợt đi kèm, hoặc hai cú dài.
    public var minWeight = 1.4
    public init(keepSingleHits: Bool = false) { if keepSingleHits { minWeight = 0.9 } }

    /// Các đoạn video đáng xem: quanh mọi tiếng va, kể cả tiếng lẻ. Không có tiếng nào thì xem hết.
    /// Chia nhỏ để đang làm mà tắt app thì chỉ mất đoạn dở.
    public static func parts(around hits: [Hit], duration: Double, pad: Double = 3, longest: Double = 120) -> [ClosedRange<Double>] {
        var spans: [ClosedRange<Double>] = hits.isEmpty ? [0...max(0, duration)] : []
        for t in hits.map(\.time).sorted() where t < duration {
            let span = max(0, t - pad)...min(duration, t + pad)
            if let last = spans.last, span.lowerBound <= last.upperBound {
                spans[spans.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else { spans.append(span) }
        }
        return spans.flatMap { s -> [ClosedRange<Double>] in
            let n = max(1, Int(((s.upperBound - s.lowerBound) / longest).rounded(.up))), step = (s.upperBound - s.lowerBound) / Double(n)
            return (0..<n).map { s.lowerBound + Double($0) * step...s.lowerBound + Double($0 + 1) * step }
        }
    }

    /// `cues`: các cú đọc theo cách chặt (`ShotBuilder.cues`), quyết định pha chắc chắn. `shots`: mọi đường bay đọc được,
    /// để vớt những pha mà cách chặt bỏ sót; các pha vớt được đánh dấu chưa chắc.
    public func refine(shots: [Shot], cues: [Shot], hits: [Hit], duration: Double) -> [Rally] {
        func base(_ s: Shot) -> Double {
            let heard = hits.contains { h in
                h.strength > 17 && ((-0.35..<0.45).contains(s.start - h.time) || abs(h.time - s.end) < 0.2)
            }
            return (s.end - s.start >= 0.3 ? 1 : 0.4) + (heard ? 0.7 : 0)
        }
        // Đoạn ngắn không có tiếng vợt thường là bóng nhặt, tay hoặc chim.
        let sure = join(cues.map { ($0.start, $0.end, base($0) + (($0.speed ?? 0) >= 50 ? 0.5 : 0)) }, least: 0.9)
        let maybe = join(shots.map { ($0.start, $0.end, base($0) + ($0.trust ?? 0)) }, least: 0.7)
        var rallies = clip(sure, duration)
        let extra = clip(maybe, duration).filter { m in rallies.allSatisfy { m.end <= $0.start || m.start >= $0.end } }
        rallies = (rallies + extra.map { var r = $0; r.isUnsure = true; return r }).sorted { $0.start < $1.start }
        for i in rallies.indices { rallies[i].hits = ownHits(in: rallies[i], shots: shots, hits: hits) }
        return rallies
    }

    private func join(_ flights: [(start: Double, end: Double, weight: Double)], least: Double) -> [ClosedRange<Double>] {
        var groups: [(start: Double, end: Double, weight: Double)] = []
        for f in flights.sorted(by: { $0.start < $1.start }) where f.weight >= least {
            if let last = groups.last, f.start - last.end <= maxGap {
                groups[groups.count - 1].end = max(last.end, f.end)
                groups[groups.count - 1].weight += f.weight
            } else { groups.append(f) }
        }
        return groups.filter { $0.weight >= minWeight }.map { $0.start...$0.end }
    }

    private func clip(_ groups: [ClosedRange<Double>], _ duration: Double) -> [Rally] {
        var rallies: [Rally] = []
        for g in groups {
            var start = max(0, g.lowerBound - preRoll)
            if let last = rallies.last, start < last.end {
                let middle = (last.end + start) / 2
                rallies[rallies.count - 1].end = middle
                start = middle
            }
            rallies.append(Rally(start: start, end: min(duration, g.upperBound + postRoll)))
        }
        return rallies
    }

    /// Chỉ giữ tiếng trùng lúc bóng trên sân mình đổi đường bay; hai tiếng sát nhau (vợt rồi nảy) tính là một.
    private func ownHits(in rally: Rally, shots: [Shot], hits: [Hit]) -> [Double] {
        var kept: [Hit] = []
        for h in hits where h.time > rally.start && h.time < rally.end {
            guard shots.contains(where: { (-0.2..<0.6).contains($0.start - h.time) || abs($0.end - h.time) < 0.2 }) else { continue }
            if let last = kept.last, h.time - last.time < 0.7 {
                if h.strength > last.strength { kept[kept.count - 1] = h }
            } else { kept.append(h) }
        }
        return kept.map(\.time)
    }
}
