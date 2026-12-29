import AVFoundation
import Observation
import TennisCore

@MainActor @Observable
final class PlayerModel {
    let player: AVPlayer
    var time = 0.0
    var isPlaying = false
    /// Bật: hết pha là nhảy sang pha kế tiếp.
    var skipsDeadTime = true
    var rallies: [Rally] = []
    var speed: Float = 1 { didSet { if isPlaying { player.rate = speed } } }
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var observer: Any?

    init(url: URL) {
        player = AVPlayer(url: url)
        player.currentItem?.audioTimePitchAlgorithm = .timeDomain
        // Có tiếng cả khi gạt nút im lặng.
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
    }

    func close() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }

    var currentIndex: Int? { rallies.firstIndex { time >= $0.start - 0.05 && time < $0.end } }

    private func tick(_ t: Double) {
        guard !isSeeking, t.isFinite else { return }
        time = t
        isPlaying = player.rate != 0
        guard isPlaying, skipsDeadTime, !rallies.isEmpty, currentIndex == nil else { return }
        if let next = rallies.first(where: { $0.start > t }) { seek(next.start) } else { pause() }
    }

    func seek(_ t: Double) {
        isSeeking = true
        time = max(0, t)
        player.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
            // Lệnh tua mới huỷ lệnh cũ; chỉ mở khoá khi lệnh cuối xong.
            if done { Task { @MainActor in self?.isSeeking = false } }
        }
    }

    func play(_ rally: Rally) { seek(rally.start); play() }
    func play() { player.playImmediately(atRate: speed); isPlaying = true }
    func pause() { player.pause(); isPlaying = false }
    func toggle() { isPlaying ? pause() : play() }

    func next() { if let r = rallies.first(where: { $0.start > time + 0.05 }) { play(r) } }
    func previous() {
        // Đang xem quá 2 giây thì về đầu pha này, như máy nghe nhạc.
        if let r = rallies.last(where: { $0.start < time - 2 }) { play(r) }
    }

    func step(_ frames: Int) {
        pause()
        player.currentItem?.step(byCount: frames)
        time = player.currentTime().seconds
    }
}
