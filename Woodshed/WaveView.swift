import AppKit
import SwiftUI


/// A stretch of the song's waveform with the beat grid, the loop and the playhead.
/// Click to jump. With no loop, drag across it to make one (snaps to beats; hold Option to place it
/// freely). Once there is a loop, only dragging its edges changes it: any other click or drag just
/// moves the playhead, so the loop can't be replaced by accident.
/// Grab a loop edge to move just that edge: free, since live drummers drift off any grid, unless
/// `snapEdges` is on, when it snaps to the nearest beat. Holding Shift does the opposite.
/// Where panning is on, hold Command and drag to slide the view along the song, as in Ableton Live.
struct WaveView: View {
    let left: [Float]
    let right: [Float]
    let duration: Double
    let window: ClosedRange<Double>
    let time: Double
    let song: Song
    let loop: ClosedRange<Double>?
    let loopOn: Bool
    /// The overview draws bar lines only, sparser.
    var overview = false
    /// Dragged loop edges snap to the beat grid.
    var snapEdges = false
    var attacks: [Double]? = nil
    var onSeek: (Double) -> Void
    /// A new loop drawn by dragging across the waveform.
    var onLoop: (ClosedRange<Double>) -> Void
    /// An existing loop with one edge moved.
    var onAdjust: (ClosedRange<Double>) -> Void
    /// Command-drag slides the view: the new start of the window, and whether the drag is over.
    var onPan: ((Double, Bool) -> Void)? = nil

    private enum Drag { case newLoop(from: Double), start, end, pan(from: Double), seek }
    @State private var drag: Drag?
    @State private var dragTo: Double?
    /// The view holds still while dragging, so a following playhead can't scroll it away.
    @State private var frozen: ClosedRange<Double>?
    /// Pointer over the view at this x, for showing the hand when Command goes down without a move.
    @State private var hoverX: CGFloat?
    @State private var flagsMonitor: Any?

