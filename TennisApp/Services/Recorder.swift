import AVFoundation
import TennisCore
import UIKit

/// Quay 1080p và kiểm tra khung. Mọi việc với máy quay chạy trên hàng đợi riêng, `RecorderModel` là phần giao diện đọc.
final class CaptureEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    enum Failure: Error { case noCamera, setup(String) }

    let session = AVCaptureSession()
    /// Gọi từ hàng đợi phụ.
    var onCourt: (@Sendable (CourtDetector.Result?) -> Void)?
    var onRallies: (@Sendable (Int) -> Void)?
    var onWriteError: (@Sendable (String) -> Void)?
    /// Các cú đánh thấy được từ lúc pha trước khép lại, tiếng bóng, và đã xem hình tới giây nào. Giờ theo đồng hồ máy.
    var onStrokes: (@Sendable ([SeenStroke], [Double], Double) -> Void)?

    private let queue = DispatchQueue(label: "quay", qos: .userInitiated)
    private let lookQueue = DispatchQueue(label: "tim-san", qos: .utility)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var focal: ClosedRange<Double> = 0.6...1.15
    private(set) var hasAudio = false
    private(set) var fps = 60.0

    // Chỉ dùng trên `queue`.
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var startedAt: CMTime?
    private var lastTime = CMTime.zero
    private var lastLook = -10.0
    private var isLooking = false
    private var lookInterval = 0.5
    private var detector: AudioHitDetector?
    private var lastCount = 0.0

    // Theo dõi bóng ngay lúc quay để đếm điểm. `watcher` chỉ dùng trên `trackQueue`.
    private let trackQueue = DispatchQueue(label: "do-bong", qos: .userInitiated)
    private let thinkQueue = DispatchQueue(label: "tinh-cu", qos: .userInitiated)
    private var watcher: LiveWatcher?
    private var lastThought = 0.0
    private var isThinking = false
    private var court: CourtCalibration?
    private var waiting = 0          // số khung chờ xem, dùng trên `queue`
    private var skip = 1, count = 0  // xem 1 trong `skip` khung, dùng trên `queue`
    private var ear: (detector: AudioHitDetector, base: Double)?
    private var closed = 0.0
    private var lost = 0

    /// Bit mỗi giây của HEVC 1080p60: đủ nét để thấy bóng, khoảng 7 GB cho 90 phút.
    static let bitrate = 10_000_000.0

    func configure(withAudio: Bool) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try self.setUp(withAudio: withAudio); done.resume() } catch { done.resume(throwing: error) }
            }
        }
    }

    private func setUp(withAudio: Bool) throws {
        guard session.inputs.isEmpty else { return }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { throw Failure.noCamera }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority
        let input = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(input) else { throw Failure.setup("camera") }
        session.addInput(input)

        func rate(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        let formats = camera.formats.filter {
            let size = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return size.width == 1920 && size.height == 1080 && rate($0) >= 30
                && CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        // Góc rộng nhất trong các chế độ chạy được 60 hình/giây.
        guard let format = formats.filter({ rate($0) >= 60 }).max(by: { $0.videoFieldOfView < $1.videoFieldOfView }) ?? formats.first
        else { throw Failure.setup("1080p") }
        try camera.lockForConfiguration()
        camera.activeFormat = format
        fps = min(60, rate(format))
        let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
        camera.activeVideoMinFrameDuration = duration
        camera.activeVideoMaxFrameDuration = duration
        if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
        if camera.isAutoFocusRangeRestrictionSupported { camera.autoFocusRangeRestriction = .far }
        camera.unlockForConfiguration()
        let f = 0.5 / tan(Double(format.videoFieldOfView) * .pi / 360)
        focal = (f * 0.88)...(f * 1.15)

        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(videoOutput) else { throw Failure.setup("video") }
        session.addOutput(videoOutput)
        if let c = videoOutput.connection(with: .video) {
            // Chống rung làm khung hình trôi, sai phép đo; máy đã đặt cố định nên không cần.
            if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
        }

        if withAudio, let mic = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
            session.addInput(input)
            audioOutput.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput); hasAudio = true }
        }
    }

    /// Bắt đầu dò bóng trực tiếp với góc sân đã khoá. nil: thôi dò.
    func track(_ calibration: CourtCalibration?) {
        queue.async {
            self.court = calibration
            self.skip = 1
            self.lost = 0
            self.ear = nil
            self.renew()
        }
    }

    /// Bỏ mọi thứ trước giây này: pha đã tính xong.
    func close(before time: Double) { queue.async { self.closed = max(self.closed, time) } }

    /// Máy nóng thì xem một nửa số khung.
    func ease(_ isHot: Bool) {
        queue.async {
            guard self.court != nil, self.skip != (isHot ? 2 : 1), isHot || self.lost < 120 else { return }
            self.skip = isHot ? 2 : 1
            self.renew()
        }
    }

    private func renew() {
        let court = court, rate = fps / Double(skip)
        trackQueue.async { self.watcher = court.flatMap { LiveWatcher(calibration: $0, frameRate: rate) }; self.lastThought = 0 }
    }

    /// Giờ của khung hình theo đồng hồ máy, để so được với máy kia.
    private func hostTime(_ t: CMTime) -> Double {
        guard let clock = session.synchronizationClock else { return t.seconds }
        return CMSyncConvertTime(t, from: clock, to: CMClockGetHostTimeClock()).seconds
    }

    private func follow(_ buffer: CMSampleBuffer, _ time: CMTime) {
        guard court != nil, let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        count += 1
        guard count % skip == 0 else { return }
        // Giữ quá nhiều khung thì máy quay hết chỗ và rớt hình trong video.
        guard waiting < 3 else {
            lost += 1
            if lost == 120, skip == 1 { skip = 2; renew() }   // máy không theo kịp 60 hình mỗi giây
            return
        }
        waiting += 1
        let now = hostTime(time), closed = closed, sounds = ear
        trackQueue.async { [weak self] in
            guard let self else { return }
            defer { queue.async { self.waiting -= 1 } }
            guard watcher != nil else { return }
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            if let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) {
                watcher?.add(luma: base.assumingMemoryBound(to: UInt8.self), stride: CVPixelBufferGetBytesPerRowOfPlane(pixels, 0), time: now)
            }
            CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
            if lastThought == 0 { lastThought = now }
            guard now - lastThought >= 1, !isThinking else { return }
            lastThought = now
            isThinking = true
            let since = max(closed, now - 60)
            watcher?.forget(before: since)
            guard let job = watcher?.pending(since: since) else { isThinking = false; return }
            thinkQueue.async {
                let hits = sounds.map { e in e.detector.finish().map { $0.time + e.base }.filter { $0 >= since - 1 } } ?? []
                self.onStrokes?(job.strokes(hits: hits), hits, now)
                self.trackQueue.async { self.isThinking = false }
            }
        }
    }

    func start() { queue.async { if !self.session.isRunning { self.session.startRunning() } } }
    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    /// 0 hoặc 180 độ, để hình luôn đúng chiều dù cầm máy ngang bên nào. Không đổi khi đang ghi.
    func setUpsideDown(_ flipped: Bool) {
        queue.async {
            guard self.writer == nil, let c = self.videoOutput.connection(with: .video) else { return }
            let angle: CGFloat = flipped ? 180 : 0
            if c.videoRotationAngle != angle, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
        }
    }

    func record(to url: URL) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try self.begin(url); done.resume() } catch { done.resume(throwing: error) }
            }
        }
    }

    private func begin(_ url: URL) throws {
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Ghi từng đoạn 10 giây: app có bị tắt ngang thì phần đã quay vẫn mở được.
        w.movieFragmentInterval = CMTime(value: 10, timescale: 1)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Self.bitrate, AVVideoExpectedSourceFrameRateKey: fps, AVVideoMaxKeyFrameIntervalDurationKey: 1,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        guard w.canAdd(video) else { throw Failure.setup("HEVC") }
        w.add(video)
        if hasAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000,
            ])
            audio.expectsMediaDataInRealTime = true
            if w.canAdd(audio) { w.add(audio); audioInput = audio }
        }
        guard w.startWriting() else { throw w.error ?? Failure.setup("writer") }
        videoInput = video
        startedAt = nil
        detector = nil
        lastCount = 0
        lookInterval = 20   // đang quay thì chỉ thỉnh thoảng kiểm tra xem máy có bị xê dịch
        writer = w
    }

    /// Đóng file. Trả về độ dài đã ghi, giây.
    func finish() async -> Double {
        await withCheckedContinuation { done in
            queue.async {
                guard let w = self.writer else { return done.resume(returning: 0) }
                let length = self.startedAt.map { (self.lastTime - $0).seconds } ?? 0
                self.writer = nil
                self.lookInterval = 0.5
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                self.videoInput = nil
                self.audioInput = nil
                self.detector = nil
                self.court = nil
                self.renew()
                guard w.status == .writing, length > 0 else { w.cancelWriting(); return done.resume(returning: w.status == .failed ? length : 0) }
                w.finishWriting { done.resume(returning: length) }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        if output === videoOutput {
            if let w = writer {
                if w.status == .failed {
                    writer = nil
                    onWriteError?(w.error?.localizedDescription ?? "")
                } else {
                    if startedAt == nil { w.startSession(atSourceTime: time); startedAt = time }
                    if let input = videoInput, input.isReadyForMoreMediaData, input.append(buffer) { lastTime = time }
                }
            }
            look(buffer, time.seconds)
            if writer != nil { follow(buffer, time) }
        } else if let startedAt, writer != nil, time >= startedAt {
            if let input = audioInput, input.isReadyForMoreMediaData { input.append(buffer) }
            listen(buffer, (time - startedAt).seconds, hostTime(time))
        }
    }

    private func look(_ buffer: CMSampleBuffer, _ time: Double) {
        guard !isLooking, time - lastLook >= lookInterval, let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        isLooking = true
        lastLook = time
        let focal = focal
        lookQueue.async { [weak self] in
            let result = CourtDetector().detect(pixels, focalRange: focal)
            self?.onCourt?(result)
            self?.queue.async { self?.isLooking = false }
        }
    }

    /// Đếm pha gần đúng trong lúc quay; số chính thức có sau khi xử lý.
    private func listen(_ buffer: CMSampleBuffer, _ time: Double, _ host: Double) {
        guard let format = CMSampleBufferGetFormatDescription(buffer),
              let info = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              info.mFormatID == kAudioFormatLinearPCM, let block = CMSampleBufferGetDataBuffer(buffer) else { return }
        var data = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count, destination: &data) == kCMBlockBufferNoErr else { return }
        let step = max(1, Int(info.mChannelsPerFrame))
        let samples: [Float] = data.withUnsafeBytes { raw in
            if info.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
                let p = raw.bindMemory(to: Float.self)
                return stride(from: 0, to: p.count, by: step).map { p[$0] }
            }
            let p = raw.bindMemory(to: Int16.self)
            return stride(from: 0, to: p.count, by: step).map { Float(p[$0]) / 32768 }
        }
        if detector == nil { detector = AudioHitDetector(sampleRate: info.mSampleRate) }
        detector?.append(samples)
        if court != nil {
            if ear == nil { ear = (AudioHitDetector(sampleRate: info.mSampleRate), host) }
            ear?.detector.append(samples)
            ear?.detector.keep(last: 90)
        }
        if time - lastCount > 10, let now = detector {
            lastCount = time
            lookQueue.async { [weak self] in self?.onRallies?(RallySegmenter().segment(hits: now.finish(), duration: time).count) }
        }
    }
}

