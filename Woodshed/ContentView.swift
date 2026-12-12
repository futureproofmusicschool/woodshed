import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: Library
    @ObservedObject var fetcher: Fetcher
    @ObservedObject var player: Player

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model, library: library, fetcher: fetcher)
                .frame(width: 290)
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
        .background(FPBackground())
        .foregroundStyle(FP.ink)
        .confirmationDialog("Delete “\(model.confirmDelete?.title ?? "")”?", isPresented: Binding(get: { model.confirmDelete != nil }, set: { if !$0 { model.confirmDelete = nil } })) {
            Button("Move to Trash", role: .destructive) { if let s = model.confirmDelete { model.delete(s) }; model.confirmDelete = nil }
        } message: { Text("The audio file goes to the Trash, so you can still get it back from there.") }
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
            VStack(alignment: .leading, spacing: FP.s1) {
                Text("Futureproof").fpKicker()
                Text("Woodshed").fpTitle()
            }
            .padding(.top, 34)

            VStack(alignment: .leading, spacing: FP.s2) {
                HStack(spacing: FP.s2) {
                    FPField(placeholder: "Song name, Spotify or YouTube link", text: $input, onSubmit: get)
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

/// Active item = purple indicator and white text, never a filled purple block.
private struct SongRow: View {
    let song: Song
    let selected: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: FP.s3) {
            RoundedRectangle(cornerRadius: 1).fill(selected ? FP.purple : .clear).frame(width: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(FP.satoshi(14, .bold)).foregroundStyle(selected ? FP.white : FP.ink).lineLimit(1)
                HStack(spacing: FP.s2) {
                    Text(song.artist).lineLimit(1)
                    Spacer(minLength: FP.s1)
                    if let bpm = song.bpm { Text("\(bpm.formatted(.number.precision(.fractionLength(0...1)))) BPM").monospacedDigit() }
                    Text(song.origin)
                }
                .fpCaption()
            }
        }
        .padding(.vertical, FP.s2)
        .padding(.trailing, FP.s3)
        .background(RoundedRectangle(cornerRadius: FP.radiusSm).fill(selected || hover ? FP.glass : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

// MARK: The song

struct SongView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var player: Player
    @State private var zoomSeconds: Double = 16
    @State private var bpmText = ""
    /// Where a Command-drag left the close-up. It stays there until the playhead goes somewhere
    /// outside it, then the view follows the playhead again.
    @State private var pinnedStart: Double?
    @State private var panning = false
    /// Playhead at the last jump, so loop edits that leave the playhead alone don't move the view.
    @State private var lastMoveTime: Double = 0
    @State private var showKeys = false

    private var song: Song { model.song! }

    var body: some View {
        // No scrolling: everything has a fixed height except the close-up, which takes what's left.
        VStack(alignment: .leading, spacing: FP.s3) {
            header
            waveCard
            mixCard
        }
        .padding(.horizontal, FP.s5)
        .padding(.top, 28)
        .padding(.bottom, FP.s4)
        .onAppear { bpmText = bpmString }
        .onChange(of: song.id) { bpmText = bpmString; pinnedStart = nil }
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

    /// The close-up follows the playhead, unless it has been dragged somewhere. A dragged view
    /// holds while stopped, and while playing as long as the playhead is inside it.
    private func zoomWindow(_ t: Double) -> ClosedRange<Double> {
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
        HStack(alignment: .bottom, spacing: FP.s5) {
            VStack(alignment: .leading, spacing: FP.s1) {
                Text("\(song.origin) · \(clock(song.duration))").fpKicker()
                Text(song.title).fpTitle().lineLimit(1)
                Text(song.artist).fpSmall()
            }
            Spacer(minLength: 0)
            tempoBox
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
            if song.bpm == nil {
                Text("No steady tempo found. Type the BPM to get a grid.").fpCaption(FP.amber)
            } else if song.tempoIsShaky {
                Text("Tempo is a guess. Check the grid against the drums.").fpCaption(FP.amber)
            }
        }
    }

    // MARK: Waveform and transport

    private var waveCard: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !player.isPlaying)) { _ in
            let _ = player.moves
            let t = player.time
            VStack(alignment: .leading, spacing: FP.s3) {
                FPScreen(caption: "Whole song") {
                    WaveView(left: player.peaksL, right: player.peaksR, duration: player.duration, window: 0...max(0.1, player.duration), time: t,
                             song: song, loop: player.loop, loopOn: player.loopOn, overview: true,
                             onSeek: seek, onLoop: { player.setLoop($0) }, onAdjust: { player.setLoop($0, on: player.loopOn) })
                        .frame(height: 44)
                }
                FPScreen(caption: "Close up") {
                    HStack(spacing: FP.s2) {
                        Text("Zoom").font(FP.satoshi(9, .bold)).tracking(1).textCase(.uppercase).foregroundStyle(FP.dim)
                        FPFader(value: Binding(get: { -log2(zoomSeconds) }, set: { zoomSeconds = pow(2, -$0) }), range: -log2(120.0)...(-log2(3.0)))
                            .frame(width: 120)
                        Text("\(Int(zoomSeconds)) s").font(FP.satoshi(10, .medium)).monospacedDigit().foregroundStyle(FP.ink).frame(width: 34, alignment: .trailing)
                    }
                } content: {
                    WaveView(left: player.peaksL, right: player.peaksR, duration: player.duration, window: zoomWindow(t), time: t,
                             song: song, loop: player.loop, loopOn: player.loopOn,
                             onSeek: seek, onLoop: { player.setLoop($0) }, onAdjust: { player.setLoop($0, on: player.loopOn) },
                             onPan: pan)
                        .frame(minHeight: 64, maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity)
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
            Spacer()
            Button { showKeys.toggle() } label: { Image(systemName: "keyboard") }
                .buttonStyle(FPButton(kind: .ghost, size: .icon)).help("Keys and mouse")
                .popover(isPresented: $showKeys, arrowEdge: .bottom) { keysHelp }
        }
    }

    private var keysHelp: some View {
        VStack(alignment: .leading, spacing: FP.s2) {
            Text("Keys and mouse").fpKicker()
            ForEach([
                ("Space", "Play and stop. Stopping leaves everything where it is; the next play starts the loop from the top."),
                ("Return", "Back to the loop start"),
                ("← →", "One bar back or on"),
                ("L", "Loop on or off"),
                ("1 2 4 8", "Loop that many bars from the playhead"),
                ("[ ]", "Move the loop back or on by its length"),
                ("- =", "Halve or double the loop"),
                ("Shift ← →", "Loop start 10 ms earlier or later"),
                ("Option ← →", "Loop end 10 ms earlier or later"),
                ("T", "Tap the tempo"),
                ("Drag", "With no loop yet, drag across the waveform to loop that stretch (Option skips the grid). With a loop, drag its purple edges; Shift snaps to the beat. Clicks only move the playhead."),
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
    private var loopControls: some View {
        VStack(alignment: .leading, spacing: FP.s2) {
            HStack(spacing: FP.s2) {
                Text("Loop").fpKicker().fixedSize().frame(width: 52, alignment: .leading)
                Button(player.loopOn ? "Loop on" : "Loop off") { player.setLoopOn(!player.loopOn) }
                    .buttonStyle(FPButton(active: player.loopOn)).disabled(player.loop == nil).help("L")
                divider
                Text("Bars").fpCaption().fixedSize()
                ForEach([1, 2, 4, 8, 16, 32], id: \.self) { n in
                    Button("\(n)") { model.loopBars(n) }.buttonStyle(FPButton(size: .icon)).disabled(song.bpm == nil)
                }
                divider
                Button("½") { model.resizeLoop(0.5) }.buttonStyle(FPButton(size: .icon)).help("Halve the loop (-)")
                Button("×2") { model.resizeLoop(2) }.buttonStyle(FPButton(size: .icon)).help("Double the loop (=)")
                Button { model.shiftLoop(-1) } label: { Image(systemName: "arrow.left.to.line") }.buttonStyle(FPButton(size: .icon)).help("Move the loop back by its length ([)")
                Button { model.shiftLoop(1) } label: { Image(systemName: "arrow.right.to.line") }.buttonStyle(FPButton(size: .icon)).help("Move the loop on by its length (])")
                Spacer(minLength: 0)
            }
            .disabled(player.peaksL.isEmpty)
            // Always shown, so nothing appears or moves when a loop is set; greyed out until then.
            HStack(spacing: FP.s1) {
                Text("Edges").fpKicker().fixedSize().frame(width: 52, alignment: .leading).padding(.trailing, FP.s1)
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
                    Button("Save loop", action: model.saveLoop).buttonStyle(FPButton())
                    Button("Clear") { player.setLoop(nil) }.buttonStyle(FPButton(kind: .ghost))
                }
                .disabled(player.loop == nil)
            }
            if !song.loops.isEmpty {
                HStack(spacing: FP.s2) {
                    Text("Saved").fpKicker().fixedSize().frame(width: 52, alignment: .leading)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: FP.s2) {
                            ForEach(song.loops) { l in
                                let active = player.loop.map { abs($0.lowerBound - l.start) < 0.01 && abs($0.upperBound - l.end) < 0.01 } ?? false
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
                Text("Low-pass ← → High-pass").fpCaption().lineLimit(1)
                Spacer(minLength: FP.s2)
                Text(Filter.label(player.filter)).font(FP.satoshi(14, .bold))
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
