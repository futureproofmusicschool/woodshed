import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: Library
    @ObservedObject var fetcher: Fetcher
    @ObservedObject var player: Player

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model, library: library, fetcher: fetcher)
                .frame(width: 238)
                .background(Color(hex: 0x191422).ignoresSafeArea())
            Rectangle().fill(FP.borderSoft).frame(width: 1).ignoresSafeArea()
            Group {
                if model.song != nil {
                    SongView(model: model, player: player)
                } else {
                    empty
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(hex: 0x100d17).ignoresSafeArea())
        .foregroundStyle(FP.ink)
        .confirmationDialog("Delete “\(model.confirmDelete?.title ?? "")”?", isPresented: Binding(get: { model.confirmDelete != nil }, set: { if !$0 { model.confirmDelete = nil } })) {
            Button("Move to Trash", role: .destructive) { if let s = model.confirmDelete { model.delete(s) }; model.confirmDelete = nil }
        } message: { Text("The audio file and any saved stems go to the Trash.") }
    }

    /// Empty state: a card, a short explanation, no action needed beyond the box on the left.
    private var empty: some View {
        VStack(alignment: .leading, spacing: FP.s3) {
            Text("Nothing loaded").fpHeading()
            if let e = model.openError {
                Text(e).fpSmall(FP.red)
            } else {
                Text("Type a song name, or paste a Spotify or YouTube link, then press Get.").fpSmall(FP.ink)
                Text("Spotify links record from the Spotify app in real time, muted. YouTube links and song names download in seconds.").fpSmall()
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
        .fpCard()
    }
}

// MARK: Sidebar

private struct Sidebar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: Library
    @ObservedObject var fetcher: Fetcher
    @State private var input = ""
    @State private var newTitle = ""

    var body: some View {
        VStack(alignment: .leading, spacing: FP.s4) {
            HStack(spacing: FP.s2) {
                Image(systemName: "waveform").font(.system(size: 25, weight: .bold)).foregroundStyle(FP.purple)
                Text("Woodshed").fpTitle(34)
            }
            .padding(.top, 34)

            VStack(alignment: .leading, spacing: FP.s2) {
                HStack(spacing: FP.s2) {
                    FPField(placeholder: "Song name or link", text: $input, onSubmit: get)
                    Button("Get", action: get)
                        .buttonStyle(FPButton(kind: .primary, size: .md))
                        .disabled(fetcher.busy || input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if fetcher.busy {
                    VStack(alignment: .leading, spacing: FP.s2) {
                        Text(fetcher.status ?? "Working…").fpCaption(FP.ink).lineLimit(2)
                        HStack(spacing: FP.s2) {
                            FPProgress(value: fetcher.progress)
                            Button("Cancel", action: fetcher.cancel).buttonStyle(FPButton(kind: .ghost))
                        }
                    }
                }
                if let e = fetcher.error {
                    Text(e).fpCaption(FP.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }

            Text("Library").fpKicker().padding(.top, FP.s2)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(library.songs) { s in
                        SongRow(song: s, selected: model.selection == s.id)
                            // A Control-click is for the menu, not for opening the song: opening it
                            // reloads the player and redraws the list under the menu.
                            .onTapGesture { if !NSEvent.modifierFlags.contains(.control) { model.selection = s.id } }
                            .contextMenu {
                                Button("Rename…") { newTitle = s.title; model.renaming = s }
                                Button("Delete…", role: .destructive) { model.confirmDelete = s }
                            }
                    }
                }
            }
            if library.songs.isEmpty {
                Text("Songs you get land here.").fpSmall()
            } else {
                Text("Control-click a song to rename or remove it.").fpCaption()
            }
        }
        .padding(.horizontal, FP.s4)
        .padding(.bottom, FP.s4)
        .alert("Rename song", isPresented: Binding(get: { model.renaming != nil }, set: { if !$0 { model.renaming = nil } })) {
            TextField("Title", text: $newTitle)
            Button("Rename") { if let s = model.renaming { model.rename(s.id, to: newTitle) }; model.renaming = nil }
            Button("Cancel", role: .cancel) { model.renaming = nil }
        }
    }

    private func get() {
        fetcher.get(input)
        if fetcher.busy { input = ""; model.releaseFocus() }
    }
}


private struct SongRow: View {
    let song: Song
    let selected: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: FP.s3) {
            Canvas { context, size in
                let seed = Int(song.id.uuid.0)
                let hue = Double(seed) / 256
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                    Gradient(colors: [Color(hue: hue, saturation: 0.48, brightness: 1),
                                      Color(hue: hue + 0.09, saturation: 0.8, brightness: 0.45)]),
                    startPoint: .zero, endPoint: CGPoint(x: 36, y: 36)))
                let center = CGPoint(x: 6 + seed % 25, y: 7 + seed % 21)
                for r in stride(from: CGFloat(4), through: 44, by: 5) {
                    context.stroke(Path(ellipseIn: CGRect(x: center.x-r, y: center.y-r, width: 2*r, height: 2*r)),
                                   with: .color(FP.dark2.opacity(0.55)), lineWidth: 2)
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(FP.satoshi(14, .bold)).foregroundStyle(selected ? FP.white : FP.ink).lineLimit(1)
                Text(song.artist.isEmpty ? song.origin : song.artist).fpCaption().lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(FP.s2)
        .background(RoundedRectangle(cornerRadius: FP.radiusSm).fill(selected ? Color(hex: 0x382751) : hover ? FP.glass : .clear))
        .overlay(RoundedRectangle(cornerRadius: FP.radiusSm).strokeBorder(selected ? FP.borderAccent : .clear))
        .help("\(song.title) · \(song.origin) · \(clock(song.duration))")
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

// MARK: The song

struct SongView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var player: Player
    @State private var normalZoom = 16.0
    @State private var endZoom = 3.0
    @State private var endAnchor: Double?
    private var zoomSeconds: Double { player.editingEnd ? endZoom : normalZoom }
    @State private var bpmText = ""
    /// Where a Command-drag left the close-up. It stays there until the playhead goes somewhere
    /// outside it, then the view follows the playhead again.
    @State private var pinnedStart: Double?
    @State private var panning = false
    /// Playhead at the last jump, so loop edits that leave the playhead alone don't move the view.
    @State private var lastMoveTime: Double = 0
    @State private var showKeys = false
    @State private var showGrid = false

    private var song: Song { model.song! }

    var body: some View {
        // No scrolling: everything has a fixed height except the close-up, which takes what's left.
        VStack(alignment: .leading, spacing: FP.s3) {
            header
            waveCard
            if player.hasStems {
                StemControls(muted: song.mutedStems ?? [], change: model.setMuted)
            } else {
                SplitControls(job: model.stems, id: song.id, start: model.splitStems)
            }
            mixCard
        }
        .padding(.horizontal, FP.s5)
        .padding(.top, 20)
        .padding(.bottom, FP.s4)
        .onAppear { bpmText = bpmString }
        .onChange(of: song.id) { bpmText = bpmString; pinnedStart = nil }
        .onChange(of: player.editingEnd) {
            pinnedStart = nil
            endAnchor = player.editingEnd ? player.loop?.upperBound : nil
        }
        .onChange(of: player.loop?.upperBound) { keepEndVisible() }
        .onChange(of: endZoom) { endAnchor = player.loop?.upperBound }
        .onChange(of: player.moves) {
            let t = player.time
            defer { lastMoveTime = t }
            if abs(t - lastMoveTime) > 0.0005 { unpinIfPlayheadLeft() }
        }
        .onChange(of: player.isPlaying) { unpinIfPlayheadLeft() }
        .onChange(of: song.bpm) { bpmText = bpmString }
    }

    private var zoomSpan: Double { min(zoomSeconds, max(0.1, player.duration)) }

    private var pinnedWindow: ClosedRange<Double>? {
        guard let p = pinnedStart else { return nil }
        let start = max(0, min(player.duration - zoomSpan, p))
        return start...(start + zoomSpan)
    }

    // Keep the waveform still for small nudges so the edge moves against the audio.
    private func keepEndVisible() {
        guard player.editingEnd, let end = player.loop?.upperBound else { return }
        if abs((endAnchor ?? 0) - end) > zoomSpan * 0.25 { endAnchor = end }
    }

    /// The close-up follows the playhead, unless it has been dragged somewhere. A dragged view
    /// holds while stopped, and while playing as long as the playhead is inside it.
    private func zoomWindow(_ t: Double) -> ClosedRange<Double> {
        if player.editingEnd, let end = player.loop?.upperBound {
            let start = max(0, min(player.duration - zoomSpan, (endAnchor ?? end) - zoomSpan * 0.6))
            return start...(start + zoomSpan)
        }
        if let w = pinnedWindow, panning || !player.isPlaying || w.contains(t) { return w }
        let d = player.duration, span = zoomSpan
        let start = max(0, min(d - span, t - span * 0.3))
        return start...(start + span)
    }

    private func unpinIfPlayheadLeft() {
        guard !panning, let w = pinnedWindow, !w.contains(player.time) else { return }
        pinnedStart = nil
    }

    private func pan(to start: Double, ended: Bool) {
        panning = !ended
        pinnedStart = max(0, min(player.duration - zoomSpan, start))
    }

    // MARK: Header and tempo

    private var bpmString: String { song.bpm.map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? "" }

    private var header: some View {
        HStack(alignment: .center, spacing: FP.s5) {
            VStack(alignment: .leading, spacing: FP.s1) {
                Text(song.title).fpTitle().lineLimit(1).minimumScaleFactor(0.62).frame(height: 52, alignment: .leading).help(song.title)
                Text(song.artist).font(FP.satoshi(16, .medium)).foregroundStyle(FP.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
            tempoBox.fixedSize()
        }
    }

    private var tempoBox: some View {
        VStack(alignment: .trailing, spacing: FP.s2) {
            HStack(spacing: FP.s2) {
                Text("BPM").fpKicker()
                FPField(placeholder: "—", text: $bpmText, height: 32, onSubmit: {
                    if let v = Double(bpmText.replacingOccurrences(of: ",", with: ".")), (30...300).contains(v) { model.edit { $0.bpm = v } }
                    else { bpmText = bpmString }
                    model.releaseFocus()
                })
                .frame(width: 72)
                Button(model.tapCount >= 2 ? "Tap \(model.tapCount)" : "Tap") { model.tapTempo() }
                    .buttonStyle(FPButton(active: model.tapCount >= 2))
                    .help("Tap along with the beat (T). The more taps, the steadier the BPM. Pause 2 seconds to start over.")
                Button { showGrid.toggle() } label: { Label("Grid", systemImage: "square.grid.2x2") }
                    .buttonStyle(FPButton())
                    .popover(isPresented: $showGrid) { gridControls }
            }
            if song.bpm == nil {
                Text("No steady tempo found. Type the BPM to get a grid.").fpCaption(FP.amber)
            } else if song.tempoIsShaky {
                Text("Tempo is a guess. Check the grid against the drums.").fpCaption(FP.amber)
            }
        }
    }

    private var gridControls: some View {
        VStack(spacing: FP.s2) {
            HStack {
                Text("Tempo").fpCaption()
                Button("½") { model.edit { s in s.bpm = s.bpm.map { $0 / 2 } } }.buttonStyle(FPButton(size: .icon)).help("Half tempo")
                Button("×2") { model.edit { s in s.bpm = s.bpm.map { $0 * 2 } } }.buttonStyle(FPButton(size: .icon)).help("Double tempo")
            }
            HStack(spacing: FP.s1) {
                Text("Grid").fpCaption()
                Button { model.edit { $0.downbeat -= 0.005 } } label: { Image(systemName: "chevron.left") }.buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Nudge the grid 5 ms earlier")
                Button { model.edit { $0.downbeat += 0.005 } } label: { Image(systemName: "chevron.right") }.buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Nudge the grid 5 ms later")
                Text("Beat 1").fpCaption().padding(.leading, FP.s2)
                Button { model.edit { s in s.downbeat -= s.beatSeconds ?? 0 } } label: { Image(systemName: "chevron.left") }.buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Bar lines one beat earlier")
                Button { model.edit { s in s.downbeat += s.beatSeconds ?? 0 } } label: { Image(systemName: "chevron.right") }.buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Bar lines one beat later")
                Button("Bar 1 here") {
                    let t = player.time
                    model.edit { s in s.downbeat = s.nearestBeat(t) }
                }
                .buttonStyle(FPButton()).help("Make the beat nearest the playhead the start of bar 1")
                .padding(.leading, FP.s2)
            }
            .disabled(song.bpm == nil)
        }
        .padding()
    }

    // MARK: Waveform and transport

    private var waveCard: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !player.isPlaying)) { _ in
            let _ = player.moves
            let t = player.time
            VStack(alignment: .leading, spacing: FP.s2) {
                WaveView(left: player.peaksL, right: player.peaksR, duration: player.duration, window: 0...max(0.1, player.duration), time: t,
                         song: song, loop: player.loop, loopOn: player.loopOn, overview: true, snapEdges: model.snapEdges,
                         onSeek: seek, onLoop: { player.setLoop($0) }, onAdjust: { player.setLoop($0, on: player.loopOn) })
                    .frame(height: 30)
                    .background(FP.dark2)
                WaveView(left: player.peaksL, right: player.peaksR, duration: player.duration, window: zoomWindow(t), time: t,
                         song: song, loop: player.loop, loopOn: player.loopOn, snapEdges: !player.editingEnd && model.snapEdges,
                         attacks: player.editingEnd ? player.attacks : nil,
                         onSeek: { time in
                             if player.editingEnd { player.placeEnd(at: time) } else { seek(time) }
                         }, onLoop: { player.setLoop($0) }, onAdjust: { player.setLoop($0, on: player.loopOn) },
                         onPan: player.editingEnd ? nil : pan)
                    .help(player.editingEnd ? "Click to place the end or drag its handle. Gold marks show transients." : "Click to seek. Command-drag to pan.")
                    .frame(minHeight: 64, maxHeight: .infinity)
                    .background(FP.dark2)
                transport(t)
                Rectangle().fill(FP.borderSoft).frame(height: 1)
                loopControls
            }
            .fpCard()
        }
        .frame(maxHeight: .infinity)
    }

    private func seek(_ t: Double) {
        model.releaseFocus()
        player.seek(t)
    }

    private func transport(_ t: Double) -> some View {
        HStack(spacing: FP.s3) {
            Button(action: model.togglePlay) {
                Image(systemName: player.isPlaying ? "stop.fill" : "play.fill").font(.system(size: 16, weight: .bold)).frame(width: 22)
            }
            .buttonStyle(FPButton(kind: .primary, size: .md))
            .help("Play / stop (Space)")
            Button(action: player.toLoopStart) { Image(systemName: "backward.end.fill") }
                .buttonStyle(FPButton(size: .icon)).help("Back to the loop start (Return)")
            if let pos = song.position(t) {
                Text("Bar \(pos.bar) · \(pos.beat)").font(FP.satoshi(18, .bold)).monospacedDigit().foregroundStyle(FP.white)
            }
            Text("\(clock(t, tenths: true)) / \(clock(player.duration))").font(FP.satoshi(14, .medium)).monospacedDigit().foregroundStyle(FP.dim)
            Spacer(minLength: 0)
            Button(player.editingEnd ? "Done" : "Edit end") { player.toggleEndEditor() }
                .buttonStyle(FPButton(active: player.editingEnd)).disabled(player.loop == nil)
                .help("Pin the close-up to the loop end or return to the playhead (E)")
            HStack(spacing: FP.s2) {
                Image(systemName: "magnifyingglass").foregroundStyle(FP.dim).help("Zoom")
                FPFader(value: Binding(get: { -log2(zoomSeconds) }, set: {
                    if player.editingEnd { endZoom = pow(2, -$0) } else { normalZoom = pow(2, -$0) }
                }), range: player.editingEnd ? -log2(12.0)...0 : -log2(120.0)...(-log2(3.0)))
                    .frame(width: 94)
                Text("\(Int(zoomSeconds.rounded())) s").font(FP.satoshi(10, .medium)).monospacedDigit().foregroundStyle(FP.ink).frame(width: 34, alignment: .trailing)
            }
            Button { showKeys.toggle() } label: { Image(systemName: "keyboard") }
                .buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Keys and mouse")
                .popover(isPresented: $showKeys, arrowEdge: .bottom) { keysHelp }
        }
    }

    private var keysHelp: some View {
        VStack(alignment: .leading, spacing: FP.s2) {
            Text("Keys and mouse").fpKicker()
            ForEach([
                ("Space", "Play and stop. Play carries on from the playhead."),
                ("Return", "Back to the loop start"),
                ("← →", "One bar back or on"),
                ("L", "Loop on or off"),
                ("1 2 4 8", "Loop that many bars from the playhead"),
                ("[ ]", "Move the loop back or on by its length"),
                ("- =", "Halve or double the loop"),
                ("Shift ← →", "Loop start 10 ms earlier or later"),
                ("E", "Edit end. Click the close-up to set the end. E again to finish."),
                ("J", "Start or stop repeating the loop join"),
                ("⇧⌥ ← →", "Previous or next transient while editing the end"),
                ("Option ← →", "Loop end 10 ms earlier or later"),
                ("T", "Tap the tempo"),
                ("Drag", "With no loop yet, drag across the waveform to loop that stretch (Option skips the grid). With a loop, drag its purple edges; the Snap button snaps them to the beat, and Shift does the opposite. Outside Edit end, clicks move the playhead."),
                ("⌘ Drag", "Slide the close-up along the song"),
            ], id: \.0) { k, v in
                HStack(alignment: .firstTextBaseline, spacing: FP.s3) {
                    Text(k).font(FP.satoshi(12, .bold)).foregroundStyle(FP.white).frame(width: 84, alignment: .leading)
                    Text(v).fpCaption(FP.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(FP.s4)
        .frame(width: 420)
    }

    // MARK: Loops

    /// Lives in the waveform card, right under the transport.
    private func isLoopLength(_ bars: Int) -> Bool {
        guard let loop = player.loop, let length = song.barSeconds else { return false }
        return abs(loop.upperBound - loop.lowerBound - Double(bars) * length) < 0.001
    }

    private var endControls: some View {
        HStack(spacing: FP.s1) {
            Button(action: player.toggleJoin) {
                Label(player.previewing ? "Stop join" : "Hear join", systemImage: player.previewing ? "stop.fill" : "repeat")
                    .frame(width: 80)
            }
                .buttonStyle(FPButton(active: player.previewing))
                .help("Start or stop repeating the join (J). Edits take effect on the next pass.")
            divider
            Text(player.scanning ? "Scanning…" : "Transient").fpCaption().frame(width: 64)
            ForEach([false, true], id: \.self) { forward in
                Button { player.stepAttack(forward: forward) } label: {
                    Image(systemName: forward ? "forward.end.fill" : "backward.end.fill")
                }
                .buttonStyle(FPButton(size: .icon))
                .disabled(player.adjacentAttack(forward: forward) == nil)
                .help(forward ? "Next attack (Shift Option →)" : "Previous attack (Shift Option ←)")
            }
            divider
            Button("−10 ms") { model.nudgeLoop(end: -0.01) }.buttonStyle(FPButton()).help("Option ←")
            Button("+10 ms") { model.nudgeLoop(end: 0.01) }.buttonStyle(FPButton()).help("Option →")
            Spacer(minLength: 0)
            if let error = player.endError { Text(error).fpCaption(FP.amber).lineLimit(1) }
            else if let end = player.loop?.upperBound {
                Text("End  \(Int(end) / 60):\(String(format: "%06.3f", end.truncatingRemainder(dividingBy: 60)))")
                    .fpSmall(FP.ink).monospacedDigit().fixedSize()
            }
        }
    }

    private var loopControls: some View {
        VStack(alignment: .leading, spacing: FP.s2) {
            HStack(spacing: FP.s2) {
                Button { player.setLoopOn(!player.loopOn) } label: { Label("Loop", systemImage: "repeat") }
                    .buttonStyle(FPButton(active: player.loopOn)).disabled(player.loop == nil).help("L")
                divider
                Text("Bars").fpCaption().fixedSize()
                ForEach([1, 2, 4, 8, 16, 32], id: \.self) { n in
                    Button("\(n)") { model.loopBars(n) }.buttonStyle(FPButton(size: .icon, active: isLoopLength(n))).disabled(song.bpm == nil)
                }
                divider
                Button("½") { model.resizeLoop(0.5) }.buttonStyle(FPButton(size: .icon)).help("Halve the loop (-)")
                Button("×2") { model.resizeLoop(2) }.buttonStyle(FPButton(size: .icon)).help("Double the loop (=)")
                Button { model.shiftLoop(-1) } label: { Image(systemName: "arrow.left.to.line") }.buttonStyle(FPButton(size: .icon)).help("Move the loop back by its length ([)")
                Button { model.shiftLoop(1) } label: { Image(systemName: "arrow.right.to.line") }.buttonStyle(FPButton(size: .icon)).help("Move the loop on by its length (])")
                Spacer(minLength: 0)
                Button("Save loop", action: model.saveLoop).buttonStyle(FPButton()).disabled(player.loop == nil)
            }
            .disabled(player.peaksL.isEmpty)
            if player.editingEnd {
                endControls
            } else {
                HStack(spacing: FP.s1) {
                    Text("Edges").fpKicker().fixedSize().frame(width: 52, alignment: .leading).padding(.trailing, FP.s1)
                    Button { model.snapEdges.toggle() } label: { Label("Snap", systemImage: "squareshape.split.3x3") }
                        .buttonStyle(FPButton(active: model.snapEdges))
                        .help(model.snapEdges ? "Dragged edges snap to the beat grid. Hold Shift while dragging to place one freely." : "Dragged edges move freely. Hold Shift while dragging to snap one to the beat grid.")
                        .padding(.trailing, FP.s2)
                    Group {
                        Text("Start").fpCaption()
                        Button { model.nudgeLoop(start: -0.01) } label: { Image(systemName: "chevron.left") }.buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Loop start 10 ms earlier (Shift ←)")
                        Button { model.nudgeLoop(start: 0.01) } label: { Image(systemName: "chevron.right") }.buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Loop start 10 ms later (Shift →)")
                        Text("End").fpCaption().padding(.leading, FP.s3)
                        Button { model.nudgeLoop(end: -0.01) } label: { Image(systemName: "chevron.left") }.buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Loop end 10 ms earlier (Option ←)")
                        Button { model.nudgeLoop(end: 0.01) } label: { Image(systemName: "chevron.right") }.buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Loop end 10 ms later (Option →)")
                        Spacer(minLength: FP.s2)
                        if let l = player.loop {
                            Text("\(song.loopName(l)) · \(String(format: "%.2f", l.upperBound - l.lowerBound)) s").fpCaption(FP.ink).monospacedDigit()
                                .lineLimit(1).padding(.trailing, FP.s2)
                        } else {
                            Text("No loop yet").fpCaption().padding(.trailing, FP.s2)
                        }
                        Button("Clear") { player.setLoop(nil) }.buttonStyle(FPButton(kind: .ghost))
                    }
                    .disabled(player.loop == nil)
                }
            }
            if !song.loops.isEmpty {
                HStack(spacing: FP.s2) {
                    Text("Saved").fpKicker().fixedSize().frame(width: 52, alignment: .leading)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: FP.s2) {
                            ForEach(song.loops) { l in
                                let active = player.loop.map { abs($0.lowerBound - l.start) < 0.0005 && abs($0.upperBound - l.end) < 0.0005 } ?? false
                                Button(l.name) { player.setLoop(l.start...l.end) }
                                    .buttonStyle(FPButton(active: active))
                                    .contextMenu { Button("Delete", role: .destructive) { model.edit { $0.loops.removeAll { $0.id == l.id } } } }
                            }
                        }
                    }
                }
            }
        }
    }

    private var divider: some View { Rectangle().fill(FP.borderSoft).frame(width: 1, height: 20).padding(.horizontal, FP.s1) }

    // MARK: Speed and filter

    /// Speed and filter side by side in one card.
    private var mixCard: some View {
        HStack(alignment: .top, spacing: FP.s4) {
            speedControls.frame(maxWidth: .infinity)
            Rectangle().fill(FP.borderSoft).frame(width: 1).frame(maxHeight: .infinity)
            filterControls.frame(maxWidth: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
        .fpCard()
    }

    private var speedControls: some View {
        VStack(alignment: .leading, spacing: FP.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Speed").fpKicker()
                Text(song.bpm.map { abs(player.speed - 1) > 0.001 ? "\(String(format: "%.1f", $0 * player.speed)) BPM, same pitch" : "Original speed" } ?? "Same pitch")
                    .fpCaption().lineLimit(1)
                Spacer(minLength: FP.s2)
                Text("\(Int((player.speed * 100).rounded()))%").font(FP.satoshi(16, .bold)).monospacedDigit().foregroundStyle(FP.white)
            }
            FPFader(value: $player.speed, range: 0.25...1.25, step: 0.01, detent: 1)
            HStack(spacing: FP.s1) {
                ForEach([0.5, 0.6, 0.75, 0.85, 0.9, 1.0], id: \.self) { v in
                    Button("\(Int(v * 100))") { player.speed = v }
                        .buttonStyle(FPButton(active: abs(player.speed - v) < 0.001))
                }
            }
        }
    }

    private var filterControls: some View {
        VStack(alignment: .leading, spacing: FP.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Filter").fpKicker()
                if player.filter == 0.5 { Text("Low-pass ← → High-pass").fpCaption().lineLimit(1) }
                Spacer(minLength: FP.s2)
                Text(Filter.label(player.filter)).font(FP.satoshi(14, .bold)).lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(abs(player.filter - 0.5) < Filter.deadZone ? FP.dim : FP.purple)
            }
            FPFader(value: $player.filter, range: 0...1, detent: 0.5)
            HStack(spacing: FP.s1) {
                Button("Open") { player.filter = 0.5 }.buttonStyle(FPButton(active: abs(player.filter - 0.5) < Filter.deadZone))
                Button("Cut the bass") { player.filter = 0.70 }.buttonStyle(FPButton(active: abs(player.filter - 0.70) < 0.001))
                    .help("High-pass around 150 Hz: takes the bass out so you can play it yourself")
                Button("Bass only") { player.filter = 0.12 }.buttonStyle(FPButton(active: abs(player.filter - 0.12) < 0.001))
                    .help("Low-pass around 250 Hz: hear just the bass line")
            }
        }
    }
}

// MARK: Stems

private struct SplitControls: View {
    @ObservedObject var job: StemJob
    let id: UUID
    let start: () -> Void

    var body: some View {
        HStack(spacing: FP.s3) {
            Text("Stems").fpKicker()
            if let running = job.running {
                Text(running == id ? "Splitting stems…" : "Splitting another track…").fpSmall()
                FPProgress(value: job.progress)
                Text(job.progress.formatted(.percent.precision(.fractionLength(0)))).fpCaption(FP.ink)
                Button("Cancel", action: job.cancel).buttonStyle(FPButton())
            } else {
                if let error = job.errors[id] {
                    Text(error).fpCaption(FP.red).lineLimit(2).help(error)
                }
                Spacer(minLength: 0)
                Button(action: start) { Label("Split stems", systemImage: "waveform.badge.plus") }
                    .buttonStyle(FPButton(active: true))
                    .help("Separate this song with RX 12 Music Rebalance and save the stems locally.")
            }
        }
        .fpCard()
    }
}

private struct StemControls: View {
    let muted: Set<Stem>
    let change: (Set<Stem>) -> Void

    var body: some View {
        VStack(spacing: FP.s2) {
            HStack {
                Text("Stems").fpKicker()
                Spacer()
                Button { change([]) } label: {
                    Label("Original mix", systemImage: "arrow.counterclockwise")
                        .font(FP.satoshi(13, .medium))
                        .foregroundStyle(FP.purple)
                }
                .buttonStyle(.plain)
                .disabled(muted.isEmpty)
            }
            HStack(spacing: FP.s2) {
                tile("Drums", icon: "metronome.fill", locked: true)
                ForEach(Stem.allCases, id: \.self) { stem in
                    Button {
                        change(muted.symmetricDifference([stem]))
                    } label: {
                        tile(stem.rawValue, icon: stem.icon, off: muted.contains(stem))
                    }
                    .buttonStyle(.plain)
                    .help(muted.contains(stem) ? "Unmute \(stem.rawValue)" : "Mute \(stem.rawValue)")
                }
            }
        }
        .fpCard()
    }

    private func tile(_ name: String, icon: String, locked: Bool = false, off: Bool = false) -> some View {
        let active = !locked && !off
        return HStack(spacing: FP.s2) {
            Image(systemName: icon).font(.system(size: 19)).foregroundStyle(active ? FP.purple : FP.dim)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(FP.satoshi(14, .bold))
                Text(locked ? "Always on" : off ? "Muted" : "On").fpCaption(active ? FP.purple : FP.dim)
            }
            Spacer(minLength: 0)
            if locked { Image(systemName: "lock.fill").font(.caption).foregroundStyle(FP.dim) }
        }
        .padding(.horizontal, FP.s3)
        .frame(maxWidth: .infinity, minHeight: 54)
        .background(active ? Color(hex: 0x312344) : FP.dark2, in: RoundedRectangle(cornerRadius: FP.radiusSm))
        .overlay(RoundedRectangle(cornerRadius: FP.radiusSm).strokeBorder(active ? FP.borderAccent : FP.borderSoft))
        .contentShape(Rectangle())
    }
}

private extension Stem {
    var icon: String {
        switch self {
        case .bass: return "tuningfork"
        case .other: return "pianokeys"
        case .vocals: return "mic.fill"
        }
    }
}
