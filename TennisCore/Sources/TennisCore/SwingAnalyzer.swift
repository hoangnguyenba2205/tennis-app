import Foundation

public enum BodyJoint: String, Codable, CaseIterable, Sendable {
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle
}

public struct PoseFrame: Sendable {
    public var time: Double
    /// Pixel, gốc trên trái. Khớp không chắc chắn thì không có mặt.
    public var joints: [BodyJoint: Point2]
    /// Màu áo trung bình (đỏ, lục, lam từ 0 tới 1), dùng để nhận ra người chơi.
    public var shirt: [Double]?
    public init(time: Double, joints: [BodyJoint: Point2], shirt: [Double]? = nil) {
        self.time = time
        self.joints = joints
        self.shirt = shirt
    }
}

public enum StrokeKind: String, Codable, CaseIterable, Sendable {
    case serve, forehand, backhand, volley, smash
    public var title: String {
        switch self {
        case .serve: return "Giao bóng"
        case .forehand: return "Thuận tay"
        case .backhand: return "Trái tay"
        case .volley: return "Vô lê"
        case .smash: return "Đập bóng"
        }
    }
}

public enum SwingIssue: String, Codable, CaseIterable, Sendable {
    case straightKnees, crampedElbow, lowContact, highContact, shortFollowThrough, serveNotExtended

    public var title: String {
        switch self {
        case .straightKnees: return "Gối còn thẳng khi đánh"
        case .crampedElbow: return "Tay co, bóng sát người"
        case .lowContact: return "Điểm chạm bóng thấp"
        case .highContact: return "Điểm chạm bóng cao hơn vai"
        case .shortFollowThrough: return "Vung theo ngắn"
        case .serveNotExtended: return "Cú trên đầu chưa vươn hết tay"
        }
    }

    public var advice: String {
        switch self {
        case .straightKnees: return "Hạ thấp người trước khi bóng nảy, đẩy từ chân lên khi vung vợt."
        case .crampedElbow: return "Giữ khoảng cách với bóng bằng bước nhỏ, đánh khi bóng ở trước người."
        case .lowContact: return "Vào bóng sớm hơn, đừng đợi bóng rơi xuống dưới hông."
        case .highContact: return "Lùi lại sớm hoặc đánh lúc bóng đang lên, để bóng ở khoảng hông tới ngực."
        case .shortFollowThrough: return "Sau khi chạm bóng, vung tiếp cho tới khi tay cầm vợt lên ngang vai."
        case .serveNotExtended: return "Tung bóng cao hơn một chút và chạm bóng ở điểm cao nhất với tới."
        }
    }
}

public struct Swing: Codable, Hashable, Sendable {
    public var time: Double
    public var kind: StrokeKind
    public var isOverhead: Bool { kind == .serve || kind == .smash }
    /// Chiều dài thân người mỗi giây.
    public var wristSpeed: Double = 0
    public var shirt: [Double]?
    public var player: UUID?
    /// Góc gối nhỏ nhất ngay trước khi chạm bóng, độ.
    public var kneeAngle: Double?
    public var elbowAngle: Double?
    /// 0 = ngang hông, 1 = ngang vai.
    public var contactHeight: Double
    public var issues: [SwingIssue]
}

/// Phân tích tư thế người đứng gần máy quay theo luật cố định.
/// Các ngưỡng là giả định ban đầu, cần chỉnh theo video thật và ý kiến HLV.
public struct SwingAnalyzer: Sendable {
    public var rightHanded: Bool
    public var maxKneeAngle = 162.0
    public var minElbowAngle = 95.0
    public var minServeElbowAngle = 145.0
    /// Tốc độ cổ tay tối thiểu, tính bằng chiều dài thân người mỗi giây.
    public var minWristSpeed = 5.0
    public init(rightHanded: Bool) { self.rightHanded = rightHanded }

    /// `camera` để biết người chơi đứng gần lưới hay không (nhận ra vô lê).
    public func analyze(frames: [PoseFrame], hits: [Double], camera: CameraModel? = nil) -> [Swing] {
        let wrist: BodyJoint = rightHanded ? .rightWrist : .leftWrist
        let elbow: BodyJoint = rightHanded ? .rightElbow : .leftElbow
        let shoulder: BodyJoint = rightHanded ? .rightShoulder : .leftShoulder
        var swings: [Swing] = []

        for hit in hits {
            let near = frames.filter { abs($0.time - hit) <= 0.2 && $0.joints[wrist] != nil }
            guard near.count >= 3 else { continue }
            // Cổ tay phải vung nhanh quanh tiếng đánh; nếu không thì là cú của đối thủ hoặc bóng nảy.
            var speed = 0.0
            for (a, b) in zip(near, near.dropFirst()) where b.time > a.time {
                guard let p = a.joints[wrist], let q = b.joints[wrist], let torso = torso(b) else { continue }
                speed = max(speed, p.distance(to: q) / torso.length / (b.time - a.time))
            }
            guard speed >= minWristSpeed,
                  let contact = near.min(by: { abs($0.time - hit) < abs($1.time - hit) }),
                  let body = torso(contact), let hand = contact.joints[wrist] else { continue }

            let height = (body.hipY - hand.y) / body.length
            let overhead = height > 1.35
            let knees = frames.filter { $0.time >= hit - 0.5 && $0.time <= hit }.compactMap(kneeAngle)
            var arm: Double?
            if let s = contact.joints[shoulder], let e = contact.joints[elbow] { arm = angle(s, e, hand) }

            var issues: [SwingIssue] = []
            if overhead {
                if let arm, arm < minServeElbowAngle { issues.append(.serveNotExtended) }
            } else {
                if height < -0.15 { issues.append(.lowContact) }
                if height > 1.05 { issues.append(.highContact) }
                if let arm, arm < minElbowAngle { issues.append(.crampedElbow) }
                let after = frames.filter { $0.time > hit + 0.1 && $0.time <= hit + 0.7 }
                let heights = after.compactMap { f -> Double? in
                    guard let b = torso(f), let w = f.joints[wrist] else { return nil }
                    return (b.hipY - w.y) / b.length
                }
                if heights.count >= 3, let top = heights.max(), top < 0.75 { issues.append(.shortFollowThrough) }
            }
            if knees.count >= 3, let k = knees.min(), k > maxKneeAngle { issues.append(.straightKnees) }
            // Máy quay ở phía sau nên bên phải ảnh cũng là bên phải người chơi.
            let onRight = hand.x > body.centreX
            let kind: StrokeKind
            if overhead {
                kind = hit == hits.first ? .serve : .smash
            } else if let camera, let feet = feet(contact), let spot = camera.ground(feet),
                      spot.y < Court.netY, spot.y > Court.netY - 5 {
                kind = .volley
            } else {
                kind = onRight == rightHanded ? .forehand : .backhand
            }
            // Vô lê vốn vung ngắn, không tính là lỗi.
            if kind == .volley { issues.removeAll { $0 == .shortFollowThrough || $0 == .highContact } }
            swings.append(Swing(time: hit, kind: kind, wristSpeed: speed, shirt: contact.shirt, kneeAngle: knees.min(), elbowAngle: arm,
                                contactHeight: height, issues: issues))
        }
        return swings
    }

