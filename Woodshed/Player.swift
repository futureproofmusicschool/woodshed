import Accelerate
import AVFoundation

enum Analysis {
    struct Result { var duration: Double; var tempo: Tempo.Result? }

    static func run(_ url: URL) throws -> Result {
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        let tempo = duration <= Tempo.maxSeconds ? ((try? Tempo.analyze(url)) ?? nil) : nil
        return Result(duration: duration, tempo: tempo)
    }
}

/// DJ-style filter knob: 0.5 is open, left sweeps a low-pass down, right sweeps a high-pass up.
/// Same curve as the Futureproof Player.
enum Filter {
    static let deadZone = 0.03
    static func cutoffs(_ v: Double) -> (lowPass: Double, highPass: Double) {
        let open = (lowPass: 20000.0, highPass: 15.0)
        if abs(v - 0.5) < deadZone { return open }
        if v < 0.5 {
            let t = (0.5 - deadZone - v) / (0.5 - deadZone)
            return (20000 * pow(60.0 / 20000, max(0, t)), open.highPass)
        }
        let t = (v - 0.5 - deadZone) / (0.5 - deadZone)
        return (open.lowPass, 15 * pow(8000.0 / 15, max(0, t)))
    }

    static func label(_ v: Double) -> String {
        let c = cutoffs(v)
        func hz(_ f: Double) -> String { f >= 1000 ? String(format: "%.1f kHz", f / 1000) : "\(Int(f)) Hz" }
        if c.lowPass < 20000 { return "Low-pass \(hz(c.lowPass)): only the lows" }
        if c.highPass > 15 { return "High-pass \(hz(c.highPass)): low end removed" }
        return "Open"
    }
}

/// Whole-song or seamless loop playback, with speed (pitch held) and the filter.
@MainActor final class Player: ObservableObject {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let stretch = AVAudioUnitTimePitch()
    /// Bands 0-1: low-pass, 2-3: high-pass. Two of each in series for a 24 dB/octave slope.
    private let eq = AVAudioUnitEQ(numberOfBands: 4)

    private var buffer: AVAudioPCMBuffer?
    private(set) var sampleRate: Double = 44100
    private(set) var totalFrames: AVAudioFramePosition = 0
    var duration: Double { Double(totalFrames) / sampleRate }

    /// Peak level per channel, 100 per second, scaled so the loudest is 1. Mono files fill both.
    @Published private(set) var peaksL: [Float] = []
    @Published private(set) var peaksR: [Float] = []
    @Published private(set) var isPlaying = false
    @Published private(set) var loop: ClosedRange<Double>?
    @Published private(set) var loopOn = false
    /// Bumped on every jump, so paused views redraw.
    @Published private(set) var moves = 0
    @Published var speed: Double = 1 { didSet { stretch.rate = Float(speed) } }
    @Published var filter: Double = 0.5 { didSet { applyFilter() } }

    private var startFrame: AVAudioFramePosition = 0
    private var partialFrames: AVAudioFramePosition = 0
    private var looping: (start: AVAudioFramePosition, length: AVAudioFramePosition)?
    private var heldFrame: AVAudioFramePosition = 0
    private var generation = 0
    /// Set when stopped with the loop on: the playhead (and the view) stays where it is, and the
    /// next play starts from the top of the loop. Any jump clears it.
    private var playFromLoopStart = false

    init() {
        engine.attach(node)
        engine.attach(stretch)
        engine.attach(eq)
        for (i, band) in eq.bands.enumerated() {
            band.filterType = i < 2 ? .lowPass : .highPass
            band.frequency = i < 2 ? 20000 : 15
            band.bypass = true
        }
    }