extension CourtDetector {
    func detect(_ pixels: CVPixelBuffer, focalRange: ClosedRange<Double>? = nil) -> Result? {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard CVPixelBufferIsPlanar(pixels), let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return nil }
        let p = base.assumingMemoryBound(to: UInt8.self), stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        let w = CVPixelBufferGetWidthOfPlane(pixels, 0), h = CVPixelBufferGetHeightOfPlane(pixels, 0)
        if let focalRange { return detect(luma: p, stride: stride, width: w, height: h, focalRange: focalRange) }
        return detect(luma: p, stride: stride, width: w, height: h)
    }
}

@MainActor @Observable
final class RecorderModel {
    enum State: Equatable { case starting, noPermission, noCamera, ready, recording, saving, failed(String) }

    private(set) var state = State.starting
    private(set) var advice = FramingAdvice.noCourt
    private(set) var court: CourtDetector.Result?
    private(set) var seconds = 0.0
    private(set) var rallies = 0
    private(set) var battery: Double?
    private(set) var isCharging = false
    private(set) var freeBytes = 0.0
    private(set) var isHot = false
    private(set) var moved = false
    private(set) var hasMicrophone = true
    var isUpright = false

    @ObservationIgnored let engine = CaptureEngine()
    @ObservationIgnored private var fileName: String?
    @ObservationIgnored private var beganAt = Date()
    @ObservationIgnored private var pending = FramingAdvice.noCourt
    @ObservationIgnored private var misses = 0
    @ObservationIgnored private var shifts = 0
    private(set) var lockedCourt: CourtDetector.Result?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// Gọi khi có một video đã lưu xong.
    @ObservationIgnored var onSaved: ((Session) -> Void)?
    /// Trận tự đếm điểm: dò bóng ngay trong lúc quay.
    @ObservationIgnored var tracksLive = false
    /// App vừa quay vừa đọc tỉ số ra loa ngoài.
    @ObservationIgnored var playsSound = false

