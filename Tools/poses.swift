// Chạy trên máy Mac của GitHub: nhận tư thế quanh các mốc thời gian cho trước, bằng đúng bộ nhận của app (Vision).
// Máy ảo iOS không chạy được Vision nên phải thử cách này.
// Dùng: poses video.mp4 moc.txt ket-qua.txt so-giay-toi-da
import AVFoundation
import Vision

let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let times = try String(contentsOfFile: a[2], encoding: .utf8).split(separator: "\n").compactMap { Double($0) }
let limit = Double(a[4])!, began = Date()
let names: [VNHumanBodyPoseObservation.JointName] = [.leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist,
                                                     .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
func size(_ p: [VNHumanBodyPoseObservation.JointName: VNRecognizedPoint]) -> Double {
    let ys = p.values.filter { $0.confidence > 0.3 }.map(\.location.y)
    return (ys.max() ?? 0) - (ys.min() ?? 0)
}
let track = try await asset.loadTracks(withMediaType: .video)[0]
let request = VNDetectHumanBodyPoseRequest()
var out = "", frames = 0
for t in times where Date().timeIntervalSince(began) < limit {
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, t - 0.6), preferredTimescale: 600), end: CMTime(seconds: t + 0.75, preferredTimescale: 600))
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
    reader.add(output)
    guard reader.startReading() else { continue }
    var last = -1.0
    while let buffer = output.copyNextSampleBuffer() {
        let now = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        guard now - last > 0.03 else { continue }
        last = now
        autoreleasepool {
            do { try VNImageRequestHandler(cmSampleBuffer: buffer, orientation: .up, options: [:]).perform([request]) } catch { print("lỗi", error); exit(1) }
            frames += 1
            // Chỉ giữ hai người to nhất trong hình: người đứng gần máy.
            let bodies = (request.results ?? []).compactMap { try? $0.recognizedPoints(.all) }.sorted { size($0) > size($1) }.prefix(2)
            for p in bodies {
                // mốc, thời điểm, rồi x y độ-chắc của 12 khớp (0...1, gốc trên trái)
                out += String(format: "%.3f %.4f", t, now) + names.map { n in
                    p[n].map { String(format: " %.4f %.4f %.2f", $0.location.x, 1 - $0.location.y, $0.confidence) } ?? " 0 0 0"
                }.joined() + "\n"
            }
        }
    }
}
try out.write(toFile: a[3], atomically: true, encoding: .utf8)
print(a[1], times.count, "mốc", frames, "khung", String(format: "%.1f ms mỗi khung", Date().timeIntervalSince(began) * 1000 / Double(max(1, frames))))
