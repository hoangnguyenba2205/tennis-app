import AVFoundation
import SwiftUI
import TennisCore

/// Kéo 4 điểm vào góc sân để app quy đổi từ hình ra mét.
struct CalibrationView: View {
    @Environment(Store.self) private var store
    @Environment(WorkQueue.self) private var work
    @Environment(\.dismiss) private var dismiss
    let session: Session
    let time: Double
    @State private var image: UIImage?
    @State private var preset = CalibrationPreset.singles
    @State private var points: [Point2] = []
    @State private var active: Int?
    @State private var error: String?

    private static let labels = ["Gần trái", "Gần phải", "Xa phải", "Xa trái"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Bốn góc", selection: $preset) {
                    Text("Sân đơn").tag(CalibrationPreset.singles)
                    Text("Sân đôi").tag(CalibrationPreset.doubles)
                    Text("Từ vạch giao bóng").tag(CalibrationPreset.serviceToBaseline)
                }.pickerStyle(.segmented)
                Text(preset == .serviceToBaseline
                     ? "Dùng khi hình không thấy góc sân gần máy: hai điểm gần nằm ở chỗ vạch giao bóng gần gặp hai vạch dọc sân đơn, hai điểm xa là góc cuối sân đơn bên kia."
                     : "Kéo 4 điểm vào đúng 4 góc sân. Sai vài pixel ở hai góc xa cũng làm lệch cả mét.")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                if let image { editor(image) } else { ProgressView().frame(maxHeight: .infinity) }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("Đánh dấu sân").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Lưu", action: save).disabled(image == nil) }
            }
        }
        .interactiveDismissDisabled()
        .task {
            let w = session.videoWidth, h = session.videoHeight
            preset = session.calibration?.preset ?? .singles
            points = session.calibration?.imagePoints
                ?? [Point2(w * 0.15, h * 0.85), Point2(w * 0.85, h * 0.85), Point2(w * 0.65, h * 0.4), Point2(w * 0.35, h * 0.4)]
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: session.videoURL))
            generator.appliesPreferredTrackTransform = true
            do { image = UIImage(cgImage: try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image) }
            catch { self.error = "Không lấy được hình từ video." }
        }
    }

    private func editor(_ image: UIImage) -> some View {
        GeometryReader { geo in
            let scale = geo.size.width / session.videoWidth
            ZStack(alignment: .topLeading) {
                Image(uiImage: image).resizable().frame(width: geo.size.width, height: session.videoHeight * scale)
                Path { p in
                    p.addLines(points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) })
                    p.closeSubpath()
                }.stroke(.yellow, lineWidth: 1)
                ForEach(points.indices, id: \.self) { i in
                    Circle().strokeBorder(.yellow, lineWidth: 2).frame(width: 22, height: 22)
                        .padding(11).contentShape(.circle)
                        .position(x: points[i].x * scale, y: points[i].y * scale)
                        .gesture(DragGesture(coordinateSpace: .named("court")).onChanged { v in
                            active = i
                            // Cộng dồn chậm bằng nửa tốc độ ngón tay để đặt cho chính xác.
                            let start = dragStart ?? points[i]
                            if dragStart == nil { dragStart = start }
                            points[i] = Point2(min(session.videoWidth, max(0, start.x + v.translation.width / scale / 2)),
                                               min(session.videoHeight, max(0, start.y + v.translation.height / scale / 2)))
                        }.onEnded { _ in active = nil; dragStart = nil })
                        .accessibilityLabel(Self.labels[i])
                }
                if let active { loupe(image, points[active], Self.labels[active]) }
            }
            .coordinateSpace(.named("court"))
        }
        .aspectRatio(session.videoWidth / session.videoHeight, contentMode: .fit)
    }

    @State private var dragStart: Point2?

    /// Kính lúp phóng to vùng quanh điểm đang kéo.
    private func loupe(_ image: UIImage, _ p: Point2, _ label: String) -> some View {
        let side = 120.0, zoom = 1.0
        return Canvas { context, size in
            context.draw(Image(uiImage: image), in: CGRect(x: side / 2 - p.x * zoom, y: side / 2 - p.y * zoom,
                                                           width: session.videoWidth * zoom, height: session.videoHeight * zoom))
            var cross = Path()
            cross.move(to: CGPoint(x: side / 2, y: 0)); cross.addLine(to: CGPoint(x: side / 2, y: side))
            cross.move(to: CGPoint(x: 0, y: side / 2)); cross.addLine(to: CGPoint(x: side, y: side / 2))
            context.stroke(cross, with: .color(.red), lineWidth: 0.5)
        }
        .frame(width: side, height: side).clipShape(.circle).overlay(Circle().stroke(.white, lineWidth: 2))
        .overlay(alignment: .bottom) { Text(label).font(.caption2).padding(3).background(.black.opacity(0.6), in: .capsule).foregroundStyle(.white) }
        .allowsHitTesting(false)
    }

    private func save() {
        let c = CourtCalibration(preset: preset, imagePoints: points, imageWidth: session.videoWidth, imageHeight: session.videoHeight)
        guard c.camera != nil else {
            error = "Bốn điểm chưa khớp với hình một sân tennis. Kiểm tra lại thứ tự và vị trí, nhất là hai góc xa."
            return
        }
        // Kết quả cũ tính theo sân cũ nên phải phân tích lại.
        store.update(session.id) { $0.calibration = c; $0.courtByHand = true; $0.framing = .good; $0.analysis = [:]; $0.players = [] }
        work.add(session.id)
        dismiss()
    }
}
