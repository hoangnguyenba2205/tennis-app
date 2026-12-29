import AVFoundation
import CoreTransferable
import TennisCore
import UniformTypeIdentifiers

enum AppError: LocalizedError {
    case noVideo, noAudio, reader(String), export(String)
    var errorDescription: String? {
        switch self {
        case .noVideo: return "File này không có hình."
        case .noAudio: return "Video không có tiếng nên không tự cắt pha được. Bạn vẫn có thể thêm pha bằng tay."
        case .reader(let s): return "Không đọc được video: \(s)"
        case .export(let s): return "Không xuất được video: \(s)"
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

    static func session(fileName: String) async throws -> Session {
        let asset = AVURLAsset(url: Store.videoFolder.appendingPathComponent(fileName))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            try? FileManager.default.removeItem(at: asset.url)
            throw AppError.noVideo
        }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let duration = try await asset.load(.duration).seconds
        var date = Date()
        if let item = try await asset.load(.creationDate), let d = try await item.load(.dateValue) { date = d }
        let upright = size.applying(transform)
        let format = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "vi_VN"))
        return Session(title: "Buổi " + date.formatted(format), date: date, videoFile: fileName, duration: duration,
                       videoWidth: abs(upright.width), videoHeight: abs(upright.height))
    }
}
