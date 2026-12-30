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

/// Cấp một: nhóm cú. Máy tự nhận ở cấp này.
public enum StrokeKind: String, Codable, CaseIterable, Sendable {
    case forehand, backhand, volley, serve, special
    public var title: String {
        switch self {
        case .forehand: return tr("Thuận tay", "Forehand")
        case .backhand: return tr("Trái tay", "Backhand")
        case .volley: return tr("Vô lê", "Volley")
        case .serve: return tr("Giao bóng", "Serve")
        case .special: return tr("Cú đặc biệt", "Special")
        }
    }
    public var details: [StrokeDetail] {
        switch self {
        case .forehand, .backhand: return [.topspin, .flat, .slice]
        case .volley: return [.forehandVolley, .backhandVolley]
        case .serve: return [.flat, .slice, .kick]
        case .special: return [.serveReturn, .lob, .smash, .dropShot]
        }
    }
}

/// Cấp hai. Bản này phần lớn do người dùng chọn tay.
public enum StrokeDetail: String, Codable, CaseIterable, Sendable {
    case topspin, flat, slice, kick, forehandVolley, backhandVolley, serveReturn, lob, smash, dropShot
    public var title: String {
        switch self {
        case .topspin: return "Topspin"
        case .flat: return "Flat"
        case .slice: return "Slice"
        case .kick: return "Kick"
        case .forehandVolley: return tr("Vô lê thuận", "Forehand volley")
        case .backhandVolley: return tr("Vô lê trái", "Backhand volley")
        case .serveReturn: return tr("Trả giao bóng", "Return")
        case .lob: return "Lob"
        case .smash: return "Smash"
        case .dropShot: return tr("Bỏ nhỏ", "Drop shot")
        }
    }
}

public enum SwingIssue: String, Codable, CaseIterable, Sendable {
    case straightKnees, crampedElbow, lowContact, highContact, shortFollowThrough, serveNotExtended

    public var title: String {
        switch self {
        case .straightKnees: return tr("Gối còn thẳng khi đánh", "Knees too straight")
        case .crampedElbow: return tr("Tay co, bóng sát người", "Arm cramped, ball too close")
        case .lowContact: return tr("Điểm chạm bóng thấp", "Low contact point")
        case .highContact: return tr("Điểm chạm bóng cao hơn vai", "Contact above the shoulder")
        case .shortFollowThrough: return tr("Vung theo ngắn", "Short follow-through")
        case .serveNotExtended: return tr("Cú trên đầu chưa vươn hết tay", "Overhead not fully extended")
        }
    }

    public var advice: String {
        switch self {
        case .straightKnees: return tr("Hạ thấp người trước khi bóng nảy, đẩy từ chân lên khi vung vợt.", "Bend before the ball bounces, then push up from the legs as you swing.")
        case .crampedElbow: return tr("Giữ khoảng cách với bóng bằng bước nhỏ, đánh khi bóng ở trước người.", "Use small steps to keep your distance and hit the ball in front of you.")
        case .lowContact: return tr("Vào bóng sớm hơn, đừng đợi bóng rơi xuống dưới hông.", "Move in earlier. Do not let the ball drop below your hip.")
        case .highContact: return tr("Lùi lại sớm hoặc đánh lúc bóng đang lên, để bóng ở khoảng hông tới ngực.", "Back up early or hit on the rise so contact is between hip and chest.")
        case .shortFollowThrough: return tr("Sau khi chạm bóng, vung tiếp cho tới khi tay cầm vợt lên ngang vai.", "After contact, keep swinging until your hitting hand reaches shoulder height.")
        case .serveNotExtended: return tr("Tung bóng cao hơn một chút và chạm bóng ở điểm cao nhất với tới.", "Toss a little higher and hit at your highest reach.")
        }
    }
}

