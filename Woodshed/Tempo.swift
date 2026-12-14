import AVFoundation
import Accelerate

/// Finds a track's tempo and where its beats fall. Our own code on Apple's Accelerate maths,
/// so there is no third-party licence involved. Assumes one steady tempo, which is why files
/// longer than `maxSeconds` (mixes, live sets) are never analysed.
enum Tempo {
    struct Result: Equatable {
        var bpm: Double
        /// Seconds from the start of the file to a beat (0 ..< one beat).
        var offset: Double
        /// How far the beat stands out of the background. Below `minConfidence` is a guess.
        var confidence: Double
    }

    static let maxSeconds = 600.0
    static let minConfidence = 1.6
    static let range = 60.0...200.0

    /// Bars are four beats.
    static func barSeconds(bpm: Double, bars: Int) -> Double { Double(bars) * 4 * 60 / bpm }

    /// The beat nearest `seconds`, never before the start of the file.
    static func nearestBeat(to seconds: Double, bpm: Double, offset: Double) -> Double {
        let period = 60 / bpm
        var k = ((seconds - offset) / period).rounded()
        if offset + k * period < 0 { k += 1 }
        return offset + k * period
    }

    static func analyze(_ url: URL) throws -> Result? {
        let (env, rate) = try onsetEnvelope(url)
        return estimate(env, rate: rate)
    }

    // MARK: Onset envelope

    /// Spectral flux: how much new energy arrives in each short frame. Peaks on drum hits and
    /// note starts. Returns the curve and how many values it has per second.
    static func onsetEnvelope(_ url: URL, interval: ClosedRange<Double>? = nil) throws -> (env: [Float], rate: Double) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let sr = format.sampleRate
        let hop = sr > 50000 ? 512 : 256, size = hop * 4, half = size / 2
        if let interval { file.framePosition = Int64(interval.lowerBound * sr) }
        let end = min(file.length, interval.map { Int64($0.upperBound * sr) } ?? file.length)
        let chunk: AVAudioFrameCount = 32768
        guard file.length > Int64(size * 8), let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              let setup = vDSP_create_fftsetup(vDSP_Length(log2(Double(size))), FFTRadix(kFFTRadix2)) else { return ([], sr / Double(hop)) }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        var pending = [Float](), frame = [Float](repeating: 0, count: size)
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        var mag = [Float](repeating: 0, count: half), prev = [Float](repeating: 0, count: half)
        var env = [Float]()
        env.reserveCapacity(max(0, Int(end - file.framePosition)) / hop + 1)
        var mono = [Float](repeating: 0, count: Int(chunk))
        let chans = Int(format.channelCount)

