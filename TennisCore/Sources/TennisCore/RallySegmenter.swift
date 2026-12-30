import Foundation

public struct Rally: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var hits: [Double]
    public var isFavorite: Bool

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

/// Cắt pha bằng hình, dùng khi video không có tiếng bóng (bị lồng nhạc, tắt micro). Kém chắc chắn hơn nghe tiếng.
public enum VisualSegmenter {
    /// Bóng bay lên nền sáng hoặc sát người hay mất dấu vài giây, nên cho phép hở lâu hơn so với tiếng.
    static let maxGap = 5.5

    public static func segment(arcs: [[TrackPoint]], duration: Double) -> [Rally] {
        let spans = arcs.compactMap { a in a.first.flatMap { f in a.last.map { (f.time, $0.time) } } }.sorted { $0.0 < $1.0 }
        var groups: [(start: Double, end: Double, count: Int)] = []
        for s in spans {
            if let last = groups.last, s.0 - last.end <= maxGap {
                groups[groups.count - 1].end = max(last.end, s.1)
                groups[groups.count - 1].count += 1
            } else { groups.append((s.0, s.1, 1)) }
        }
        // Một hai đoạn bay lẻ thường là nhặt bóng hoặc nhồi bóng.
        return groups.filter { $0.count >= 3 }.map { Rally(start: max(0, $0.start - 1.5), end: min(duration, $0.end + 1.5)) }
    }
}
