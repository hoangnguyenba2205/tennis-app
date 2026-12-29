import AVFoundation
import Photos
import TennisCore

enum Exporter {
    static func export(_ session: Session, rallies: [Rally], name: String) async throws -> URL {
        let asset = AVURLAsset(url: session.videoURL)
        let composition = AVMutableComposition()
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let outVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw AppError.noVideo }
        outVideo.preferredTransform = try await video.load(.preferredTransform)
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        let outAudio = audio == nil ? nil : composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)

        var cursor = CMTime.zero
        for rally in rallies {
            let range = CMTimeRange(start: CMTime(seconds: rally.start, preferredTimescale: 600),
                                    end: CMTime(seconds: rally.end, preferredTimescale: 600))
            try outVideo.insertTimeRange(range, of: video, at: cursor)
            if let audio { try? outAudio?.insertTimeRange(range, of: audio, at: cursor) }
            cursor = cursor + range.duration
        }

        guard let job = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw AppError.export("máy không hỗ trợ định dạng này")
        }
        let type: AVFileType = job.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
            .appendingPathExtension(type == .mp4 ? "mp4" : "mov")
        try? FileManager.default.removeItem(at: url)
        job.outputURL = url
        job.outputFileType = type
        job.shouldOptimizeForNetworkUse = true
        await job.export()
        guard job.status == .completed else { throw AppError.export(job.error?.localizedDescription ?? "đã dừng") }
        return url
    }

    static func saveToPhotos(_ url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
