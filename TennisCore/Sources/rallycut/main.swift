import Foundation
import TennisCore

// Thử phần cắt pha trên máy tính:
//   ffmpeg -i tran.mp4 -vn -ac 1 -ar 16000 -f f32le - | swift run -c release rallycut
var detector = AudioHitDetector(sampleRate: 16000)
var count = 0
var rest = Data()
while true {
    let chunk = FileHandle.standardInput.readData(ofLength: 1 << 20)
    if chunk.isEmpty { break }
    rest.append(chunk)
    let n = rest.count / 4
    var samples = [Float](repeating: 0, count: n)
    _ = samples.withUnsafeMutableBytes { rest.copyBytes(to: $0, count: n * 4) }
    detector.append(samples)
    count += n
    rest = Data(rest.suffix(rest.count - n * 4))
}
let duration = Double(count) / 16000
let hits = detector.finish()
let rallies = RallySegmenter().segment(hits: hits, duration: duration)
print("Thời lượng \(Int(duration)) s, \(hits.count) tiếng va, \(rallies.count) pha")
for (i, r) in rallies.enumerated() {
    print(String(format: "%3d  %8.1f -> %8.1f  (%d tiếng)", i + 1, r.start, r.end, r.hits.count))
}
