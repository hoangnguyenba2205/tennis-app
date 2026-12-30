import AVFoundation
import SwiftUI
import TennisCore

private struct PlayerLayerView: UIViewRepresentable {
    final class Host: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
    }
    let player: AVPlayer
    func makeUIView(context: Context) -> Host {
        let view = Host()
        (view.layer as? AVPlayerLayer)?.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ view: Host, context: Context) { (view.layer as? AVPlayerLayer)?.player = player }
}

/// Video có thể phóng to bằng hai ngón, kèm đường bóng vẽ đè.
struct VideoPane: View {
    let model: PlayerModel
    let session: Session
    let shots: [Shot]
    /// Bên người dùng có đứng phía gần máy ở pha này không. nil: chưa biết.
    let nearIsMine: Bool?
    @State private var zoom = 1.0
    @State private var offset = CGSize.zero
    @GestureState private var pinch = 1.0
    @GestureState private var drag = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                PlayerLayerView(player: model.player)
                BallPath(shots: shots, nearIsMine: nearIsMine, time: model.time, videoSize: CGSize(width: session.videoWidth, height: session.videoHeight))
            }
            .scaleEffect(max(1, zoom * pinch))
            .offset(x: offset.width + drag.width, y: offset.height + drag.height)
            .gesture(MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }.onEnded { v in
                zoom = min(8, max(1, zoom * v.magnification))
                offset = clamp(offset, geo.size)
            })
            .simultaneousGesture(DragGesture().updating($drag) { v, s, _ in if zoom > 1 { s = v.translation } }.onEnded { v in
                guard zoom > 1 else { return }
                offset = clamp(CGSize(width: offset.width + v.translation.width, height: offset.height + v.translation.height), geo.size)
            })
            .onTapGesture(count: 2) { withAnimation { zoom = 1; offset = .zero } }
            .onTapGesture { model.toggle() }
        }
        .clipped()
        .overlay(alignment: .topLeading) { caption }
    }

    private func clamp(_ o: CGSize, _ size: CGSize) -> CGSize {
        let x = size.width * (zoom - 1) / 2, y = size.height * (zoom - 1) / 2
        return CGSize(width: min(x, max(-x, o.width)), height: min(y, max(-y, o.height)))
    }

    @ViewBuilder private var caption: some View {
        if let shot = shots.last(where: { $0.start <= model.time && model.time < $0.end + 1.5 }), !shot.summary.isEmpty {
            let team = Team(shot, nearIsMine)
            HStack(spacing: 6) {
                Circle().fill(team.onVideo).frame(width: 12, height: 12).accessibilityLabel(team.title(isKnown: nearIsMine != nil))
                Text(shot.summary)
            }
            .font(.callout.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.65), in: .rect(cornerRadius: 14)).padding(8)
        }
    }
}

extension Shot {
    /// Ví dụ: "Qua lưới 0,8 m · Sâu · ~95 km/h · Xoáy lên"
    var summary: String {
        var parts: [String] = []
        if let c = netClearance { 
            let m = "\(c.formatted(.number.precision(.fractionLength(1)).locale(AppLanguage.current.locale))) m"
            switch heightClass {
            case .low: parts.append(c < 0 ? tr("Chạm lưới", "Hit net") : tr("Sát lưới \(m)", "Just \(m) over net"))
            case .high: parts.append(tr("Bổng, qua lưới \(m)", "High, \(m) over net"))
            default: parts.append(tr("Qua lưới \(m)", "\(m) over net"))
            }
        }
        if let d = depthClass { parts.append(d.title) }
        if let v = speed { parts.append("~\(Int((v / 5).rounded()) * 5) km/h") }
        if let s = spinClass { parts.append(s.title) }
        return parts.joined(separator: " · ")
    }
}

/// Ai đánh cú này. Màu theo người, không theo phía sân, nên đổi sân thì màu vẫn giữ nguyên.
/// Khi chưa biết người dùng đứng đâu, `mine` tạm là phía gần máy và chữ cũng ghi đúng như vậy.
enum Team {
    case mine, other, unknown

    init(_ shot: Shot, _ nearIsMine: Bool?) {
        guard let near = shot.awayFromCamera else { self = .unknown; return }
        self = near == (nearIsMine ?? true) ? .mine : .other
    }

    /// Cam và xanh dương phân biệt được cả khi mù màu đỏ lục, và không gợi ý đúng hay sai.
    var onVideo: Color {
        switch self {
        case .mine: return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .other: return Color(red: 0.39, green: 0.82, blue: 1.0)
        case .unknown: return .white
        }
    }
    /// Đậm hơn, cho nền sáng.
    var onPaper: Color {
        switch self {
        case .mine: return Color(red: 0.88, green: 0.46, blue: 0.0)
        case .other: return Color(red: 0.0, green: 0.46, blue: 0.80)
        case .unknown: return .secondary
        }
    }
    func title(isKnown: Bool) -> String {
        switch self {
        case .mine: return isKnown ? tr("Bên bạn", "You") : tr("Phía gần máy", "Near side")
        case .other: return isKnown ? tr("Đối thủ", "Opponent") : tr("Phía bên kia", "Far side")
        case .unknown: return tr("Chưa rõ ai đánh", "Unknown")
        }
    }
}

