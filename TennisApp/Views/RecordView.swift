import AVFoundation
import SwiftUI
import TennisCore

/// Khoá chiều xoay cho màn quay; các màn khác xoay tự do.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientations = UIInterfaceOrientationMask.allButUpsideDown
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Self.orientations }

    static func lock(_ mask: UIInterfaceOrientationMask) {
        orientations = mask
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }
}

private struct CameraPreview: UIViewRepresentable {
    final class Host: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
    }
    let session: AVCaptureSession
    let flipped: Bool
    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.preview?.session = session
        view.preview?.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ view: Host, context: Context) {
        let angle: CGFloat = flipped ? 180 : 0
        if let c = view.preview?.connection, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
    }
}

/// Canh khung rồi quay. Nền đen chữ trắng để đọc được dưới nắng.
struct RecordView: View {
    @Environment(\.dismiss) private var dismiss
    let onSaved: (Session) -> Void
    /// Có thì đây là trận app tự đếm điểm.
    var umpire: Umpire?
    @State private var own = RecorderModel()
    private var model: RecorderModel { umpire?.recorder ?? own }
    @State private var flipped = false
    #if DEBUG
    /// Máy ảo không có camera: vẽ thử màn với số liệu giả.
    var sample: Sample?
    enum Sample { case framing, bad, recording, board }
    #endif

