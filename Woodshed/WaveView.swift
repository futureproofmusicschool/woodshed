import AppKit
import SwiftUI

enum Palette {
    static let ahead = Color(red: 0.93, green: 0.30, blue: 0.75)
    static let played = Color(red: 0.55, green: 0.42, blue: 0.95)
    static let loop = Color(red: 1.0, green: 0.77, blue: 0.0)
    static let grid = Color.white
}

/// A stretch of the song's waveform with the beat grid, the loop and the playhead.
/// Click to jump. Drag across it to make a loop (snaps to beats; hold Option to place it freely).
/// Grab a loop edge to move just that edge: free by default, since live drummers drift off any
/// grid; hold Shift to snap it to the nearest beat.
struct WaveView: View {
    let peaks: [Float]
    let duration: Double
    let window: ClosedRange<Double>
    let time: Double
    let song: Song
    let loop: ClosedRange<Double>?
    let loopOn: Bool
    /// The overview draws bar lines only, sparser.
    var overview = false
    var onSeek: (Double) -> Void
    /// A new loop drawn by dragging across the waveform.
    var onLoop: (ClosedRange<Double>) -> Void
    /// An existing loop with one edge moved.
    var onAdjust: (ClosedRange<Double>) -> Void

    private enum Drag { case newLoop(from: Double), start, end }
    @State private var drag: Drag?
    @State private var dragTo: Double?
    /// The view holds still while dragging, so a following playhead can't scroll it away.
    @State private var frozen: ClosedRange<Double>?

