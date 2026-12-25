import AVFoundation
import Accelerate

/// 按 100 ms 分块读取缓存，不在实时音频线程上解码或扫描。
struct ChapterProfile: Sendable {
    private(set) var gain: Float = 1
    private(set) var gaps: [Range<Int64>] = []
    private var quietSince: Int64?
    private var energy: Double = 0
    private var voiced = 0

    mutating func append(at ms: Int64, peak: Float, rms: Float, trim: Bool, normalize: Bool) {
        if peak < 0.002 {
            if quietSince == nil { quietSince = ms }
            return
        }
        if trim, let start = quietSince, ms - start >= 2000 {
            gaps.append((start + 300)..<(ms - 300))
        }
        quietSince = nil
        if normalize && rms > 0.005 {
            energy += Double(rms * rms)
            voiced += 1
            gain = max(0.3, min(1, 0.10 / Float(sqrt(energy / Double(voiced)))))
        }
    }

    func skipTarget(at ms: Int64) -> Int64? {
        guard let gap = gaps.first(where: { $0.contains(ms) }), gap.upperBound - ms > 250 else { return nil }
        return gap.upperBound
    }

    static func measure(_ url: URL, normalize: Bool, trim: Bool) throws -> Self {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = format.sampleRate
        guard (8000...192000).contains(rate), file.length > 0, file.length <= Int64(rate * 14400),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var result = Self()
        while file.framePosition < file.length {
            try Task.checkCancellation()
            let ms = Int64(Double(file.framePosition) * 1000 / rate)
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData else { break }
            var peak: Float = 0
            var rms: Float = 0
            for channel in 0..<Int(format.channelCount) {
                var p: Float = 0
                var r: Float = 0
                vDSP_maxmgv(samples[channel], 1, &p, vDSP_Length(buffer.frameLength))
                vDSP_rmsqv(samples[channel], 1, &r, vDSP_Length(buffer.frameLength))
                peak = max(peak, p)
                rms = max(rms, r)
            }
            result.append(at: ms, peak: peak, rms: rms, trim: trim, normalize: normalize)
        }
        return result
    }
}
