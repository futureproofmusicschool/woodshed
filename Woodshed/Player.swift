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

    // The original is the transport clock. All sources share a mixer before stretch and EQ.
    private let mixer = AVAudioMixerNode()
    private let parts = StemRenderer.parts.map { _ in AVAudioPlayerNode() }
    private var files: [AVAudioFile] = []
    private var scheduledParts = false
    @Published private(set) var hasStems = false
    private var nodes: [AVAudioPlayerNode] { [node] + (hasStems ? parts : []) }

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
    @Published private(set) var editingEnd = false
    // Player time keeps counting across buffer swaps. Map each repetition back to
    // the actual tail and head, even when an edit changes the preview length.
    private struct Join {
        let start, end, tail, head: AVAudioFramePosition
        var offset: AVAudioFramePosition = 0
        var length: AVAudioFramePosition { tail + head }

        func sourceFrame(_ played: AVAudioFramePosition) -> AVAudioFramePosition {
            let phase = (played - offset) % length
            return phase < tail ? end - tail + phase : start + phase - tail
        }
    }

    @Published private var join: Join?
    private var nextJoin: Join?
    var previewing: Bool { join != nil }
    @Published private(set) var scanning = false
    @Published private(set) var attacks: [Double] = []
    @Published private(set) var endError: String?
    private var analysisTask: Task<Void, Never>?
    private var analyzedEnd: Double?

    init() {
        engine.attach(node)
        engine.attach(mixer)
        for part in parts { engine.attach(part) }
        engine.attach(stretch)
        engine.attach(eq)
        for (i, band) in eq.bands.enumerated() {
            band.filterType = i < 2 ? .lowPass : .highPass
            band.frequency = i < 2 ? 20000 : 15
            band.bypass = true
        }
    }

    func load(_ url: URL) throws {
        finishEditingEnd()
        halt()
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length) + 4096) else {
            throw FetchError.message("Not enough memory to open this song.")
        }
        try file.read(into: buf)
        engine.stop()
        for (bus, source) in ([node] + parts).enumerated() {
            engine.connect(source, to: mixer, fromBus: 0, toBus: AVAudioNodeBus(bus), format: fmt)
        }
        engine.connect(mixer, to: stretch, format: fmt)
        engine.connect(stretch, to: eq, format: fmt)
        engine.connect(eq, to: engine.mainMixerNode, format: fmt)
        engine.prepare()
        try engine.start()
        files = [file]
        hasStems = false
        scheduledParts = false
        node.volume = 1
        sampleRate = fmt.sampleRate
        totalFrames = AVAudioFramePosition(buf.frameLength)
        (peaksL, peaksR) = Self.peaks(buf)
        heldFrame = 0
        loop = nil
        loopOn = false
        looping = nil
        moves += 1
    }

    func loadStems(_ folder: URL, muted: Set<Stem>) throws {
        guard let original = files.first else { return }
        let stems = try StemRenderer.parts.map { name in
            let file = try AVAudioFile(forReading: folder.appendingPathComponent(name + ".caf"))
            guard file.processingFormat == original.processingFormat, file.length == totalFrames else {
                throw FetchError.message("Saved stems no longer match this track.")
            }
            return file
        }
        files = [original] + stems
        hasStems = true
        setMuted(muted)
    }

    func setMuted(_ muted: Set<Stem>) {
        guard hasStems else { return }
        let original = muted.isEmpty
        node.volume = original ? 1 : 0
        parts[0].volume = original ? 0 : 1
        for (part, stem) in zip(parts.dropFirst(), Stem.allCases) {
            part.volume = original || muted.contains(stem) ? 0 : 1
        }
        // A split may finish mid-song. Keep that playback untouched until the first mute.
        if isPlaying && !scheduledParts && !original {
            if previewing { pause(); toggleJoin() } else { restart(at: currentFrame()) }
        }
    }

    // MARK: Where we are

    var time: Double { Double(currentFrame()) / sampleRate }

    private var elapsedFrames: AVAudioFramePosition {
        guard let nt = node.lastRenderTime, nt.isSampleTimeValid,
              let pt = node.playerTime(forNodeTime: nt) else { return 0 }
        return max(0, pt.sampleTime)
    }

    private func activeJoin(at played: AVAudioFramePosition) -> Join? {
        if let nextJoin, played >= nextJoin.offset { return nextJoin }
        return join
    }

    private func currentFrame() -> AVAudioFramePosition {
        guard isPlaying else { return heldFrame }
        let played = elapsedFrames
        if let active = activeJoin(at: played) { return active.sourceFrame(played) }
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
        guard !files.isEmpty, !isPlaying else { return }
        if heldFrame >= totalFrames - 1 { heldFrame = 0 }
        if !engine.isRunning { try? engine.start() }
        schedule(from: heldFrame)
        isPlaying = true
        startNodes()
    }

    func pause() {
        guard isPlaying else { return }
        if !previewing { heldFrame = currentFrame() }
        halt()
        moves += 1
    }

    private func halt() {
        join = nil
        nextJoin = nil
        generation += 1
        nodes.forEach { $0.stop() }
        isPlaying = false
    }

    /// Jumping never changes the loop. Before an active loop, playback runs into it and then loops;
    /// after it, playback runs on to the end of the song, as in Ableton Live.
    func seek(_ t: Double) {
        finishEditingEnd()
        restart(at: frame(t))
    }

    func setLoop(_ range: ClosedRange<Double>?, on: Bool = true) {
        guard let range else {
            finishEditingEnd()
            loop = nil; loopOn = false; restart(at: currentFrame()); return
        }
        let start = max(0, range.lowerBound), end = min(duration, range.upperBound)
        guard end - start >= 0.05 - 1e-9 else { return }
        if start != loop?.lowerBound { finishEditingEnd() }
        let r = start...end
        loop = r
        if editingEnd { findAttacks() }
        loopOn = on
        if previewing {
            scheduleJoin(r)
            return
        }
        let now = currentFrame()
        // Stopped: leave the playhead (and so the view) alone while the loop is set or adjusted.
        // Play carries on from the playhead: into the loop from before it, on to the end from after it.
        if !isPlaying {
            moves += 1
            return
        }
        restart(at: on && !r.contains(Double(now) / sampleRate) ? frame(r.lowerBound) : now)
    }

    func setLoopOn(_ on: Bool) {
        guard loop != nil, on != loopOn else { return }
        setLoop(loop, on: on)
    }

    func toLoopStart() {
        finishEditingEnd()
        restart(at: loopOn ? frame(loop?.lowerBound ?? 0) : 0)
    }

    // MARK: Fine-tuning the loop end

    func toggleEndEditor() {
        if editingEnd { finishEditingEnd() }
        else if loop != nil { editingEnd = true; findAttacks() }
    }

    func finishEditingEnd() {
        guard editingEnd else { return }
        if previewing { pause() }
        editingEnd = false
        analysisTask?.cancel()
        scanning = false
        analyzedEnd = nil
        attacks = []
        endError = nil
    }

    private func findAttacks() {
        guard let end = loop?.upperBound, let url = files.first?.url else { return }
        if let analyzedEnd, abs(analyzedEnd - end) < 4 { return }
        analysisTask?.cancel()
        scanning = true
        analyzedEnd = end
        attacks = []
        endError = nil
        analysisTask = Task(priority: .userInitiated) {
            defer { if !Task.isCancelled { scanning = false } }
            do {
                let times = try await Tempo.transients(url, around: end)
                guard !Task.isCancelled else { return }
                attacks = times
            } catch {
                if !Task.isCancelled { endError = "Transient scan failed" }
            }
        }
    }

    func adjacentAttack(forward: Bool) -> Double? {
        guard let loop else { return nil }
        let end = loop.upperBound
        if forward { return attacks.first { $0 > end + 0.003 && $0 <= duration } }
        return attacks.last { $0 < end - 0.003 && $0 > loop.lowerBound + 0.05 }
    }

    func placeEnd(at time: Double) {
        guard editingEnd, let loop, time >= loop.lowerBound + 0.05 else { return }
        setLoop(loop.lowerBound...time, on: loopOn)
    }

    func stepAttack(forward: Bool) {
        if let end = adjacentAttack(forward: forward) { placeEnd(at: end) }
    }

    func toggleJoin() {
        if previewing { pause(); return }
        guard let loop else { return }
        if !editingEnd { toggleEndEditor() }
        if isPlaying { pause() }
        scheduleJoin(loop)
    }

    /// Loop one short tail + head buffer per source. interruptsAtLoop replaces
    /// any pending edit at the next boundary without cutting off the current pass.
    private func scheduleJoin(_ range: ClosedRange<Double>) {
        let a = frame(range.lowerBound), b = frame(range.upperBound)
        var clip = Join(start: a, end: b, tail: min(b - a, frame(2)), head: min(b - a, frame(1.5)))
        guard clip.length > 0 else { return }
        do {
            if !engine.isRunning { try engine.start() }
            let buffers = try files.map { file in
                let buffer = try loopBuffer(file, from: b - clip.tail, count: clip.tail, extra: clip.head)
                let head = try loopBuffer(file, from: a, count: clip.head)
                buffer.frameLength = AVAudioFrameCount(clip.length)
                for ch in 0..<Int(buffer.format.channelCount) {
                    memcpy(buffer.floatChannelData![ch] + Int(clip.tail), head.floatChannelData![ch],
                           Int(clip.head) * MemoryLayout<Float>.size)
                }
                return buffer
            }
            let played = elapsedFrames
            let active = activeJoin(at: played)
            let options: AVAudioPlayerNodeBufferOptions = active == nil ? .loops : [.loops, .interruptsAtLoop]
            for (source, buffer) in zip(nodes, buffers) {
                source.scheduleBuffer(buffer, at: nil, options: options)
            }
            if let active {
                clip.offset = played + active.length - (played - active.offset) % active.length
                join = active
                nextJoin = clip
            } else {
                join = clip
                scheduledParts = hasStems
                isPlaying = true
                startNodes()
            }
        } catch {
            if previewing { pause() }
            endError = "Couldn’t preview this join"
        }
    }

    private func restart(at f: AVAudioFramePosition) {
        if isPlaying {
            generation += 1
            nodes.forEach { $0.stop() }
            schedule(from: f)
            startNodes()
        } else {
            heldFrame = f
        }
        moves += 1
    }

    private func startNodes() {
        guard hasStems else { node.play(); return }
        // A shared host time prevents each play() call starting on a different render quantum.
        let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.04))
        nodes.forEach { $0.play(at: when) }
    }

    private func schedule(from start: AVAudioFramePosition) {
        generation += 1
        let g = generation
        let f = max(0, min(start, totalFrames - 1))
        startFrame = f
        heldFrame = f
        partialFrames = 0
        looping = nil
        scheduledParts = hasStems
        if loopOn, let loop {
            let a = frame(loop.lowerBound), b = frame(loop.upperBound)
            if b - a > 64, f < b {
                do {
                    // Prepare all loops before scheduling any. Only loop audio stays in memory.
                    let loops = try files.map { try loopBuffer($0, from: a, count: b - a) }
                    for (i, source) in nodes.enumerated() {
                        if f != a {
                            source.scheduleSegment(files[i], startingFrame: f, frameCount: AVAudioFrameCount(b - f), at: nil)
                        }
                        source.scheduleBuffer(loops[i], at: nil, options: .loops)
                    }
                    partialFrames = f != a ? b - f : 0
                    looping = (a, b - a)
                    return
                } catch {
                    loopOn = false
                }
            }
        }
        for (i, source) in nodes.enumerated() {
            source.scheduleSegment(files[i], startingFrame: f, frameCount: AVAudioFrameCount(totalFrames - f),
                                   at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                guard i == 0 else { return }
                Task { @MainActor in
                    guard let self, self.generation == g else { return }
                    self.halt()
                    self.heldFrame = 0
                    self.moves += 1
                }
            }
        }
    }

    private func loopBuffer(_ file: AVAudioFile, from: AVAudioFramePosition, count: AVAudioFramePosition, extra: AVAudioFramePosition = 0) throws -> AVAudioPCMBuffer {
        let n = Int(count)
        guard let out = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count + extra)) else {
            throw FetchError.message("Not enough memory for this loop.")
        }
        file.framePosition = from
        try file.read(into: out, frameCount: AVAudioFrameCount(n))
        guard out.frameLength == n else { throw FetchError.message("Incomplete loop audio.") }
        let fade = min(n / 4, Int(sampleRate * 0.003))
        for ch in 0..<Int(out.format.channelCount) {
            let d = out.floatChannelData![ch]
            for i in 0..<fade {
                let gain = Float(i) / Float(fade)
                d[i] *= gain
                d[n - 1 - i] *= gain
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
