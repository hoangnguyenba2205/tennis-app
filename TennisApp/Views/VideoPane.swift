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
    @State private var zoom = 1.0
    @State private var offset = CGSize.zero
    @GestureState private var pinch = 1.0
    @GestureState private var drag = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                PlayerLayerView(player: model.player)
                BallPath(shots: shots, time: model.time, videoSize: CGSize(width: session.videoWidth, height: session.videoHeight))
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
            Text(shot.summary).font(.caption.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.65), in: .capsule).padding(8)
        }
    }
}

extension Shot {
    /// Ví dụ: "Qua lưới 0,8 m · Sâu · ~95 km/h · Xoáy lên"
    var summary: String {
        var parts: [String] = []
        if let c = netClearance { parts.append(c < 0 ? "Chạm lưới" : "Qua lưới \(c.formatted(.number.precision(.fractionLength(1)))) m") }
        if let d = depthClass { parts.append(d.title) }
        if let v = speed { parts.append("~\(Int((v / 5).rounded()) * 5) km/h") }
        if let s = spinClass { parts.append(s.title) }
        return parts.joined(separator: " · ")
    }

    var color: Color {
        switch heightClass {
        case .low: return .red
        case .good: return .green
        case .high: return .cyan
        case nil: return .yellow
        }
    }
}

extension DepthClass {
    var title: String {
        switch self {
        case .short: return "Ngắn"
        case .middle: return "Giữa sân"
        case .deep: return "Sâu"
        case .out: return "Ra ngoài"
        }
    }
}

extension SpinClass {
    var title: String {
        switch self {
        case .topspin: return "Xoáy lên"
        case .flat: return "Phẳng"
        case .slice: return "Cắt"
        }
    }
}

struct BallPath: View {
    let shots: [Shot]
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
                context.stroke(path, with: .color(shot.color), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                let c = place(last.position)
                context.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.white))
            }
        }
        .allowsHitTesting(false)
    }
}

struct PlayerControls: View {
    @Bindable var model: PlayerModel
    let count: Int

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                control("Pha trước", "backward.end.fill") { model.previous() }
                control("Lùi một khung hình", "backward.frame.fill") { model.step(-1) }.buttonRepeatBehavior(.enabled)
                control(model.isPlaying ? "Dừng" : "Phát", model.isPlaying ? "pause.fill" : "play.fill") { model.toggle() }
                control("Tới một khung hình", "forward.frame.fill") { model.step(1) }.buttonRepeatBehavior(.enabled)
                control("Pha sau", "forward.end.fill") { model.next() }
            }.font(.title2)
            HStack {
                Text(model.currentIndex.map { "Pha \($0 + 1)/\(count)" } ?? model.time.clock).font(.caption.monospacedDigit())
                Spacer()
                Toggle("Bỏ qua lúc nghỉ", isOn: $model.skipsDeadTime).toggleStyle(.button).font(.caption)
                Picker("Tốc độ", selection: $model.speed) {
                    ForEach([Float(0.1), 0.25, 0.5, 1, 1.5], id: \.self) { Text("\($0.formatted())x").tag($0) }
                }.font(.caption)
            }
        }
        .padding(.horizontal).padding(.vertical, 6)
    }

    private func control(_ label: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect) }
            .accessibilityLabel(label)
    }
}