public struct Swing: Codable, Hashable, Sendable {
    public var time: Double
    public var kind: StrokeKind
    public var detail: StrokeDetail?
    /// Người dùng đã sửa hoặc xác nhận.
    public var isEdited: Bool?
    public var isOverhead: Bool { kind == .serve || detail == .smash }
    public var title: String { detail.map { kind == .special || kind == .volley ? $0.title : "\(kind.title) \($0.title.lowercased())" } ?? kind.title }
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

    public mutating func set(_ kind: StrokeKind, _ detail: StrokeDetail?) {
        self.kind = kind
        self.detail = detail
        isEdited = true
    }
}

extension Swing {
    /// Bản 0.1 lưu "smash" ở cấp một.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode(String.self, forKey: .kind)
        let old = raw == "smash"
        self.init(time: try c.decode(Double.self, forKey: .time),
                  kind: old ? .special : StrokeKind(rawValue: raw) ?? .special,
                  detail: old ? .smash : try c.decodeIfPresent(StrokeDetail.self, forKey: .detail),
                  isEdited: try c.decodeIfPresent(Bool.self, forKey: .isEdited),
                  wristSpeed: try c.decodeIfPresent(Double.self, forKey: .wristSpeed) ?? 0,
                  shirt: try c.decodeIfPresent([Double].self, forKey: .shirt),
                  player: try c.decodeIfPresent(UUID.self, forKey: .player),
                  kneeAngle: try c.decodeIfPresent(Double.self, forKey: .kneeAngle),
                  elbowAngle: try c.decodeIfPresent(Double.self, forKey: .elbowAngle),
                  contactHeight: try c.decode(Double.self, forKey: .contactHeight),
                  issues: try c.decode([SwingIssue].self, forKey: .issues))
    }
}

extension Swing {
    /// Cú thêm bằng tay.
    public static func manual(time: Double, kind: StrokeKind, detail: StrokeDetail?) -> Swing {
        Swing(time: time, kind: kind, detail: detail, isEdited: true, contactHeight: 0.5, issues: [])
    }
}

/// Phân tích tư thế người đứng gần máy quay.
/// Loại cú: chỉnh trên 3 buổi thật có nhãn (150 cú), thử lại trên 2 buổi khác đúng 85 trên 87 cú.
/// Ngưỡng báo lỗi tư thế vẫn là giả định ban đầu, chưa có HLV xác nhận.
public struct SwingAnalyzer: Sendable {
    public var rightHanded: Bool
    public var maxKneeAngle = 162.0
    public var minElbowAngle = 95.0
    public var minServeElbowAngle = 145.0
    /// Tốc độ cổ tay tối thiểu, tính bằng chiều dài thân người mỗi giây.
    public var minWristSpeed = 5.0
    public init(rightHanded: Bool) { self.rightHanded = rightHanded }

    /// Đoán lúc chạm bóng khi không có tiếng: chỗ cổ tay vung nhanh nhất, cách nhau ít nhất 1 giây.
    public func swingTimes(frames: [PoseFrame]) -> [Double] {
        let wrist: BodyJoint = rightHanded ? .rightWrist : .leftWrist
        var speeds: [(time: Double, value: Double)] = []
        for i in frames.indices.dropFirst(2) {
            let a = frames[i - 2], b = frames[i]
            guard let p = a.joints[wrist], let q = b.joints[wrist], let body = torso(b), b.time > a.time, b.time - a.time < 0.2 else { continue }
            speeds.append(((a.time + b.time) / 2, p.distance(to: q) / body.length / (b.time - a.time)))
        }
        var picked: [Double] = []
        // Cao hơn ngưỡng dùng khi có tiếng, vì không có gì khác để xác nhận.
        for s in speeds.sorted(by: { $0.value > $1.value }) where s.value >= minWristSpeed * 1.4 && picked.allSatisfy({ abs($0 - s.time) >= 1 }) {
            picked.append(s.time)
        }
        return picked.sorted()
    }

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
            let motion = motion(frames, around: hit)
            // Nhiễu làm cổ tay nhảy chỗ cũng cho tốc độ lớn, nhưng tay không thật sự đi được quãng nào.
            guard motion.reach > 0.9 || motion.top > 1.5 else { continue }
            let overhead = motion.isOverhead
            let knees = frames.filter { $0.time >= hit - 0.5 && $0.time <= hit }.compactMap(kneeAngle)
            var arm: Double?
            if let s = contact.joints[shoulder], let e = contact.joints[elbow] { arm = angle(s, e, hand) }

