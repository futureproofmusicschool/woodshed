import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: Library
    @ObservedObject var fetcher: Fetcher
    @ObservedObject var player: Player
    @State private var input = ""
    @State private var confirmDelete: Song?

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                getBox.padding(12)
                Divider()
                List(selection: $model.selection) {
                    ForEach(library.songs) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.body.weight(.medium)).lineLimit(1)
                            HStack(spacing: 6) {
                                Text(s.artist).lineLimit(1)
                                Spacer(minLength: 4)
                                if let bpm = s.bpm { Text("\(bpm.formatted(.number.precision(.fractionLength(0...1)))) BPM") }
                                Image(systemName: s.origin == "Spotify" ? "dot.radiowaves.left.and.right" : "play.rectangle")
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .tag(s.id)
                        .contextMenu { Button("Move to Trash…", role: .destructive) { confirmDelete = s } }
                    }
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300)
        } detail: {
            if model.song != nil {
                SongView(model: model, player: player)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(.secondary)
                    Text(model.openError ?? "Type a song name, or paste a Spotify or YouTube link, then press Get.")
                        .foregroundStyle(model.openError == nil ? Color.secondary : Color.red)
                        .multilineTextAlignment(.center).frame(maxWidth: 420)
                    Text("Spotify links are recorded from the Spotify app in real time, muted. YouTube links and song names download in seconds.")
                        .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center).frame(maxWidth: 420)
                }
            }
        }
        .navigationTitle(model.song?.title ?? "Woodshed")
        .confirmationDialog("Move “\(confirmDelete?.title ?? "")” to the Trash?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Move to Trash", role: .destructive) { if let s = confirmDelete { model.delete(s) }; confirmDelete = nil }
        } message: { Text("The audio file goes to the Trash, so you can still get it back from there.") }
    }

    private var getBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Song name, Spotify or YouTube link", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(get)
                Button("Get", action: get)
                    .keyboardShortcut(.defaultAction)
                    .disabled(fetcher.busy || input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if fetcher.busy {
                VStack(alignment: .leading, spacing: 5) {
                    Text(fetcher.status ?? "Working…").font(.caption).lineLimit(2)
                    HStack {
                        if let p = fetcher.progress { ProgressView(value: p) } else { ProgressView().controlSize(.small) }
                        Button("Cancel", action: fetcher.cancel).controlSize(.small)
                    }
                }
            }
            if let e = fetcher.error {
                Text(e).font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func get() {
        fetcher.get(input)
        if fetcher.busy { input = "" }
    }
}

struct SongView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var player: Player
    @State private var zoomSeconds: Double = 16
    @State private var bpmText = ""

    private var song: Song { model.song! }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !player.isPlaying)) { _ in
                    let _ = player.moves
                    let t = player.time
                    VStack(alignment: .leading, spacing: 8) {
                        WaveView(peaks: player.peaks, duration: player.duration, window: 0...max(0.1, player.duration), time: t,
                                 song: song, loop: player.loop, loopOn: player.loopOn, overview: true,
                                 onSeek: player.seek, onLoop: { player.setLoop($0) }, onAdjust: { player.setLoop($0, on: player.loopOn) })
                            .frame(height: 54)
                        WaveView(peaks: player.peaks, duration: player.duration, window: zoomWindow(t), time: t,
                                 song: song, loop: player.loop, loopOn: player.loopOn,
                                 onSeek: player.seek, onLoop: { player.setLoop($0) }, onAdjust: { player.setLoop($0, on: player.loopOn) })
                            .frame(height: 210)
                        transport(t)
                    }
                }
                loopControls
                HStack(alignment: .top, spacing: 36) { speedControl; filterControl }
                Text("Keys: Space play/pause · L loop on/off · 1 2 4 8 loop that many bars · [ ] move loop · - = halve/double · ← → one bar · Return back to loop start. Drag on the waveform to loop any stretch (Option to skip snapping), then drag the loop edges to make it exact.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .padding(22)
        }
        .onAppear { bpmText = bpmString }
        .onChange(of: song.id) { bpmText = bpmString }
        .onChange(of: song.bpm) { bpmText = bpmString }
    }

    private func zoomWindow(_ t: Double) -> ClosedRange<Double> {
        let d = player.duration, span = min(zoomSeconds, max(0.1, d))
        let start = max(0, min(d - span, t - span * 0.3))
        return start...(start + span)
    }

    // MARK: Header and tempo

    private var bpmString: String { song.bpm.map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? "" }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(.title.weight(.semibold)).lineLimit(1)
                Text("\(song.artist) · \(song.origin) · \(clock(song.duration))").foregroundStyle(.secondary)
            }
            Spacer()
            tempoBox
        }
    }

    private var tempoBox: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 6) {
                Text("BPM").foregroundStyle(.secondary)
                TextField("", text: $bpmText).frame(width: 64).textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if let v = Double(bpmText.replacingOccurrences(of: ",", with: ".")), (30...300).contains(v) { model.edit { $0.bpm = v } }
                        else { bpmText = bpmString }
                    }
                Button("½") { model.edit { s in s.bpm = s.bpm.map { $0 / 2 } } }.help("Half tempo")
                Button("×2") { model.edit { s in s.bpm = s.bpm.map { $0 * 2 } } }.help("Double tempo")
            }
            HStack(spacing: 6) {
                Text("Grid").foregroundStyle(.secondary)
                Button { model.edit { $0.downbeat -= 0.005 } } label: { Image(systemName: "chevron.left") }.help("Nudge the grid 5 ms earlier")
                Button { model.edit { $0.downbeat += 0.005 } } label: { Image(systemName: "chevron.right") }.help("Nudge the grid 5 ms later")
                Text("Beat 1").foregroundStyle(.secondary).padding(.leading, 6)
                Button { model.edit { s in s.downbeat -= s.beatSeconds ?? 0 } } label: { Image(systemName: "chevron.left") }.help("Bar lines one beat earlier")
                Button { model.edit { s in s.downbeat += s.beatSeconds ?? 0 } } label: { Image(systemName: "chevron.right") }.help("Bar lines one beat later")
                Button("Bar 1 here") {
                    let t = player.time
                    model.edit { s in s.downbeat = s.nearestBeat(t) }
                }.help("Make the beat nearest the playhead the start of bar 1")
            }
            .disabled(song.bpm == nil)
            if song.bpm == nil {
                Text("No steady tempo found. Type the BPM to get a grid.").font(.caption).foregroundStyle(.orange)
            } else if song.tempoIsShaky {
                Text("Tempo is a guess. Check the grid against the kick.").font(.caption).foregroundStyle(.orange)
            }
        }
        .controlSize(.small)
    }

    // MARK: Transport

    private func transport(_ t: Double) -> some View {
        HStack(spacing: 14) {
            Button(action: player.toggle) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 46, height: 34)
            }
            .buttonStyle(.borderedProminent).tint(Palette.ahead)
            Button(action: player.toLoopStart) { Image(systemName: "backward.end.fill") }.help("Back to the loop start (or the top)")
            if let pos = song.position(t) {
                Text("Bar \(pos.bar) · \(pos.beat)").font(.system(.title3, design: .monospaced))
            }
            Text("\(clock(t, tenths: true)) / \(clock(player.duration))").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            Spacer()
            Text("Zoom").foregroundStyle(.secondary)
            Slider(value: Binding(get: { -log2(zoomSeconds) }, set: { zoomSeconds = pow(2, -$0) }), in: -log2(120.0)...(-log2(3.0)))
                .frame(width: 140)
            Text("\(Int(zoomSeconds)) s").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
        }
    }

    // MARK: Loops

    private var loopControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Toggle("Loop", isOn: Binding(get: { player.loopOn }, set: { player.setLoopOn($0) }))
                    .toggleStyle(.button).tint(Palette.loop).disabled(player.loop == nil)
                Text("Bars").foregroundStyle(.secondary).padding(.leading, 6)
                ForEach([1, 2, 4, 8, 16], id: \.self) { n in
                    Button("\(n)") { model.loopBars(n) }.disabled(song.bpm == nil)
                }
                Divider().frame(height: 18)
                Button("½") { model.resizeLoop(0.5) }.help("Halve the loop")
                Button("×2") { model.resizeLoop(2) }.help("Double the loop")
                Button { model.shiftLoop(-1) } label: { Image(systemName: "arrow.left.to.line") }.help("Move the loop back by its length")
                Button { model.shiftLoop(1) } label: { Image(systemName: "arrow.right.to.line") }.help("Move the loop on by its length")
                Divider().frame(height: 18)
                Button("Save loop", action: model.saveLoop).disabled(player.loop == nil)
                Button("Clear") { player.setLoop(nil) }.disabled(player.loop == nil)
                Spacer()
                if let l = player.loop {
                    Text("\(song.loopName(l)) · \(String(format: "%.2f", l.upperBound - l.lowerBound)) s").font(.callout).foregroundStyle(.secondary)
                }
            }
            .disabled(player.peaks.isEmpty)
            if player.loop != nil {
                HStack(spacing: 6) {
                    Text("Fine-tune").foregroundStyle(.secondary)
                    Text("Start").foregroundStyle(.secondary).padding(.leading, 4)
                    Button { model.nudgeLoop(start: -0.01) } label: { Image(systemName: "chevron.left") }.help("Loop start 10 ms earlier")
                    Button { model.nudgeLoop(start: 0.01) } label: { Image(systemName: "chevron.right") }.help("Loop start 10 ms later")
                    Text("End").foregroundStyle(.secondary).padding(.leading, 8)
                    Button { model.nudgeLoop(end: -0.01) } label: { Image(systemName: "chevron.left") }.help("Loop end 10 ms earlier")
                    Button { model.nudgeLoop(end: 0.01) } label: { Image(systemName: "chevron.right") }.help("Loop end 10 ms later")
                    Text("Drag the yellow edges on the waveform, or nudge 10 ms at a time. Shift-drag snaps to the beat.")
                        .font(.caption).foregroundStyle(.tertiary).padding(.leading, 8)
                }
                .controlSize(.small)
            }
            if !song.loops.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(song.loops) { l in
                            let active = player.loop.map { abs($0.lowerBound - l.start) < 0.01 && abs($0.upperBound - l.end) < 0.01 } ?? false
                            Button(l.name) { player.setLoop(l.start...l.end) }
                                .buttonStyle(.bordered).tint(active ? Palette.loop : nil)
                                .contextMenu { Button("Delete", role: .destructive) { model.edit { $0.loops.removeAll { $0.id == l.id } } } }
                        }
                    }
                }
            }
        }
        .controlSize(.regular)
    }

    // MARK: Speed and filter

    private var speedControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Speed").font(.headline)
                Text("\(Int((player.speed * 100).rounded()))%").font(.headline.monospacedDigit())
                if let bpm = song.bpm, abs(player.speed - 1) > 0.001 {
                    Text("(\(String(format: "%.1f", bpm * player.speed)) BPM, same pitch)").foregroundStyle(.secondary)
                }
            }
            Slider(value: $player.speed, in: 0.25...1.25, step: 0.01).frame(width: 300)
            HStack(spacing: 6) {
                ForEach([0.5, 0.6, 0.75, 0.85, 0.9, 1.0], id: \.self) { v in
                    Button("\(Int(v * 100))") { player.speed = v }.controlSize(.small)
                }
            }
        }
    }

    private var filterControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Filter").font(.headline)
                Text(Filter.label(player.filter)).foregroundStyle(abs(player.filter - 0.5) < Filter.deadZone ? .secondary : Palette.loop)
            }
            Slider(value: $player.filter, in: 0...1) {
                EmptyView()
            } minimumValueLabel: {
                Text("Low-pass").font(.caption)
            } maximumValueLabel: {
                Text("High-pass").font(.caption)
            }
            .frame(width: 340)
            HStack(spacing: 6) {
                Button("Open") { player.filter = 0.5 }
                Button("Cut the bass") { player.filter = 0.70 }.help("High-pass around 150 Hz: takes the bass out so you can play it yourself")
                Button("Bass only") { player.filter = 0.12 }.help("Low-pass around 250 Hz: hear just the bass line")
            }
            .controlSize(.small)
        }
    }
}
