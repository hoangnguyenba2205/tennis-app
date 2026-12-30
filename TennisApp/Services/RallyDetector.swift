import AVFoundation
import TennisCore

/// Lượt 1: chỉ nghe tiếng bóng nên nhanh, không phải giải mã hình.
enum RallyDetector {
    static func detect(url: URL, duration: Double, threshold: Double, keepSingleHits: Bool,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> (rallies: [Rally], hits: [Hit]) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw AppError.noAudio }
        let reader = try AVAssetReader(asset: asset)
        let rate = 16000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AppError.reader("định dạng tiếng lạ") }
        reader.add(output)
        guard reader.startReading() else { throw AppError.reader(reader.error?.localizedDescription ?? "") }

        var settings = AudioHitDetector.Settings()
        settings.threshold = threshold
        var detector = AudioHitDetector(sampleRate: rate, settings: settings)
        var samples = [Float]()
        var total = 0
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            samples = [Float](repeating: 0, count: bytes / 4)
            let status = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            detector.append(samples)
            total += samples.count
            progress(min(1, Double(total) / rate / max(duration, 1)))
        }
        if reader.status == .failed { throw AppError.reader(reader.error?.localizedDescription ?? "") }
        var segmenter = RallySegmenter()
        segmenter.minHits = keepSingleHits ? 1 : 2
        let hits = detector.finish()
        return (segmenter.segment(hits: hits, duration: duration), hits)
    }
}