        while file.framePosition < end {
            try Task.checkCancellation()
            try file.read(into: buf, frameCount: AVAudioFrameCount(min(Int64(chunk), end - file.framePosition)))
            let n = Int(buf.frameLength)
            guard n > 0, let ch = buf.floatChannelData else { break }
            mono.withUnsafeMutableBufferPointer { m in
                memcpy(m.baseAddress!, ch[0], n * 4)
                if chans > 1 {
                    vDSP_vadd(m.baseAddress!, 1, ch[1], 1, m.baseAddress!, 1, vDSP_Length(n))
                    var h: Float = 0.5
                    vDSP_vsmul(m.baseAddress!, 1, &h, m.baseAddress!, 1, vDSP_Length(n))
                }
            }
            pending.append(contentsOf: mono[0..<n])
            var at = 0
            while pending.count - at >= size {
                pending.withUnsafeBufferPointer { p in
                    vDSP_vmul(p.baseAddress! + at, 1, window, 1, &frame, 1, vDSP_Length(size))
                }
                re.withUnsafeMutableBufferPointer { rp in
                    im.withUnsafeMutableBufferPointer { ip in
                        var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                        frame.withUnsafeBufferPointer { fp in
                            fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                            }
                        }
                        vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2(Double(size))), FFTDirection(FFT_FORWARD))
                        vDSP_zvabs(&split, 1, &mag, 1, vDSP_Length(half))
                    }
                }
                // Compress, so a quiet hi-hat counts as well as a loud kick.
                var flux: Float = 0
                for i in 1..<half {
                    let v = log1pf(mag[i] * 0.05)
                    let d = v - prev[i]
                    if d > 0 { flux += d }
                    prev[i] = v
                }
                env.append(flux)
                at += hop
            }
            if at > 0 { pending.removeFirst(at) }
        }

        // Take away the slow-moving average, keep what pokes above it.
        let rate = sr / Double(hop)
        let w = max(1, Int(rate * 0.4))
        var out = [Float](repeating: 0, count: env.count)
        var sum: Float = 0
        var lo = 0, hi = 0
        for i in 0..<env.count {
            let a = max(0, i - w), b = min(env.count, i + w + 1)
            while hi < b { sum += env[hi]; hi += 1 }
            while lo < a { sum -= env[lo]; lo += 1 }
            out[i] = max(0, env[i] - sum / Float(b - a))
        }
        return (out, rate)
    }

    /// Local attacks only. No quantization or assumptions about the tempo.
    static func transients(_ url: URL, around time: Double) async throws -> [Double] {
        let start = max(0, time - 8)
        let (flux, rate) = try onsetEnvelope(url, interval: start...(time + 8))
        guard flux.count > 4 else { return [] }
        // Ignore the first FFT frame (a cold start looks like an attack).
        let radius = max(1, Int(0.055 * rate))
        let context = max(radius, Int(0.35 * rate))
        var times: [Double] = []
        for i in 2..<(flux.count - 1) where flux[i] > 0 && flux[i] > flux[i-1] && flux[i] >= flux[i+1] {
            let nearby = flux[max(1, i-radius)...min(flux.count-1, i+radius)]
            guard nearby.firstIndex(of: nearby.max()!) == i else { continue }
            let local = flux[max(1, i-context)...min(flux.count-1, i+context)]
            let mean = local.reduce(0, +) / Float(local.count)
            guard flux[i] > max(0.01, 3 * mean) else { continue }
            // A frame spans four hops. Aim just ahead of the attack so it isn't doubled.
            times.append(start + Double(i + 1) / rate)
        }
        return times
    }

    // MARK: Tempo and phase

    /// Wraps the curve round a candidate beat length and adds it up. At the right tempo every
    /// beat lands in the same place and one sharp peak stands up; at a wrong one it smears.
    /// Returns the peak, where it is (0..<1 of a beat), and the average level.
    private static func fold(_ env: [Float], rate: Double, bpm: Double, bins: Int = 48) -> (peak: Double, phase: Double, mean: Double) {
        let period = rate * 60 / bpm
        var h = [Float](repeating: 0, count: bins)
        let scale = Double(bins) / period
        for i in 0..<env.count where env[i] > 0 {
            let x = Double(i) * scale
            let f = x - Double(bins) * (x / Double(bins)).rounded(.down)
            let b = min(bins - 1, Int(f)), t = Float(f - Double(b))
            h[b] += env[i] * (1 - t)
            h[(b + 1) % bins] += env[i] * t
        }
        var best = 0
        for b in 1..<bins where h[b] > h[best] { best = b }
        let l = Double(h[(best + bins - 1) % bins]), c = Double(h[best]), r = Double(h[(best + 1) % bins])
        let denom = l - 2 * c + r
        let shift = denom < 0 ? max(-0.5, min(0.5, 0.5 * (l - r) / denom)) : 0
        var total: Float = 0
        vDSP_sve(h, 1, &total, vDSP_Length(bins))
        var phase = (Double(best) + shift) / Double(bins)
        if phase < 0 { phase += 1 }
        return (c, phase, Double(total) / Double(bins))
    }

    static func estimate(_ env: [Float], rate: Double) -> Result? {
        guard env.count > Int(rate * 8) else { return nil }

        // Rough tempo: how well the curve lines up with itself one, two, three and four beats on.
        let maxLag = min(env.count / 2, Int(rate * 60 / range.lowerBound * 4) + 2)
        var ac = [Float](repeating: 0, count: maxLag + 1)
        env.withUnsafeBufferPointer { p in
            for lag in 1...maxLag {
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &ac[lag], vDSP_Length(env.count - lag))
                ac[lag] /= Float(env.count - lag)
            }
        }
        func acAt(_ x: Double) -> Double {
            let i = Int(x)
            guard i + 1 <= maxLag, i >= 1 else { return 0 }
            let t = x - Double(i)
            return Double(ac[i]) * (1 - t) + Double(ac[i + 1]) * t
        }
        var coarse = 120.0, coarseScore = -1.0
        var b = range.lowerBound
        while b <= range.upperBound {
            let lag = rate * 60 / b
            var s = 0.0
            for m in 1...4 { s += acAt(lag * Double(m)) }
            // Half and double tempo score alike; lean toward the middle of the dance range.
            let octaves = log2(b / 120)
            s *= exp(-0.5 * (octaves / 0.55) * (octaves / 0.55))
            if s > coarseScore { coarseScore = s; coarse = b }
            b += 0.25
        }

        // Fine tempo: fold the whole track, in ever smaller steps.
        func search(_ centre: Double, _ span: Double, _ step: Double) -> Double {
            var best = centre, bestPeak = -1.0
            var x = centre - span
            while x <= centre + span {
                let p = fold(env, rate: rate, bpm: x).peak
                if p > bestPeak { bestPeak = p; best = x }
                x += step
            }
            return best
        }
        var bpm = search(coarse, 2.5, 0.05)
        bpm = search(bpm, 0.06, 0.005)
        bpm = search(bpm, 0.006, 0.0005)

        // Produced music sits on a whole number far more often than not. Take it when it fits.
        let whole = bpm.rounded()
        if abs(bpm - whole) < 0.08, fold(env, rate: rate, bpm: whole).peak >= 0.93 * fold(env, rate: rate, bpm: bpm).peak { bpm = whole }

        let f = fold(env, rate: rate, bpm: bpm)
        guard f.mean > 0 else { return nil }
        // A value is stamped with the start of its analysis frame, and a hit shows up when it
        // reaches the middle, two steps later. Then nudge the beat a few milliseconds early, so
        // a loop never starts after the hit.
        let period = 60 / bpm
        var offset = f.phase * period + 2 / rate - 0.004
        offset -= period * (offset / period).rounded(.down)
        return Result(bpm: bpm, offset: offset, confidence: f.peak / f.mean)
    }
}