    private func torso(_ f: PoseFrame) -> (hipY: Double, length: Double, centreX: Double)? {
        let shoulders = [f.joints[.leftShoulder], f.joints[.rightShoulder]].compactMap { $0?.y }
        let hips = [f.joints[.leftHip], f.joints[.rightHip]].compactMap { $0?.y }
        guard !shoulders.isEmpty, !hips.isEmpty else { return nil }
        let s = shoulders.reduce(0, +) / Double(shoulders.count), h = hips.reduce(0, +) / Double(hips.count)
        let xs = [f.joints[.leftHip], f.joints[.rightHip]].compactMap { $0?.x }
        return h - s > 5 ? (h, h - s, xs.reduce(0, +) / Double(xs.count)) : nil
    }

    private func feet(_ f: PoseFrame) -> Point2? {
        let a = [f.joints[.leftAnkle], f.joints[.rightAnkle]].compactMap { $0 }
        guard !a.isEmpty else { return nil }
        return Point2(a.map(\.x).reduce(0, +) / Double(a.count), a.map(\.y).reduce(0, +) / Double(a.count))
    }

    private func kneeAngle(_ f: PoseFrame) -> Double? {
        let sides: [(BodyJoint, BodyJoint, BodyJoint)] = [(.leftHip, .leftKnee, .leftAnkle), (.rightHip, .rightKnee, .rightAnkle)]
        return sides.compactMap { h, k, a -> Double? in
            guard let h = f.joints[h], let k = f.joints[k], let a = f.joints[a] else { return nil }
            return angle(h, k, a)
        }.min()
    }

    private func angle(_ a: Point2, _ b: Point2, _ c: Point2) -> Double {
        let x1 = a.x - b.x, y1 = a.y - b.y, x2 = c.x - b.x, y2 = c.y - b.y
        return abs(atan2(x1 * y2 - y1 * x2, x1 * x2 + y1 * y2)) * 180 / .pi
    }
}

/// Một nhận xét gộp, kèm các mốc thời gian để xem lại.
public struct Finding: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var advice: String
    public var count: Int
    public var total: Int
    public var times: [Double]
}

public enum Report {
    /// Chỉ nêu lỗi lặp lại: từ 3 lần và từ 30% số cú trở lên.
    public static func findings(swings: [Swing], shots: [Shot]) -> [Finding] {
        var result: [Finding] = []
        func add(_ id: String, _ title: String, _ advice: String, _ times: [Double], of total: Int) {
            guard times.count >= 3, Double(times.count) >= 0.3 * Double(total) else { return }
            result.append(Finding(id: id, title: title, advice: advice, count: times.count, total: total, times: times))
        }
        for issue in SwingIssue.allCases {
            let relevant = swings.filter {
                switch issue {
                case .serveNotExtended: return $0.isOverhead
                case .straightKnees: return true
                default: return !$0.isOverhead
                }
            }
            add(issue.rawValue, issue.title, issue.advice,
                relevant.filter { $0.issues.contains(issue) }.map(\.time), of: relevant.count)
        }
        // Chỉ xét bóng của người đứng gần máy quay.
        let mine = shots.filter { $0.awayFromCamera == true }
        let deep = mine.filter { $0.depthClass != nil }
        add("short", "Bóng rơi ngắn", "Nhắm cao hơn lưới khoảng 1 m và vung hết đà để bóng vào sâu.",
            deep.filter { $0.depthClass == .short }.map(\.start), of: deep.count)
        add("out", "Bóng ra ngoài cuối sân", "Thêm xoáy lên hoặc giảm lực, giữ cùng quỹ đạo.",
            deep.filter { $0.depthClass == .out }.map(\.start), of: deep.count)
        let net = mine.filter { $0.heightClass != nil }
        add("low", "Bóng đi sát lưới", "Mở mặt vợt thêm một chút và đánh từ dưới lên.",
            net.filter { $0.heightClass == .low }.map(\.start), of: net.count)
        return result.sorted { Double($0.count) / Double($0.total) > Double($1.count) / Double($1.total) }
    }
}