/// Nói rõ số liệu đang tính của ai, và pha nào bị bỏ ra vì chưa chắc.
struct CountedNote: View {
    let counted: Session.Counted
    var body: some View {
        if !counted.isKnown {
            Text(tr("Chưa biết bạn là ai trong video, nên đang tính người ở phía gần máy. Nếu hai bên có đổi sân thì số liệu lẫn cú của đối thủ. Bấm \"Bạn ở đâu?\" dưới video để chỉ tính cú của bạn.",
                    "The app does not know which player is you, so it counts whoever is on the near side. After changing ends this mixes in your opponent. Tap \"Which is you?\" under the video."))
        } else {
            Text(tr("Chỉ tính cú của bên bạn. Lúc bạn ở phía xa máy thì chỉ có số liệu về bóng, không xem được tư thế.",
                    "Only your side is counted. When you are on the far side there is ball data but no form data."))
            if !counted.unsure.isEmpty {
                Text(tr("\(counted.unsure.count) pha chưa chắc bạn ở phía nào nên chưa tính.", "\(counted.unsure.count) rallies are left out because your side is not certain.")).bold()
            }
        }
    }
}

/// Chú thích màu ngay dưới video, kèm chỗ cho biết mình đứng phía nào.
struct TeamLegend: View {
    let side: SideFinder.Side?
    private var nearIsMine: Bool? { side?.isNear }
    let choose: (Bool) -> Void