    /// How close (points) the pointer must be to grab a loop edge.
    private static let grab: CGFloat = 7

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            Canvas { ctx, size in draw(ctx, size) }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let p) = phase { hoverX = p.x } else { hoverX = nil }
                    updateCursor(w)
                }
                .onAppear {
                    guard onPan != nil, flagsMonitor == nil else { return }
                    flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
                        updateCursor(w)
                        return e
                    }
                }
                .onDisappear {
                    if let m = flagsMonitor { NSEvent.removeMonitor(m); flagsMonitor = nil }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if drag == nil {
                            if onPan != nil, NSEvent.modifierFlags.contains(.command) {
                                drag = .pan(from: window.lowerBound)
                                NSCursor.closedHand.set()
                            } else {
                                frozen = window
                                drag = edge(at: v.startLocation.x, w) ?? (loop == nil ? .newLoop(from: at(v.startLocation.x, w)) : .seek)
                            }
                        }
                        if case .pan(let from)? = drag {
                            onPan?(from - span * Double(v.translation.width / max(1, w)), false)
                            return
                        }
                        dragTo = at(v.location.x, w)
                    }
                    .onEnded { v in
                        defer { drag = nil; dragTo = nil; frozen = nil; updateCursor(w) }
                        let moved = abs(v.translation.width) >= 4
                        switch drag {
                        case .seek?:
                            onSeek(at(v.startLocation.x, w))
                        case .pan(let from)?:
                            onPan?(from - span * Double(v.translation.width / max(1, w)), true)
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
    }

    /// Open hand with Command held over a pannable view, closed while panning, resize arrows over a loop edge.
    private func updateCursor(_ width: CGFloat) {
        if case .pan? = drag { NSCursor.closedHand.set(); return }
        guard drag == nil, let x = hoverX else { return }
        if onPan != nil, NSEvent.modifierFlags.contains(.command) { NSCursor.openHand.set() }
        else if edge(at: x, width) != nil { NSCursor.resizeLeftRight.set() }
        else { NSCursor.arrow.set() }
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
        if attacks != nil { return de <= Self.grab ? .end : nil }
        return ds <= de ? .start : .end
    }

    /// The loop as it would be if the drag ended now.
    private var provisional: ClosedRange<Double>? {
        guard let drag, let t = dragTo else { return nil }
        let snap = attacks == nil && (snapEdges != NSEvent.modifierFlags.contains(.shift))
        switch drag {
        case .pan, .seek:
            return nil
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

    /// The canonical stereo waveform (design system 6b.7): left channel up in the fuchsia pair,
    /// right channel down in the violet pair, gradient toward the tip, a soft on-canvas glow.
    /// The part already played is dimmed. Then the beat grid, the loop and the playhead.
    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        func x(_ t: Double) -> CGFloat { size.width * CGFloat((t - shown.lowerBound) / span) }
        let mid = size.height / 2
        let half = mid * 0.92

        // Faint horizontal grid and the centreline.
        var grid = Path()
        for f in [0.25, 0.75] { grid.addRect(CGRect(x: 0, y: size.height * f, width: size.width, height: 1)) }
        ctx.fill(grid, with: .color(.white.opacity(0.03)))
        ctx.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)), with: .color(FP.purple.opacity(0.15)))

        let pitch: CGFloat = overview ? 2 : 3, barW: CGFloat = overview ? 1.4 : 2
        var upAhead = Path(), downAhead = Path(), upDone = Path(), downDone = Path(), hiUp = Path(), hiDown = Path()
        var col: CGFloat = 0
        while col < size.width {
            let t0 = shown.lowerBound + span * Double(col / size.width)
            let t1 = shown.lowerBound + span * Double((col + pitch) / size.width)
            let i0 = max(0, Int(t0 * 100)), i1 = min(left.count, max(i0 + 1, Int(t1 * 100)))
            var ml: Float = 0, mr: Float = 0
            if i0 < i1 { for i in i0..<i1 { ml = max(ml, left[i]); mr = max(mr, right[min(i, right.count - 1)]) } }
            let hl = max(0.5, CGFloat(ml) * half), hr = max(0.5, CGFloat(mr) * half)
            let up = CGRect(x: col, y: mid - hl, width: barW, height: hl)
            let down = CGRect(x: col, y: mid, width: barW, height: hr)
            if t0 < time { upDone.addRect(up); downDone.addRect(down) } else { upAhead.addRect(up); downAhead.addRect(down) }
            hiUp.addRect(CGRect(x: col, y: mid - hl * 0.6, width: barW, height: hl * 0.6))
            hiDown.addRect(CGRect(x: col, y: mid, width: barW, height: hr * 0.6))
            col += pitch
        }
        let gl = Gradient(stops: [.init(color: FP.waveLDeep.opacity(0.4), location: 0), .init(color: FP.waveLDeep, location: 0.5), .init(color: FP.waveL, location: 1)])
        let gr = Gradient(stops: [.init(color: FP.waveRDeep.opacity(0.4), location: 0), .init(color: FP.waveRDeep, location: 0.5), .init(color: FP.waveR, location: 1)])
        let toTop = GraphicsContext.Shading.linearGradient(gl, startPoint: CGPoint(x: 0, y: mid), endPoint: CGPoint(x: 0, y: mid - half))
        let toBottom = GraphicsContext.Shading.linearGradient(gr, startPoint: CGPoint(x: 0, y: mid), endPoint: CGPoint(x: 0, y: mid + half))
        ctx.drawLayer { l in
            if !overview { l.addFilter(.shadow(color: FP.waveL.opacity(0.85), radius: 6)) }
            l.fill(upAhead, with: toTop)
        }
        ctx.drawLayer { l in
            if !overview { l.addFilter(.shadow(color: FP.waveR.opacity(0.85), radius: 6)) }
            l.fill(downAhead, with: toBottom)
        }
        ctx.drawLayer { l in
            l.opacity = 0.4
            l.fill(upDone, with: toTop)
            l.fill(downDone, with: toBottom)
        }
        // Inner highlight over the inner 60%.
        ctx.fill(hiUp, with: .color(FP.waveL.opacity(0.4 * 0.35)))
        ctx.fill(hiDown, with: .color(FP.waveR.opacity(0.4 * 0.35)))

        // Beat grid. Bar lines stronger, numbered.
        if let attacks {
            for attack in attacks where shown.contains(attack) {
                let mark = CGRect(x: x(attack) - 1, y: 0, width: 2, height: 11)
                ctx.fill(Path(mark), with: .color(FP.amber))
            }
        } else if let p = song.beatSeconds {
            let beatGap = size.width * CGFloat(p / span)
            let barGap = beatGap * 4
            let showBeats = !overview && beatGap >= 7
            var every = 1
            while barGap * CGFloat(every) < (overview ? 46 : 34) { every *= 2 }
            var k = ((shown.lowerBound - song.downbeat) / p).rounded(.up)
            var beats = Path(), bars = Path()
            while true {
                let t = song.downbeat + k * p
                if t > shown.upperBound { break }
                if t >= 0 {
                    let ki = Int(k)
                    if ((ki % 4) + 4) % 4 == 0 {
                        let bar = Int((Double(ki) / 4).rounded(.down)) + 1
                        if ((bar - 1) % every + every) % every == 0 {
                            bars.addRect(CGRect(x: x(t) - 0.5, y: 0, width: 1, height: size.height))
                            if bar >= 1 {
                                ctx.draw(Text("\(bar)").font(FP.satoshi(overview ? 9 : 10, .bold)).foregroundStyle(FP.dim),
                                         at: CGPoint(x: x(t) + 3, y: 2), anchor: .topLeading)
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
            ctx.fill(beats, with: .color(.white.opacity(0.08)))
            ctx.fill(bars, with: .color(.white.opacity(0.22)))
        }

        // Loop band (or the one being dragged): purple is the accent for highlights.
        var band: ClosedRange<Double>? = loop
        var bandOn = loopOn
        if let p = provisional { band = p; bandOn = true }
        if let band {
            let x0 = x(band.lowerBound), w = max(3, x(band.upperBound) - x0)
            ctx.fill(Path(CGRect(x: x0, y: 0, width: w, height: size.height)), with: .color(FP.purple.opacity(bandOn ? 0.14 : 0.05)))
            let edge = FP.purple.opacity(bandOn ? 1 : 0.4)
            ctx.fill(Path(CGRect(x: x0, y: 0, width: 2, height: size.height)), with: .color(edge))
            ctx.fill(Path(CGRect(x: x0 + w - 2, y: 0, width: 2, height: size.height)), with: .color(edge))
            if !overview {
                // Grab tabs, so it's obvious the edges can be dragged.
                for ex in (attacks == nil ? [x0 + 1, x0 + w - 1] : [x0 + w - 1]) {
                    let tab = CGRect(x: ex - 5, y: mid - 14, width: 10, height: 28)
                    ctx.fill(Path(roundedRect: tab, cornerRadius: 3), with: .color(edge))
                    ctx.fill(Path(CGRect(x: ex - 0.75, y: mid - 8, width: 1.5, height: 16)), with: .color(FP.dark2.opacity(0.8)))
                }
            }
        }

        // Playhead.
        ctx.fill(Path(CGRect(x: x(time) - 1, y: 0, width: 2, height: size.height)), with: .color(FP.white))
    }
}