            var issues: [SwingIssue] = []
            if overhead {
                if let arm, arm < minServeElbowAngle { issues.append(.serveNotExtended) }
            } else {
                // Quanh lúc chạm bóng tay đi lên rất nhanh (nửa thân người trong 0,1 giây), nên chỉ báo khi cả quãng ngay đó đều thấp hoặc đều cao.
                if motion.highest < -0.15 { issues.append(.lowContact) }
                if motion.lowest > 1.05 { issues.append(.highContact) }
                // Trái tay hai tay vốn gập khuỷu, không phải lỗi.
                if motion.isForehand, let arm, arm < minElbowAngle { issues.append(.crampedElbow) }
                let after = frames.filter { $0.time > hit + 0.1 && $0.time <= hit + 0.7 }
                let heights = after.compactMap { f -> Double? in
                    guard let b = torso(f), let w = f.joints[wrist] else { return nil }
                    return (b.hipY - w.y) / b.length
                }
                if heights.count >= 3, let top = heights.max(), top < 0.75 { issues.append(.shortFollowThrough) }
            }
            if knees.count >= 3, let k = knees.min(), k > maxKneeAngle { issues.append(.straightKnees) }
            let kind: StrokeKind
            var detail: StrokeDetail?
            let spot = feet(contact).flatMap { camera?.ground($0) }
            if overhead {
                // Giao bóng đứng sau vạch cuối sân; vào trong sân mà đánh trên đầu là smash.
                kind = spot.map { $0.y < 2.5 } ?? (hit == hits.first) ? .serve : .special
                if kind == .special { detail = .smash }
            } else if let spot, spot.y < Court.netY, spot.y > Court.netY - 5 {
                kind = .volley
                detail = motion.isForehand ? .forehandVolley : .backhandVolley
            } else {
                kind = motion.isForehand ? .forehand : .backhand
            }
            // Vô lê vốn vung ngắn, không tính là lỗi.
            if kind == .volley { issues.removeAll { $0 == .shortFollowThrough || $0 == .highContact } }
            swings.append(Swing(time: hit, kind: kind, detail: detail, wristSpeed: speed, shirt: contact.shirt, kneeAngle: knees.min(), elbowAngle: arm,
                                contactHeight: height, issues: issues))
        }
        return swings
    }

    /// Đường đi của tay cầm vợt quanh lúc chạm bóng, tính bằng chiều dài thân người, gốc ở hông, chiều dương là phía tay thuận.
    private struct Motion {
        var isOverhead: Bool, isForehand: Bool
        /// Quãng tay đi ngang và chỗ cao nhất quanh lúc chạm bóng.
        var reach: Double, top: Double
        /// Chỗ thấp nhất và cao nhất của tay ngay lúc chạm bóng (0,08 giây trước tới 0,04 giây sau).
        var lowest: Double, highest: Double
    }

    /// Thuận tay thì tay đi từ phía tay thuận sang phía kia, trái tay thì ngược lại; giao bóng thì tay tung bóng giơ cao
    /// và vợt đã ở trên cao từ trước. Xem cả đường đi nên lệch vài khung lúc chạm bóng vẫn đúng.
    private func motion(_ frames: [PoseFrame], around hit: Double) -> Motion {
        let wrist: BodyJoint = rightHanded ? .rightWrist : .leftWrist, tossing: BodyJoint = rightHanded ? .leftWrist : .rightWrist
        var path: [(t: Double, side: Double, height: Double)] = [], toss = -Double.infinity
        for f in frames where f.time > hit - 0.65 && f.time < hit + 0.4 {
            guard let body = torso(f) else { continue }
            if let w = f.joints[wrist] {
                path.append((f.time - hit, (w.x - body.centreX) / body.length * (rightHanded ? 1 : -1), (body.hipY - w.y) / body.length))
            }
            if f.time < hit - 0.12, let w = f.joints[tossing] { toss = max(toss, (body.hipY - w.y) / body.length) }
        }
        func median(_ span: ClosedRange<Double>, _ value: ((t: Double, side: Double, height: Double)) -> Double) -> Double? {
            let v = path.filter { span.contains($0.t) }.map(value).sorted()
            return v.isEmpty ? nil : (v[(v.count - 1) / 2] + v[v.count / 2]) / 2
        }
        let before = median(-0.45...(-0.15)) { $0.side }, during = median(-0.1...0.05) { $0.side } ?? 0
        let after = median(0.08...0.35) { $0.side }, raised = median(-0.45...(-0.15)) { $0.height } ?? 0.4
        let top = path.filter { $0.t >= -0.12 && $0.t <= 0.06 }.map(\.height).max() ?? 1
        let sides = path.filter { abs($0.t) < 0.35 }.map(\.side)
        let around = path.filter { $0.t >= -0.08 && $0.t <= 0.04 }.map(\.height)
        let serve: Double = 1.72 * raised + 2.2 * top - 0.72 * abs(before ?? 0.3)
        let throwing: Double = 2.59 * (toss.isFinite ? toss : 1) - 0.38 * ((before ?? 0.3) - (after ?? 0)) - 9.37
        let forehand: Double = 2.68 * (before ?? 0) + 1.04 * during - 1.68 * (after ?? during) + 0.56
        return Motion(isOverhead: serve + throwing > 0, isForehand: forehand > 0, reach: (sides.max() ?? 0) - (sides.min() ?? 0), top: top,
                      lowest: around.min() ?? 0.5, highest: around.max() ?? 0.5)
    }

    /// Lúc có người ở gần chạm bóng: bỏ các tiếng mà ngay sau đó bóng bay về phía máy quay (cú của đối thủ),
    /// thêm các cú thấy bóng bay đi mà không nghe được tiếng.
    public static func contacts(hits: [Double], shots: [Shot]) -> [Double] {
        let known = shots.filter { $0.awayFromCamera != nil && ($0.trust ?? 1) > 0 }
        var times = hits.filter { hit in
            let next = known.filter { $0.start > hit - 0.2 && $0.start < hit + 0.4 }.min { $0.start < $1.start }
            return next?.awayFromCamera != false
        }
        for s in known where s.awayFromCamera == true && s.speed != nil && !times.contains(where: { abs($0 - s.start) < 0.45 }) { times.append(s.start - 0.03) }
        return times.sorted()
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
        add("short", tr("Bóng rơi ngắn", "Ball landing short"), tr("Nhắm cao hơn lưới khoảng 1 m và vung hết đà để bóng vào sâu.", "Aim about 1 m above the net and finish the swing to hit deeper."),
            deep.filter { $0.depthClass == .short }.map(\.start), of: deep.count)
        add("out", tr("Bóng ra ngoài cuối sân", "Ball going long"), tr("Thêm xoáy lên hoặc giảm lực, giữ cùng quỹ đạo.", "Add topspin or take some pace off, keeping the same path."),
            deep.filter { $0.depthClass == .out }.map(\.start), of: deep.count)
        let net = mine.filter { $0.heightClass != nil }
        add("low", tr("Bóng đi sát lưới", "Ball too close to the net"), tr("Mở mặt vợt thêm một chút và đánh từ dưới lên.", "Open the racket face a little and swing low to high."),
            net.filter { $0.heightClass == .low }.map(\.start), of: net.count)
        return result.sorted { Double($0.count) / Double($0.total) > Double($1.count) / Double($1.total) }
    }
}