    /// Chừa lại 500 MB để máy không bị treo vì đầy.
    static let reserve = 500_000_000.0
    var minutesLeft: Int { max(0, Int((freeBytes - Self.reserve) / (CaptureEngine.bitrate / 8) / 60)) }
    var isLowStorage: Bool { minutesLeft < 20 }
    var isLowBattery: Bool { !isCharging && (battery ?? 1) <= 0.2 }

    func open() async {
        UIDevice.current.isBatteryMonitoringEnabled = true
        refresh()
        guard AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil else { state = .noCamera; return }
        guard await AVCaptureDevice.requestAccess(for: .video) else { state = .noPermission; return }
        hasMicrophone = await AVCaptureDevice.requestAccess(for: .audio)
        engine.onCourt = { [weak self] r in Task { @MainActor in self?.saw(r) } }
        engine.onRallies = { [weak self] n in Task { @MainActor in self?.rallies = n } }
        engine.onWriteError = { [weak self] s in Task { @MainActor in await self?.writerFailed(s) } }
        if playsSound {
            engine.session.automaticallyConfiguresApplicationAudioSession = false
            try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        do { try await engine.configure(withAudio: hasMicrophone) } catch CaptureEngine.Failure.noCamera { state = .noCamera; return } catch {
            state = .failed(tr("Không mở được máy quay: \(error.localizedDescription)", "Could not open the camera: \(error.localizedDescription)"))
            return
        }
        engine.start()
        state = .ready
        let centre = NotificationCenter.default
        // Có cuộc gọi hoặc rời app: đóng file ngay để không mất phần đã quay.
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification, UIApplication.didEnterBackgroundNotification] {
            observers.append(centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in if self?.state == .recording { await self?.stop() } }
            })
        }
        observers.append(centre.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engine.start() }
        })
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(0.5))
                guard let self else { return }
                if state == .recording { seconds = Date().timeIntervalSince(beganAt) }
                refresh()
                if state == .recording, freeBytes < Self.reserve { await stop() }
            }
        }
    }

    func close() {
        ticker?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        engine.stop()
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    private func refresh() {
        let device = UIDevice.current
        battery = device.batteryLevel < 0 ? nil : Double(device.batteryLevel)
        isCharging = device.batteryState == .charging || device.batteryState == .full
        isHot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        if tracksLive, state == .recording { engine.ease(isHot) }
        let values = try? Store.documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        freeBytes = Double(values?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    private func saw(_ result: CourtDetector.Result?) {
        if state == .recording {
            // So với khung lúc bắt đầu: lệch quá 12 điểm ảnh hai lần liền là máy đã bị chạm.
            guard let result, let locked = lockedCourt, result.match > 0.75 else { return }
            let shift = zip(result.calibration.imagePoints, locked.calibration.imagePoints).map { $0.distance(to: $1) }.max() ?? 0
            shifts = shift > 12 ? shifts + 1 : 0
            moved = shifts >= 2
            return
        }
        // Người đi ngang che vạch một lúc thì chưa đổi lời báo.
        if result == nil { misses += 1; if misses < 3 { return } } else { misses = 0 }
        court = result
        let new = FramingAdvice.check(result)
        if new == pending { advice = new }
        pending = new
    }

    func record() async {
        guard state == .ready else { return }
        let name = Store.recordingPrefix + UUID().uuidString + ".mov"
        do {
            try await engine.record(to: Store.videoFolder.appendingPathComponent(name))
            fileName = name
            lockedCourt = court
            beganAt = Date()
            seconds = 0; rallies = 0; shifts = 0; moved = false
            state = .recording
            if tracksLive { engine.track(court?.calibration) }
        } catch {
            state = .failed(tr("Không ghi được video: \(error.localizedDescription)", "Could not record: \(error.localizedDescription)"))
        }
    }

    func stop() async {
        guard state == .recording, let name = fileName else { return }
        state = .saving
        fileName = nil
        // Xin thêm thời gian để đóng file nếu app vừa bị đưa ra nền.
        let extra = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(extra) }
        _ = await engine.finish()
        await save(name)
    }

    private func writerFailed(_ reason: String) async {
        guard state == .recording, let name = fileName else { return }
        fileName = nil
        state = .saving
        await save(name)
        if state == .ready { return }
        state = .failed(tr("Việc ghi bị ngắt: \(reason). Phần đã quay vẫn được giữ nếu đọc được.", "Recording was interrupted: \(reason). What was recorded is kept if readable."))
    }

    private func save(_ name: String) async {
        do {
            var s = try await VideoImport.session(fileName: name, date: beganAt)
            s.calibration = lockedCourt?.calibration
            s.framing = lockedCourt == nil ? .noCourt : FramingAdvice.check(lockedCourt)
            state = .ready
            onSaved?(s)
        } catch {
            state = .failed(tr("Chưa lưu được video. Mở lại app để thử khôi phục.", "The video could not be saved. Reopen the app to try recovering it."))
        }
    }
}
