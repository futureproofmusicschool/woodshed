import AppKit
import SwiftUI

@main
struct WoodshedApp: App {
    @StateObject private var model = AppModel()

    init() { FP.registerFonts() }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model, library: model.library, fetcher: model.fetcher, player: model.player)
                .frame(minWidth: 1040, minHeight: 680)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
    }
}

@MainActor final class AppModel: ObservableObject {
    let library = Library()
    let player = Player()
    let fetcher = Fetcher()
    let stems = StemJob()

    @Published var selection: Song.ID? { didSet { if selection != oldValue { open() } } }
    @Published private(set) var song: Song?
    @Published var openError: String?
    /// The song waiting for a yes in the delete dialog.
    @Published var confirmDelete: Song?
    /// The song whose title is being edited in the rename dialog.
    @Published var renaming: Song?
    /// Taps in the current tap-tempo run, for the counter next to the Tap button.
    @Published private(set) var tapCount = 0
    /// Dragged loop edges snap to the beat grid. Remembered between launches.
    @Published var snapEdges = UserDefaults.standard.bool(forKey: "snapEdges") {
        didSet { UserDefaults.standard.set(snapEdges, forKey: "snapEdges") }
    }
    private var taps: [Date] = []
    private var keyMonitor: Any?

    init() {
        fetcher.onSong = { [weak self] s in
            self?.library.add(s)
            self?.selection = s.id
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stems.shutdown()
                self?.saveSettings()
            }
        }
        installKeys()
    }

    private func open() {
        saveSettings()
        player.pause()
        guard let id = selection, let s = library.songs.first(where: { $0.id == id }) else { song = nil; return }
        do {
            try player.load(library.url(for: s))
            player.speed = s.speed
            player.filter = s.filter
            song = s
            restoreStems()
            openError = nil
            releaseFocus()
        } catch {
            song = nil
            openError = "Couldn't open “\(s.title)”: \(error.localizedDescription)"
        }
    }

    private func restoreStems() {
        guard let song else { return }
        let folder = StemJob.folder(for: song.id)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        do {
            try player.loadStems(folder, muted: song.mutedStems ?? [])
            stems.errors[song.id] = nil
        } catch {
            stems.errors[song.id] = "Couldn’t load saved stems. Split again to repair them."
        }
    }

    func splitStems() {
        guard let song, !player.hasStems else { return }
        releaseFocus()
        stems.start(song, source: library.url(for: song)) { [weak self] in
            if self?.song?.id == song.id { self?.restoreStems() }
        }
    }

    func setMuted(_ muted: Set<Stem>) {
        player.setMuted(muted)
        edit { $0.mutedStems = muted }
    }

    /// Space plays and stops. Stopping leaves the playhead and the view where they are, and the
    /// next press carries on from there. Return goes back to the loop start.
    func togglePlay() {
        releaseFocus()
        if player.isPlaying {
            player.pause()
        } else {
            player.play()
        }
    }

    /// Takes the keyboard away from any text box, so Space and the other keys reach the player.
    func releaseFocus() {
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    func edit(_ change: (inout Song) -> Void) {
        guard var s = song else { return }
        change(&s)
        song = s
        library.update(s)
    }

    func saveSettings() {
        guard song != nil else { return }
        let speed = player.speed, filter = player.filter
        edit { $0.speed = speed; $0.filter = filter }
    }

    /// Renames a song in the library. The audio file keeps its name; only the title changes.
    func rename(_ id: Song.ID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if song?.id == id {
            edit { $0.title = t }
        } else if var s = library.songs.first(where: { $0.id == id }) {
            s.title = t
            library.update(s)
        }
    }

    func delete(_ s: Song) {
        if selection == s.id { selection = nil }
        if stems.running == s.id { stems.cancel() }
        let folder = StemJob.folder(for: s.id)
        if FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        }
        library.remove(s)
    }

    // MARK: Tap tempo

    /// Tap along with the beat. From the second tap on, the BPM is the average gap over the whole
    /// run of taps, so the more you tap the steadier it gets, which matters with live drummers.
    /// A pause of more than 2 seconds starts a new run. Taps are timed against the clock, so at
    /// a slower playback speed the result is scaled back up to the song's own tempo.
    func tapTempo() {
        let now = Date()
        if let last = taps.last, now.timeIntervalSince(last) > 2 { taps.removeAll() }
        taps.append(now)
        if taps.count > 32 { taps.removeFirst() }
        tapCount = taps.count
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.05) { [weak self] in
            guard let self, let last = self.taps.last, Date().timeIntervalSince(last) > 2 else { return }
            self.taps.removeAll()
            self.tapCount = 0
        }
        guard taps.count >= 2 else { return }
        let gap = now.timeIntervalSince(taps[0]) / Double(taps.count - 1)
        guard gap > 0 else { return }
        let bpm = (60 / (gap * player.speed) * 10).rounded() / 10
        guard (30...300).contains(bpm) else { return }
        edit { $0.bpm = bpm }
    }

    // MARK: Loops

    func loopBars(_ bars: Int) {
        guard let s = song, let bar = s.barSeconds else { return }
        let now = player.time
        let start = player.loopOn && player.loop?.contains(now) == true ? player.loop!.lowerBound : s.barStart(containing: now)
        player.setLoop(start...(start + Double(bars) * bar))
    }

    func resizeLoop(_ factor: Double) {
        guard let l = player.loop else { return }
        let len = (l.upperBound - l.lowerBound) * factor
        guard len > 0.05 else { return }
        player.setLoop(l.lowerBound...(l.lowerBound + len), on: player.loopOn)
    }

    func shiftLoop(_ direction: Double) {
        guard let l = player.loop else { return }
        let len = l.upperBound - l.lowerBound
        let a = l.lowerBound + direction * len
        guard a >= -0.001, a + len <= player.duration + 0.001 else { return }
        player.setLoop(max(0, a)...(max(0, a) + len), on: player.loopOn)
        if player.loopOn { player.toLoopStart() }
    }

    /// Moves one loop edge by a small step, keeping the loop at least 50 ms long.
    func nudgeLoop(start ds: Double = 0, end de: Double = 0) {
        guard let l = player.loop else { return }
        let a = max(0, min(l.lowerBound + ds, l.upperBound + de - 0.05))
        let b = min(player.duration, max(l.upperBound + de, a + 0.05))
        player.setLoop(a...b, on: player.loopOn)
    }

    func saveLoop() {
        guard let l = player.loop, let s = song else { return }
        guard !s.loops.contains(where: { abs($0.start - l.lowerBound) < 0.0005 && abs($0.end - l.upperBound) < 0.0005 }) else { return }
        edit { $0.loops.append(SavedLoop(name: s.loopName(l), start: l.lowerBound, end: l.upperBound)); $0.loops.sort { $0.start < $1.start } }
    }

    func stepBar(_ direction: Double) {
        let step = song?.barSeconds ?? 5
        player.seek(max(0, min(player.duration, player.time + direction * step)))
    }

    // MARK: Keys (ignored while typing in a text field)

    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, self.song != nil else { return e }
                // A dialog is up (rename, delete): its keys are its own.
                if NSApp.keyWindow?.sheetParent != nil || NSApp.modalWindow != nil { return e }
                let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
                if !mods.intersection([.command, .control]).isEmpty { return e }
                // Typing in a text box: leave every key alone, except Space in an empty box
                // (a leading space is never what you meant) and Escape, which leaves the box.
                if let text = NSApp.keyWindow?.firstResponder as? NSText {
                    if e.keyCode == 53 { self.releaseFocus(); return nil }
                    guard e.keyCode == 49, mods.isEmpty, text.string.trimmingCharacters(in: .whitespaces).isEmpty else { return e }
                    self.togglePlay()
                    return nil
                }
                if self.player.editingEnd, mods == [.shift, .option], e.keyCode == 123 || e.keyCode == 124 {
                    self.player.stepAttack(forward: e.keyCode == 124)
                    return nil
                }
                // Loop edges: Shift + arrows move the start, Option + arrows move the end, 10 ms per
                // press (hold to keep going).
                if e.keyCode == 123 || e.keyCode == 124, mods == .shift || mods == .option {
                    let step = e.keyCode == 123 ? -0.01 : 0.01
                    if mods == .shift { self.nudgeLoop(start: step) } else { self.nudgeLoop(end: step) }
                    return nil
                }
                if mods.contains(.option) { return e }
                switch e.keyCode {
                case 49: self.togglePlay(); return nil                // space
                case 123: self.stepBar(-1); return nil                // left
                case 124: self.stepBar(1); return nil                 // right
                case 36: self.player.toLoopStart(); return nil        // return
                case 51, 117: self.confirmDelete = self.song; return nil  // delete, forward delete
                default: break
                }
                switch e.charactersIgnoringModifiers?.lowercased() {
                case "e": if !e.isARepeat { self.player.toggleEndEditor() }; return nil
                case "j": if !e.isARepeat { self.player.toggleJoin() }; return nil
                case "l": self.player.setLoopOn(!self.player.loopOn); return nil
                case "t": self.tapTempo(); return nil
                case "[": self.shiftLoop(-1); return nil
                case "]": self.shiftLoop(1); return nil
                case "-": self.resizeLoop(0.5); return nil
                case "=": self.resizeLoop(2); return nil
                case "1": self.loopBars(1); return nil
                case "2": self.loopBars(2); return nil
                case "4": self.loopBars(4); return nil
                case "8": self.loopBars(8); return nil
                default: return e
                }
            }
        }
    }
}