    /// How close (points) the pointer must be to grab a loop edge.
    private static let grab: CGFloat = 7

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            Canvas { ctx, size in draw(ctx, size) }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let p) = phase, edge(at: p.x, w) != nil { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if drag == nil {
                            frozen = window
                            drag = edge(at: v.startLocation.x, w) ?? .newLoop(from: at(v.startLocation.x, w))
                        }
                        dragTo = at(v.location.x, w)
                    }
                    .onEnded { v in
                        defer { drag = nil; dragTo = nil; frozen = nil }
                        let moved = abs(v.translation.width) >= 4
                        switch drag {
                        case .start?, .end?:
                            if moved, let r = provisional { onAdjust(r) }
                            else if !moved { onSeek(at(v.location.x, w)) }
                        default:
                            if !moved { onSeek(at(v.location.x, w)); return }
                            let a = at(min(v.startLocation.x, v.location.x), w), b = at(max(v.startLocation.x, v.location.x), w)
                            let free = NSEvent.modifierFlags.contains(.option)
                            let sa = free ? a : song.nearestBeat(a), sb = free ? b : song.nearestBeat(b)
                            if sb - sa > 0.05 { onLoop(sa...sb) }
                        }
                    })
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.35)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var shown: ClosedRange<Double> { frozen ?? window }
    private var span: Double { max(0.01, shown.upperBound - shown.lowerBound) }
    private func at(_ x: CGFloat, _ width: CGFloat) -> Double {
        max(0, min(duration, shown.lowerBound + span * Double(x / max(1, width))))
    }
    private func px(_ t: Double, _ width: CGFloat) -> CGFloat { width * CGFloat((t - shown.lowerBound) / span) }

    /// Which loop edge, if any, sits under the pointer. The nearer one wins on a tiny loop.
    private func edge(at x: CGFloat, _ width: CGFloat) -> Drag? {
        guard let loop else { return nil }
        let ds = abs(x - px(loop.lowerBound, width)), de = abs(x - px(loop.upperBound, width))
        guard min(ds, de) <= Self.grab else { return nil }
        return ds <= de ? .start : .end
    }

    /// The loop as it would be if the drag ended now.
    private var provisional: ClosedRange<Double>? {
        guard let drag, let t = dragTo else { return nil }
        let snap = NSEvent.modifierFlags.contains(.shift)
        switch drag {
        case .newLoop(let from):
            return abs(t - from) > 0.02 ? min(from, t)...max(from, t) : nil
        case .start:
            guard let loop else { return nil }
            let a = min(snap ? song.nearestBeat(t) : t, loop.upperBound - 0.05)
            return max(0, a)...loop.upperBound
        case .end:
            guard let loop else { return nil }
            let b = max(snap ? song.nearestBeat(t) : t, loop.lowerBound + 0.05)
            return loop.lowerBound...min(duration, b)
        }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        func x(_ t: Double) -> CGFloat { size.width * CGFloat((t - shown.lowerBound) / span) }
        let mid = size.height / 2

        // Waveform, mirrored round the centre, one column every 2 points.
        let pitch: CGFloat = 2
        var ahead = Path(), done = Path()
        var col: CGFloat = 0
        while col < size.width {
            let t0 = shown.lowerBound + span * Double(col / size.width)
            let t1 = shown.lowerBound + span * Double((col + pitch) / size.width)
            let i0 = max(0, Int(t0 * 100)), i1 = min(peaks.count, max(i0 + 1, Int(t1 * 100)))
            var m: Float = 0
            if i0 < i1 { for i in i0..<i1 { m = max(m, peaks[i]) } }
            let h = max(1, CGFloat(m) * (size.height * 0.46))
            let r = CGRect(x: col, y: mid - h, width: pitch - 0.6, height: h * 2)
            if t0 < time { done.addRect(r) } else { ahead.addRect(r) }
            col += pitch
        }
        ctx.fill(done, with: .color(Palette.played.opacity(0.75)))
        ctx.fill(ahead, with: .color(Palette.ahead))

        // Beat grid. Bar lines stronger, numbered.
        if let p = song.beatSeconds {
            let beatGap = size.width * CGFloat(p / span)
            let barGap = beatGap * 4
            let showBeats = !overview && beatGap >= 7
            // Overview: label every N bars so numbers never crowd.
            var every = 1
            while barGap * CGFloat(every) < (overview ? 46 : 34) { every *= 2 }
            var k = ((shown.lowerBound - song.downbeat) / p).rounded(.up)
            var beats = Path(), bars = Path()
            while true {
                let t = song.downbeat + k * p
                if t > shown.upperBound { break }
                if t >= 0 {
                    let ki = Int(k)
                    let isBar = ((ki % 4) + 4) % 4 == 0
                    if isBar {
                        let bar = Int((Double(ki) / 4).rounded(.down)) + 1
                        if ((bar - 1) % every + every) % every == 0 {
                            bars.addRect(CGRect(x: x(t) - 0.5, y: 0, width: 1, height: size.height))
                            if bar >= 1 {
                                ctx.draw(Text("\(bar)").font(.system(size: overview ? 9 : 11, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Palette.grid.opacity(0.8)), at: CGPoint(x: x(t) + 3, y: 2), anchor: .topLeading)
                            }
                        } else if !overview && barGap >= 7 {
                            beats.addRect(CGRect(x: x(t) - 0.5, y: 0, width: 1, height: size.height))
                        }
                    } else if showBeats {
                        beats.addRect(CGRect(x: x(t) - 0.5, y: size.height * 0.3, width: 1, height: size.height * 0.4))
                    }
                }
                k += 1
            }
            ctx.fill(beats, with: .color(Palette.grid.opacity(0.22)))
            ctx.fill(bars, with: .color(Palette.grid.opacity(0.55)))
        }

        // Loop band (or the one being dragged).
        var band: ClosedRange<Double>? = loop
        var bandOn = loopOn
        if let p = provisional { band = p; bandOn = true }
        if let band {
            let x0 = x(band.lowerBound), w = max(3, x(band.upperBound) - x0)
            ctx.fill(Path(CGRect(x: x0, y: 0, width: w, height: size.height)), with: .color(Palette.loop.opacity(bandOn ? 0.22 : 0.08)))
            let edge = Palette.loop.opacity(bandOn ? 1 : 0.4)
            ctx.fill(Path(CGRect(x: x0, y: 0, width: 2, height: size.height)), with: .color(edge))
            ctx.fill(Path(CGRect(x: x0 + w - 2, y: 0, width: 2, height: size.height)), with: .color(edge))
            if !overview {
                // Grab tabs, so it's obvious the edges can be dragged.
                for ex in [x0, x0 + w] {
                    let tab = CGRect(x: ex - 5, y: size.height / 2 - 14, width: 10, height: 28)
                    ctx.fill(Path(roundedRect: tab, cornerRadius: 3), with: .color(edge))
                    ctx.fill(Path(CGRect(x: ex - 0.75, y: size.height / 2 - 8, width: 1.5, height: 16)), with: .color(.black.opacity(0.55)))
                }
            }
        }

        // Playhead.
        ctx.fill(Path(CGRect(x: x(time) - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
    }
}