    var body: some View {
        HStack(spacing: 14) {
            ForEach([Team.mine, .other], id: \.self) { team in
                HStack(spacing: 6) {
                    Capsule().fill(team.onPaper).frame(width: 20, height: 6)
                    Text(team.title(isKnown: nearIsMine != nil))
                }
            }
            Spacer(minLength: 0)
            Menu {
                Section(tr("Ở pha này, bạn đứng phía nào? Các pha khác app tự đoán theo người.", "Where are you in this rally? The app works out the others.")) {
                    Button { choose(true) } label: { row(tr("Phía gần máy", "Near side"), nearIsMine == true) }
                    Button { choose(false) } label: { row(tr("Phía bên kia lưới", "Far side"), nearIsMine == false) }
                }
            } label: {
                Text(side == nil ? tr("Bạn ở đâu?", "Which is you?") : side?.isSure == false ? tr("Chưa chắc, chọn", "Not sure, pick") : tr("Đổi bên", "Swap")).fontWeight(.semibold).frame(minHeight: 44).contentShape(.rect)
            }
        }
        .font(.callout).lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal)
    }

    @ViewBuilder private func row(_ title: String, _ isOn: Bool) -> some View {
        if isOn { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

extension DepthClass {
    var title: String {
        switch self {
        case .short: return tr("Ngắn", "Short")
        case .middle: return tr("Giữa sân", "Mid-court")
        case .deep: return tr("Sâu", "Deep")
        case .out: return tr("Ra ngoài", "Long")
        }
    }
}

extension SpinClass {
    var title: String {
        switch self {
        case .topspin: return tr("Xoáy lên", "Topspin")
        case .flat: return tr("Phẳng", "Flat")
        case .slice: return tr("Cắt", "Slice")
        }
    }
}

struct BallPath: View {
    let shots: [Shot]
    let nearIsMine: Bool?
    let time: Double
    let videoSize: CGSize

    var body: some View {
        Canvas { context, size in
            let fit = AVMakeRect(aspectRatio: videoSize, insideRect: CGRect(origin: .zero, size: size))
            let scale = fit.width / videoSize.width
            func place(_ p: Point2) -> CGPoint { CGPoint(x: fit.minX + p.x * scale, y: fit.minY + p.y * scale) }
            for shot in shots where shot.start <= time && time < shot.end + 1.5 {
                let seen = shot.points.filter { $0.time <= time }
                guard let first = seen.first, let last = seen.last else { continue }
                var path = Path()
                path.move(to: place(first.position))
                for p in seen.dropFirst() { path.addLine(to: place(p.position)) }
                // Viền tối để nét vẽ nổi trên cả sân xanh lẫn sân đỏ.
                context.stroke(path, with: .color(.black.opacity(0.5)), style: StrokeStyle(lineWidth: 5.5, lineCap: .round, lineJoin: .round))
                context.stroke(path, with: .color(Team(shot, nearIsMine).onVideo), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                let c = place(last.position)
                context.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.white))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Dải thời gian quanh pha đang xem. Kéo hai mép để chỉnh chỗ cắt, video nhảy theo ngay để nhìn.
struct TrimBar: View {
    let model: PlayerModel
    let rally: Rally
    let limits: ClosedRange<Double>
    let save: (Rally) -> Void
    @State private var draft: Rally?

    private static let handle = 22.0
    /// Phần thừa hiện hai bên để có chỗ kéo ra.
    private var shown: ClosedRange<Double> { max(0, rally.start - 4)...(rally.end + 4) }

    var body: some View {
        let now = draft ?? rally
        VStack(spacing: 2) {
            GeometryReader { geo in
                let width = geo.size.width, span = shown.upperBound - shown.lowerBound
                let at = { (t: Double) -> Double in min(width, max(0, (t - shown.lowerBound) / span * width)) }
                let a = max(Self.handle, at(now.start)), b = min(width - Self.handle, at(now.end))
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6).fill(Color(.systemGray5))
                    Rectangle().fill(.tint.opacity(0.25)).frame(width: max(0, b - a)).offset(x: a)
                    ForEach(rally.hits, id: \.self) { hit in
                        Rectangle().fill(.secondary).frame(width: 2, height: 16).offset(x: at(hit) - 1, y: 14)
                    }
                    Rectangle().fill(.primary).frame(width: 2).offset(x: at(model.time) - 1)
                    grip("chevron.compact.left", x: a - Self.handle) { x in
                        now.trimmed(start: shown.lowerBound + (x + Self.handle) / width * span, end: now.end, within: limits)
                    } seek: { $0.start }
                        .accessibilityLabel(tr("Mép đầu pha", "Rally start"))
                    grip("chevron.compact.right", x: b) { x in
                        now.trimmed(start: now.start, end: shown.lowerBound + x / width * span, within: limits)
                    } seek: { $0.end }
                        .accessibilityLabel(tr("Mép cuối pha", "Rally end"))
                }
                .coordinateSpace(.named("trim"))
            }
            .frame(height: 44)
            Text(draft == nil ? tr("Kéo hai mép để chỉnh chỗ cắt", "Drag the edges to adjust the cut")
                 : "\(now.start.clock) - \(now.end.clock), " + tr("dài", "lasts") + " \(now.duration.formatted(.number.precision(.fractionLength(1)).locale(AppLanguage.current.locale))) s")
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal)
    }

    private func grip(_ icon: String, x: Double, change: @escaping (Double) -> Rally, seek: @escaping (Rally) -> Double) -> some View {
        RoundedRectangle(cornerRadius: 6).fill(.tint)
            .overlay { Image(systemName: icon).foregroundStyle(.white).bold() }
            .frame(width: Self.handle, height: 44)
            .padding(.horizontal, 11).contentShape(.rect)   // vùng chạm 44 điểm
            .offset(x: x - 11)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("trim"))
                .onChanged { v in
                    if draft == nil { model.pause() }
                    let new = change(v.location.x - Self.handle / 2)
                    draft = new
                    model.scrub(to: seek(new))
                }
                .onEnded { _ in
                    // Giữ tiếng bóng gốc để tính lại từ đầu, vì lúc kéo qua kéo lại có thể đã bỏ bớt.
                    if let d = draft { save(rally.trimmed(start: d.start, end: d.end, within: limits)) }
                    draft = nil
                })
    }
}

struct PlayerControls: View {
    @Bindable var model: PlayerModel
    let count: Int
    @Binding var editsCut: Bool

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                control(tr("Pha trước", "Previous"), "backward.end.fill") { model.previous() }
                control(tr("Lùi hình", "Back"), "backward.frame.fill") { model.step(-1) }.buttonRepeatBehavior(.enabled)
                control(model.isPlaying ? tr("Dừng", "Pause") : tr("Phát", "Play"), model.isPlaying ? "pause.fill" : "play.fill") { model.toggle() }
                control(tr("Tới hình", "Forward"), "forward.frame.fill") { model.step(1) }.buttonRepeatBehavior(.enabled)
                control(tr("Pha sau", "Next"), "forward.end.fill") { model.next() }
            }.font(.title2)
            HStack(spacing: 8) {
                Text(model.currentIndex.map { tr("Pha \($0 + 1)/\(count)", "Rally \($0 + 1)/\(count)") } ?? model.time.clock).font(.callout.monospacedDigit())
                Spacer()
                Toggle(tr("Chỉnh mép", "Edit cut"), isOn: $editsCut).toggleStyle(.button).font(.callout).disabled(count == 0)
                Toggle(tr("Bỏ lúc nghỉ", "Skip breaks"), isOn: $model.skipsDeadTime).toggleStyle(.button).font(.callout)
                Picker("Tốc độ", selection: $model.speed) {
                    ForEach([Float(0.1), 0.25, 0.5, 1, 1.5], id: \.self) { Text("\($0.formatted())x").tag($0) }
                }.font(.callout)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.85)
        .padding(.horizontal).padding(.vertical, 2)
    }

    private func control(_ label: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                Text(label).font(.callout).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 52).contentShape(.rect)
        }
    }
}
