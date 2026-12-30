import AVFoundation
import CoreTransferable
import TennisCore
import UniformTypeIdentifiers

enum AppError: LocalizedError {
    case noVideo, noAudio, reader(String), export(String)
    var errorDescription: String? {
        switch self {
        case .noVideo: return tr("File này không có hình.", "This file has no picture.")
        case .noAudio: return tr("Video không có tiếng nên không tự cắt pha được. Bạn vẫn có thể thêm pha bằng tay.", "This video has no sound, so rallies cannot be cut automatically. You can still add them by hand.")
        case .reader(let s): return tr("Không đọc được video: \(s)", "Could not read the video: \(s)")
        case .export(let s): return tr("Không xuất được video: \(s)", "Could not export the video: \(s)")
        }
    }
}

/// Video chọn từ thư viện Ảnh. Chép vào thư mục của app ngay vì file tạm sẽ bị xoá.
struct PickedVideo: Transferable {
    let fileName: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            PickedVideo(fileName: try VideoImport.copy(received.file))
        }
    }
}

enum VideoImport {
    static func copy(_ url: URL) throws -> String {
        let name = UUID().uuidString + "." + (url.pathExtension.isEmpty ? "mov" : url.pathExtension)
        try FileManager.default.copyItem(at: url, to: Store.videoFolder.appendingPathComponent(name))
        return name
    }

    static func session(fileName: String, date known: Date? = nil, removesBadFile: Bool = true) async throws -> Session {
        let asset = AVURLAsset(url: Store.videoFolder.appendingPathComponent(fileName))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            if removesBadFile { try? FileManager.default.removeItem(at: asset.url) }
            throw AppError.noVideo
        }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let duration = try await asset.load(.duration).seconds
        var date = known ?? Date()
        if known == nil, let item = try await asset.load(.creationDate), let d = try await item.load(.dateValue) { date = d }
        let upright = size.applying(transform)
        let format = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLanguage.current.locale)
        return Session(title: tr("Buổi ", "Session ") + date.formatted(format), date: date, videoFile: fileName, duration: duration,
                       videoWidth: abs(upright.width), videoHeight: abs(upright.height))
    }

    /// Tìm sân ở vài thời điểm khác nhau, lấy lần khớp nhất. Người chơi che vạch ở khung này thì còn khung khác.
    static func findCourt(_ session: Session) async -> CourtDetector.Result? {
        guard let found = CourtDetector.agreed(await courts(session, at: [0.1, 0.3, 0.5, 0.7, 0.9].map { $0 * session.duration })) else { return nil }
        return scaled(found, to: session)
    }

    /// Buổi với vị trí sân đúng ở đoạn này, phòng khi máy bị xê dịch giữa chừng. Sân người dùng tự đánh dấu thì giữ nguyên.
    static func following(_ session: Session, at times: [Double]) async -> Session {
        guard session.courtByHand != true, let old = session.calibration,
              let new = CourtDetector.moved(from: old, seen: await courts(session, at: times)), let court = scaled(new, to: session) else { return session }
        var now = session
        now.calibration = court.calibration
        return now
    }

    private static func courts(_ session: Session, at times: [Double]) async -> [CourtDetector.Result] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: session.videoURL))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 1)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 1)
        var seen: [CourtDetector.Result] = []
        for time in times {
            guard !Task.isCancelled, let image = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image,
                  let gray = grayscale(image) else { continue }
            let found = gray.pixels.withUnsafeBufferPointer {
                CourtDetector().detect(luma: $0.baseAddress!, stride: gray.width, width: gray.width, height: gray.height)
            }
            if let found { seen.append(found) }
        }
        return seen
    }

    /// Đưa về đúng cỡ video gốc.
    private static func scaled(_ found: CourtDetector.Result, to session: Session) -> CourtDetector.Result? {
        var result = found
        let k = session.videoWidth / result.calibration.imageWidth
        result.calibration = CourtCalibration(preset: result.calibration.preset, imagePoints: result.calibration.imagePoints.map { Point2($0.x * k, $0.y * k) },
                                              imageWidth: session.videoWidth, imageHeight: session.videoHeight)
        guard let camera = result.calibration.camera else { return nil }
        result.camera = camera
        return result
    }

    private static func grayscale(_ image: CGImage) -> (pixels: [UInt8], width: Int, height: Int)? {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (pixels, w, h) : nil
    }
}