    func load(_ url: URL) throws {
        halt()
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length) + 4096) else {
            throw FetchError.message("Not enough memory to open this song.")
        }
        try file.read(into: buf)
        engine.stop()
        engine.connect(node, to: stretch, format: fmt)
        engine.connect(stretch, to: eq, format: fmt)
        engine.connect(eq, to: engine.mainMixerNode, format: fmt)
        engine.prepare()
        try engine.start()
        buffer = buf
        sampleRate = fmt.sampleRate
        totalFrames = AVAudioFramePosition(buf.frameLength)
        (peaksL, peaksR) = Self.peaks(buf)
        heldFrame = 0
        loop = nil
        loopOn = false
        looping = nil
        playFromLoopStart = false
        moves += 1
    }

    // MARK: Where we are

    var time: Double { Double(currentFrame()) / sampleRate }

    private func currentFrame() -> AVAudioFramePosition {
        guard isPlaying, let nt = node.lastRenderTime, nt.isSampleTimeValid, let pt = node.playerTime(forNodeTime: nt) else { return heldFrame }
        let played = max(0, pt.sampleTime)
        if let l = looping {
            if played < partialFrames { return startFrame + played }
            return l.start + (played - partialFrames) % max(1, l.length)
        }
        return min(totalFrames, startFrame + played)
    }

    private func frame(_ t: Double) -> AVAudioFramePosition {
        max(0, min(totalFrames, AVAudioFramePosition(t * sampleRate)))
    }

    // MARK: Transport

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard buffer != nil, !isPlaying else { return }
        if playFromLoopStart, loopOn, let loop { heldFrame = frame(loop.lowerBound) }
        playFromLoopStart = false
        if heldFrame >= totalFrames - 1 { heldFrame = 0 }
        if !engine.isRunning { try? engine.start() }
        schedule(from: heldFrame)
        isPlaying = true
        node.play()
    }

    func pause() {
        guard isPlaying else { return }
        heldFrame = currentFrame()
        halt()
        if loopOn, loop != nil { playFromLoopStart = true }
        moves += 1
    }

    private func halt() {
        generation += 1
        node.stop()
        isPlaying = false
    }

    /// Jumping never changes the loop. Before an active loop, playback runs into it and then loops;
    /// after it, playback runs on to the end of the song, as in Ableton Live.
    func seek(_ t: Double) {
        playFromLoopStart = false
        restart(at: frame(t))
    }

    func setLoop(_ range: ClosedRange<Double>?, on: Bool = true) {
        guard let range, range.upperBound - range.lowerBound > 0.05 else {
            loop = nil; loopOn = false; restart(at: currentFrame()); return
        }
        let r = max(0, range.lowerBound)...min(duration, range.upperBound)
        loop = r
        loopOn = on
        let now = currentFrame()
        // Stopped: leave the playhead (and so the view) alone while the loop is set or adjusted;
        // the next play starts from the top of the loop.
        if !isPlaying {
            if on { playFromLoopStart = true }
            moves += 1
            return
        }
        restart(at: on && !r.contains(Double(now) / sampleRate) ? frame(r.lowerBound) : now)
    }

    func setLoopOn(_ on: Bool) {
        guard loop != nil, on != loopOn else { return }
        setLoop(loop, on: on)
    }

    func toLoopStart() { playFromLoopStart = false; restart(at: loopOn ? frame(loop?.lowerBound ?? 0) : 0) }

    private func restart(at f: AVAudioFramePosition) {
        if isPlaying {
            generation += 1
            node.stop()
            schedule(from: f)
            node.play()
        } else {
            heldFrame = f
        }
        moves += 1
    }

    private func schedule(from start: AVAudioFramePosition) {
        guard let buffer else { return }
        generation += 1
        let g = generation
        let f = max(0, min(start, totalFrames - 1))
        if loopOn, let loop {
            let a = frame(loop.lowerBound), b = frame(loop.upperBound)
            // Past the loop there's nothing to loop: fall through and play on to the end.
            if b - a > 64, f < b {
                // From anywhere before the loop's end, play up to it once, then loop from its start.
                if f != a { node.scheduleBuffer(slice(buffer, f, b - f, fadeIn: false, fadeOut: true)) }
                node.scheduleBuffer(slice(buffer, a, b - a, fadeIn: true, fadeOut: true), at: nil, options: .loops)
                startFrame = f
                partialFrames = f != a ? b - f : 0
                looping = (a, b - a)
                heldFrame = f
                return
            }
        }
        looping = nil
        startFrame = f
        partialFrames = 0
        heldFrame = f
        node.scheduleBuffer(slice(buffer, f, totalFrames - f, fadeIn: false, fadeOut: false), at: nil, options: [],
                            completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == g else { return }
                self.isPlaying = false
                self.heldFrame = 0
                self.moves += 1
            }
        }
    }

    /// A copy of part of the song. Loop copies get 3 ms fades at the ends so the wrap never clicks.
    private func slice(_ src: AVAudioPCMBuffer, _ from: AVAudioFramePosition, _ count: AVAudioFramePosition, fadeIn: Bool, fadeOut: Bool) -> AVAudioPCMBuffer {
        let n = Int(max(1, count))
        let out = AVAudioPCMBuffer(pcmFormat: src.format, frameCapacity: AVAudioFrameCount(n))!
        out.frameLength = AVAudioFrameCount(n)
        let fade = min(n / 4, Int(sampleRate * 0.003))
        for ch in 0..<Int(src.format.channelCount) {
            let d = out.floatChannelData![ch]
            memcpy(d, src.floatChannelData![ch] + Int(from), n * MemoryLayout<Float>.size)
            guard fade > 1 else { continue }
            for i in 0..<fade {
                let gain = Float(i) / Float(fade)
                if fadeIn { d[i] *= gain }
                if fadeOut { d[n - 1 - i] *= gain }
            }
        }
        return out
    }

    private func applyFilter() {
        let c = Filter.cutoffs(filter)
        for i in 0..<2 { eq.bands[i].frequency = Float(c.lowPass); eq.bands[i].bypass = c.lowPass >= 19999 }
        for i in 2..<4 { eq.bands[i].frequency = Float(c.highPass); eq.bands[i].bypass = c.highPass <= 15.01 }
    }

    private static func peaks(_ buf: AVAudioPCMBuffer) -> ([Float], [Float]) {
        let n = Int(buf.frameLength), step = max(1, Int(buf.format.sampleRate / 100))
        let count = (n + step - 1) / step
        guard let data = buf.floatChannelData else { return ([], []) }
        func channel(_ ch: Int) -> [Float] {
            var out = [Float](repeating: 0, count: count)
            for i in 0..<count {
                let s = i * step, len = min(step, n - s)
                vDSP_maxmgv(data[ch] + s, 1, &out[i], vDSP_Length(len))
            }
            return out
        }
        let l = channel(0), r = buf.format.channelCount > 1 ? channel(1) : l
        var top: Float = 0, tr: Float = 0
        vDSP_maxv(l, 1, &top, vDSP_Length(count))
        vDSP_maxv(r, 1, &tr, vDSP_Length(count))
        top = max(top, tr)
        guard top > 0 else { return (l, r) }
        var k = 1 / top
        var nl = l, nr = r
        vDSP_vsmul(l, 1, &k, &nl, 1, vDSP_Length(count))
        vDSP_vsmul(r, 1, &k, &nr, 1, vDSP_Length(count))
        return (nl, nr)
    }
}
