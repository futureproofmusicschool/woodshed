import AppKit
import SwiftUI

enum Palette {
    static let ahead = Color(red: 0.93, green: 0.30, blue: 0.75)
    static let played = Color(red: 0.55, green: 0.42, blue: 0.95)
    static let loop = Color(red: 1.0, green: 0.77, blue: 0.0)
    static let grid = Color.white
}

/// A stretch of the song's waveform with the beat grid, the loop and the playhead.
/// Click to jump. Drag to make a loop (snaps to beats; hold Option to place it freely).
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
    var onLoop: (ClosedRange<Double>) -> Void

    @State private var dragFrom: Double?
    @State private var dragTo: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            Canvas { ctx, size in draw(ctx, size) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if dragFrom == nil { dragFrom = at(v.startLocation.x, w) }
                        dragTo = at(v.location.x, w)
                    }
                    .onEnded { v in
                        defer { dragFrom = nil; dragTo = nil }
                        if abs(v.translation.width) < 4 { onSeek(at(v.location.x, w)); return }
                        let a = at(min(v.startLocation.x, v.location.x), w), b = at(max(v.startLocation.x, v.location.x), w)
                        let free = NSEvent.modifierFlags.contains(.option)
                        let sa = free ? a : song.nearestBeat(a), sb = free ? b : song.nearestBeat(b)
                        if sb - sa > 0.05 { onLoop(sa...sb) }
                    })
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.35)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var span: Double { max(0.01, window.upperBound - window.lowerBound) }
    private func at(_ x: CGFloat, _ width: CGFloat) -> Double {
        max(0, min(duration, window.lowerBound + span * Double(x / max(1, width))))
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        func x(_ t: Double) -> CGFloat { size.width * CGFloat((t - window.lowerBound) / span) }
        let mid = size.height / 2

        // Waveform, mirrored round the centre, one column every 2 points.
        let pitch: CGFloat = 2
        var ahead = Path(), done = Path()
        var col: CGFloat = 0
        while col < size.width {
            let t0 = window.lowerBound + span * Double(col / size.width)
            let t1 = window.lowerBound + span * Double((col + pitch) / size.width)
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
            var k = ((window.lowerBound - song.downbeat) / p).rounded(.up)
            var beats = Path(), bars = Path()
            while true {
                let t = song.downbeat + k * p
                if t > window.upperBound { break }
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
        if let a = dragFrom, let b = dragTo, abs(b - a) > 0.02 { band = min(a, b)...max(a, b); bandOn = true }
        if let band {
            let x0 = x(band.lowerBound), w = max(3, x(band.upperBound) - x0)
            ctx.fill(Path(CGRect(x: x0, y: 0, width: w, height: size.height)), with: .color(Palette.loop.opacity(bandOn ? 0.22 : 0.08)))
            let edge = Palette.loop.opacity(bandOn ? 1 : 0.4)
            ctx.fill(Path(CGRect(x: x0, y: 0, width: 2, height: size.height)), with: .color(edge))
            ctx.fill(Path(CGRect(x: x0 + w - 2, y: 0, width: 2, height: size.height)), with: .color(edge))
        }

        // Playhead.
        ctx.fill(Path(CGRect(x: x(time) - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
    }
}
