import Foundation

/// Lệch giờ giữa hai máy, đo bằng cách hỏi giờ qua lại. Lượt hỏi nào đi về nhanh nhất thì đáng tin nhất.
public struct ClockSync: Sendable {
    private var samples: [(offset: Double, trip: Double, at: Double)] = []
    public init() {}

    /// `sent`, `received`: giờ máy này lúc hỏi và lúc nhận trả lời. `remote`: giờ máy kia lúc trả lời.
    public mutating func add(sent: Double, remote: Double, received: Double) {
        guard received >= sent, received - sent < 2 else { return }
        samples.append((remote - (sent + received) / 2, received - sent, received))
        // Đồng hồ hai máy trôi nhau vài phần triệu, nên chỉ dùng các lượt trong 2 phút gần đây.
        samples.removeAll { $0.at < received - 120 }
    }

    private var best: (offset: Double, trip: Double, at: Double)? { samples.min { $0.trip < $1.trip } }
    /// Giờ máy kia trừ giờ máy này.
    public var offset: Double? { samples.count >= 3 ? best?.offset : nil }
    /// Sai số tối đa của `offset`, giây.
    public var error: Double? { samples.count >= 3 ? best.map { $0.trip / 2 } : nil }
}
