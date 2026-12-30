import Foundation

/// Một tiếng va chạm ngắn (vợt chạm bóng, đôi khi là bóng nảy).
public struct Hit: Codable, Hashable, Sendable {
    public var time: Double
    /// Độ nổi so với nền, tính bằng dB.
    public var strength: Double
    public init(time: Double, strength: Double) {
        self.time = time
        self.strength = strength
    }
}

/// Tìm tiếng đánh bóng trong âm thanh mono. Nạp dần từng khối bằng `append`, xong gọi `finish`.
public struct AudioHitDetector {
    public struct Settings: Sendable {
        /// Tiếng va phải nổi hơn nền bao nhiêu dB.
        public var threshold = 12.0
        /// Năng lượng phải tăng ít nhất chừng này trong 15 ms (loại tiếng nói, gió).
        public var minRise = 8.0
        /// Sau 80 ms phải tụt ít nhất chừng này (loại tiếng kéo dài).
        public var minDecay = 6.0
        public var refractory = 0.25
        public init() {}
    }

    static let frameDuration = 0.005
    private let settings: Settings
    private let frameLength: Int
    private let sampleRate: Double
    private var highPass: Biquad
    private var lowPass: Biquad
    private var energy = 0.0
    private var filled = 0
    private var envelope: [Float] = []
    /// Số khung đã bỏ ở đầu khi nghe lâu.
    private var dropped = 0

    public init(sampleRate: Double, settings: Settings = Settings()) {
        self.settings = settings
        self.sampleRate = sampleRate
        frameLength = max(1, Int(sampleRate * Self.frameDuration))
        highPass = Biquad(highPass: 1200, sampleRate: sampleRate)
        lowPass = Biquad(lowPass: min(6000, sampleRate * 0.45), sampleRate: sampleRate)
    }

    public mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        for sample in samples {
            let y = lowPass.process(highPass.process(Double(sample)))
            energy += y * y
            filled += 1
            if filled == frameLength {
                envelope.append(Float(10 * log10(energy / Double(frameLength) + 1e-10)))
                energy = 0
                filled = 0
            }
        }
    }

    public mutating func append(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { append($0) }
    }

    /// Chỉ giữ `seconds` giây cuối, để nghe cả trận mà mỗi lần tính vẫn nhanh.
    public mutating func keep(last seconds: Double) {
        let block = max(1, Int(0.5 / (Double(frameLength) / sampleRate)))
        let extra = (envelope.count - Int(seconds * sampleRate / Double(frameLength))) / block * block
        if extra > 0 { envelope.removeFirst(extra); dropped += extra }
    }

    public func finish() -> [Hit] {
        let env = envelope
        guard env.count > 40 else { return [] }
        let frame = Double(frameLength) / sampleRate

        // Nền: trung vị từng khối 0,5 s, rồi lấy trung vị của 5 khối quanh đó.
        let block = max(1, Int(0.5 / frame))
        let medians: [Float] = stride(from: 0, to: env.count, by: block).map { s in
            let slice = env[s..<min(s + block, env.count)].sorted()
            return slice[slice.count / 2]
        }
        let floors: [Float] = medians.indices.map { i in
            let near = medians[max(0, i - 2)...min(medians.count - 1, i + 2)].sorted()
            return near[near.count / 2]
        }

        var hits: [Hit] = []
        let decayFrames = max(1, Int(0.08 / frame))
        let refractoryFrames = Int(settings.refractory / frame)
        var i = 3
        while i < env.count {
            let above = Double(env[i] - floors[i / block])
            guard above >= settings.threshold, Double(env[i] - env[i - 3]) >= settings.minRise else {
                i += 1
                continue
            }
            // Lấy đỉnh trong 20 ms kế tiếp.
            var peak = i
            for j in i..<min(i + 4, env.count) where env[j] > env[peak] { peak = j }
            let after = min(peak + decayFrames, env.count - 1)
            if Double(env[peak] - env[after]) >= settings.minDecay {
                hits.append(Hit(time: Double(i + dropped) * frame, strength: Double(env[peak] - floors[peak / block])))
                i += max(1, refractoryFrames)
            } else {
                i = peak + 1
            }
        }
        return hits
    }
}

struct Biquad {
    private var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var z1 = 0.0, z2 = 0.0

    init(highPass f: Double, sampleRate: Double) {
        let w = 2 * Double.pi * f / sampleRate, c = cos(w), alpha = sin(w) / 2.0.squareRoot(), a0 = 1 + alpha
        b0 = (1 + c) / 2 / a0; b1 = -(1 + c) / a0; b2 = b0
        a1 = -2 * c / a0; a2 = (1 - alpha) / a0
    }

    init(lowPass f: Double, sampleRate: Double) {
        let w = 2 * Double.pi * f / sampleRate, c = cos(w), alpha = sin(w) / 2.0.squareRoot(), a0 = 1 + alpha
        b0 = (1 - c) / 2 / a0; b1 = (1 - c) / a0; b2 = b0
        a1 = -2 * c / a0; a2 = (1 - alpha) / a0
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}