    private static let good = Color(red: 0.30, green: 0.85, blue: 0.45)
    private static let bad = Color(red: 1.0, green: 0.72, blue: 0.20)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            #if DEBUG
            if let sample { preview(sample) } else { live }
            #else
            live
            #endif
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { AppDelegate.lock(.landscape); UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            AppDelegate.lock(.allButUpsideDown)
            UIApplication.shared.isIdleTimerDisabled = false
            model.close()
            umpire?.close()
        }
        .task {
            #if DEBUG
            if sample != nil { return }
            #endif
            model.onSaved = { s in onSaved(s); dismiss() }
            umpire?.open()
            await model.open()
            turn()
        }
        .onChange(of: model.advice) { umpire?.report() }
        .onChange(of: model.state) { umpire?.report() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in turn() }
    }

    private func turn() {
        guard model.state == .ready, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        flipped = scene.interfaceOrientation == .landscapeLeft
        model.engine.setUpsideDown(flipped)
    }

    @ViewBuilder private var live: some View {
        switch model.state {
        case .starting, .saving:
            ProgressView(model.state == .saving ? tr("Đang lưu video", "Saving video") : tr("Đang mở máy quay", "Opening camera")).tint(.white)
        case .noPermission:
            notice(tr("Chưa được phép dùng camera", "Camera access is off"),
                   tr("Vào Cài đặt, mục Tennis, bật Camera và Micro rồi quay lại đây.", "Open Settings, choose Tennis, then turn on Camera and Microphone."),
                   tr("Mở Cài đặt", "Open Settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        case .noCamera:
            notice(tr("Không thấy camera", "No camera found"), tr("Bạn vẫn có thể nhập video đã quay từ trước.", "You can still import an existing video."), nil) {}
        case .failed(let reason):
            notice(tr("Máy quay gặp lỗi", "Camera problem"), reason, nil) {}
        case .ready:
            framing(advice: model.advice, points: model.court?.calibration.imagePoints ?? [], minutes: model.minutesLeft, battery: model.battery,
                    warnings: warnings) { CameraPreview(session: model.engine.session, flipped: flipped) }
        case .recording where umpire != nil:
            if let umpire {
                UmpireBoard(umpire: umpire, seconds: model.seconds,
                            warnings: (model.moved ? [tr("Máy đã bị xê dịch, nên canh lại", "Phone has moved, check framing")] : []) + warnings) { Task { await umpire.end() } }
            }
        case .recording:
            recording(seconds: model.seconds, rallies: model.rallies, minutes: model.minutesLeft, battery: model.battery,
                      warnings: warnings, moved: model.moved) { CameraPreview(session: model.engine.session, flipped: flipped) }
        }
    }

    private var warnings: [String] {
        var w: [String] = []
        if model.isLowBattery { w.append(tr("Pin yếu, nên cắm sạc", "Low battery, plug in")) }
        if model.isLowStorage { w.append(tr("Bộ nhớ gần đầy, còn quay được \(model.minutesLeft) phút", "Storage is low, \(model.minutesLeft) min left")) }
        if model.isHot { w.append(tr("Máy đang nóng, che nắng cho máy", "Phone is hot, shade it")) }
        if !model.hasMicrophone { w.append(tr("Chưa bật micro: sẽ không tự cắt pha được", "Microphone is off: rallies cannot be cut")) }
        return w
    }

    // MARK: Canh khung

    private func framing<P: View>(advice: FramingAdvice, points: [Point2], minutes: Int, battery: Double?, warnings: [String],
                                  @ViewBuilder picture: () -> P) -> some View {
        let color = advice.isGood ? Self.good : Self.bad
        return HStack(spacing: 16) {
            picture()
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { outline(points, color) }
                .overlay { Rectangle().stroke(color, lineWidth: 4) }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: { Text(tr("Đóng", "Close")).font(.headline).frame(minWidth: 60, minHeight: 60).contentShape(.rect) }
                }
                Label(advice.title, systemImage: advice.isGood ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title2.bold()).foregroundStyle(color)
                if !advice.isGood || umpire?.role != .main || umpire?.isLinked == true { Text(advice.fix).font(.body) }
                ForEach(warnings, id: \.self) { Text($0).font(.body.bold()).foregroundStyle(Self.bad) }
                Spacer(minLength: 0)
                if let umpire { LinkStatus(umpire: umpire) }
                if umpire?.role != .main || umpire?.isLinked == true { Text(status(minutes, battery)).font(.callout) }   // nhường chỗ cho mã nối
                if umpire?.role != .second { Button { Task { if let umpire { await umpire.begin() } else { await model.record() } } } label: {
                    Text(umpire == nil ? (advice.isGood ? tr("Bắt đầu quay", "Start recording") : tr("Vẫn quay", "Record anyway"))
                         : (advice.isGood ? tr("Bắt đầu trận", "Start match") : tr("Vẫn bắt đầu", "Start anyway")))
                        .font(.title3.bold()).foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 64).background(advice.isGood ? Self.good : .white, in: .rect(cornerRadius: 14))
                } }
            }
            .minimumScaleFactor(0.8)
            .frame(width: 250)
        }
        .padding(.vertical, 12)
    }

    private func outline(_ points: [Point2], _ color: Color) -> some View {
        Canvas { context, size in
            guard points.count == 4 else { return }
            var path = Path()
            path.addLines(points.map { CGPoint(x: $0.x / 1920 * size.width, y: $0.y / 1080 * size.height) })
            path.closeSubpath()
            context.stroke(path, with: .color(color), lineWidth: 3)
        }
    }

    private func status(_ minutes: Int, _ battery: Double?) -> String {
        let time = tr("Quay được thêm \(minutes) phút", "\(minutes) min of space left")
        return battery.map { tr("Pin \(Int($0 * 100))%. ", "Battery \(Int($0 * 100))%. ") + time } ?? time
    }

    // MARK: Đang quay

    private func recording<P: View>(seconds: Double, rallies: Int, minutes: Int, battery: Double?, warnings: [String], moved: Bool,
                                    @ViewBuilder picture: () -> P) -> some View {
        VStack(spacing: 4) {
            HStack(alignment: .top) {
                HStack(spacing: 10) {
                    Circle().fill(.red).frame(width: 22, height: 22)
                    Text(tr("ĐANG QUAY", "RECORDING")).font(.title.bold())
                }
                Spacer()
                picture().aspectRatio(16 / 9, contentMode: .fit).frame(height: 84)
            }
            Text(seconds.clock).font(.system(size: 170, weight: .bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.4).frame(maxHeight: .infinity)
            if moved || !warnings.isEmpty {
                Text(([moved ? tr("Máy đã bị xê dịch, nên canh lại", "Phone has moved, check framing") : nil].compactMap { $0 } + warnings).joined(separator: ". "))
                    .font(.title3.bold()).foregroundStyle(.black).padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Self.bad, in: .rect(cornerRadius: 10))
            }
            HStack(alignment: .bottom) {
                VStack(alignment: .leading) {
                    Text(tr("Khoảng \(rallies) pha", "About \(rallies) rallies")).font(.title2.bold())
                    Text(status(minutes, battery)).font(.callout)
                }
                Spacer()
                HoldButton(title: tr("Giữ 1 giây để dừng", "Hold 1 second to stop")) { Task { await model.stop() } }
            }
        }
        .padding(.vertical, 14)
    }

    private func notice(_ title: String, _ detail: String, _ action: String?, _ run: @escaping () -> Void) -> some View {
        VStack(spacing: 14) {
            Text(title).font(.title.bold())
            Text(detail).font(.body).multilineTextAlignment(.center).frame(maxWidth: 420)
            if let action { Button(action: run) { Text(action).font(.headline).foregroundStyle(.black).padding(.horizontal, 24).frame(minHeight: 60).background(.white, in: .rect(cornerRadius: 14)) } }
            Button { dismiss() } label: { Text(tr("Đóng", "Close")).font(.headline).frame(minWidth: 120, minHeight: 60) }
        }
    }

    #if DEBUG
    @ViewBuilder private func preview(_ sample: Sample) -> some View {
        let court = [Point2(355, 683), Point2(1367, 683), Point2(1121, 458), Point2(720, 458)]
        switch sample {
        case .framing: framing(advice: .good, points: court, minutes: 312, battery: 0.82, warnings: []) { Color(white: 0.25) }
        case .bad: framing(advice: .turnLeft, points: [], minutes: 12, battery: 0.15,
                           warnings: [tr("Pin yếu, nên cắm sạc", "Low battery, plug in"), tr("Bộ nhớ gần đầy, còn quay được 12 phút", "Storage is low, 12 min left")]) { Color(white: 0.25) }
        case .board: if let umpire { UmpireBoard(umpire: umpire, seconds: 1500, warnings: []) {} }
        case .recording: recording(seconds: 3725, rallies: 41, minutes: 18, battery: 0.15, warnings: [tr("Pin yếu, nên cắm sạc", "Low battery, plug in")], moved: true) { Color(white: 0.25) }
        }
    }
    #endif
}

/// Phải giữ 1 giây mới có tác dụng, để vô ý chạm vào thì không mất buổi quay.
struct HoldButton: View {
    let title: String
    var height = 72.0
    let action: () -> Void
    @State private var isHeld = false

    var body: some View {
        Text(title).font(.title3.bold()).foregroundStyle(.white)
            .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 22).frame(minHeight: height)
            .background(alignment: .leading) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Color(red: 0.75, green: 0.10, blue: 0.12)
                        Color(red: 0.45, green: 0.02, blue: 0.05).frame(width: isHeld ? geo.size.width : 0)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 16))
            .onLongPressGesture(minimumDuration: 1, maximumDistance: 60) {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                action()
            } onPressingChanged: { down in withAnimation(.linear(duration: down ? 1 : 0.15)) { isHeld = down } }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}
