import AppKit
import Foundation

struct SavedLoop: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var start: Double
    var end: Double
}

struct Song: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var artist: String
    /// What was typed to get it: a link or a search.
    var source: String
    /// "Spotify" or "YouTube".
    var origin: String
    /// File name inside the library folder.
    var file: String
    var added = Date()
    var duration: Double = 0
    var bpm: Double?
    /// Seconds to the start of bar 1. Bars before it number 0 and below.
    var downbeat: Double = 0
    var confidence: Double = 0
    var loops: [SavedLoop] = []
    var speed: Double = 1
    var filter: Double = 0.5
    var mutedStems: Set<Stem>?
}

// MARK: The beat grid

extension Song {
    var beatSeconds: Double? { bpm.flatMap { $0 > 0 ? 60 / $0 : nil } }
    var barSeconds: Double? { beatSeconds.map { $0 * 4 } }
    var tempoIsShaky: Bool { bpm != nil && confidence < Tempo.minConfidence }

    func nearestBeat(_ t: Double) -> Double {
        guard let p = beatSeconds else { return t }
        var k = ((t - downbeat) / p).rounded()
        if downbeat + k * p < 0 { k += 1 }
        return downbeat + k * p
    }

    func barStart(containing t: Double) -> Double {
        guard let b = barSeconds else { return t }
        let s = downbeat + ((t - downbeat) / b).rounded(.down) * b
        return s < 0 ? s + b : s
    }

    /// 1-based bar and beat at a time.
    func position(_ t: Double) -> (bar: Int, beat: Int)? {
        guard let p = beatSeconds else { return nil }
        let k = Int(((t - downbeat) / p + 0.001).rounded(.down))
        let bar = Int((Double(k) / 4).rounded(.down))
        return (bar + 1, k - bar * 4 + 1)
    }

    func loopName(_ r: ClosedRange<Double>) -> String {
        guard let a = position(r.lowerBound), let b = position(r.upperBound - 0.01) else {
            return "\(clock(r.lowerBound)) to \(clock(r.upperBound))"
        }
        return a.bar == b.bar ? "Bar \(a.bar)" : "Bars \(a.bar) to \(b.bar)"
    }
}

func clock(_ t: Double, tenths: Bool = false) -> String {
    let t = max(0, t)
    let m = Int(t) / 60, s = t - Double(m * 60)
    return tenths ? String(format: "%d:%04.1f", m, s) : String(format: "%d:%02d", m, Int(s))
}

// MARK: Store

@MainActor final class Library: ObservableObject {
    @Published private(set) var songs: [Song] = []

    static let folder: URL = {
        let url = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Music/Woodshed", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private var indexURL: URL { Self.folder.appending(path: "library.json") }

    init() { load() }

    func url(for song: Song) -> URL { Self.folder.appending(path: song.file) }

    func add(_ song: Song) { songs.insert(song, at: 0); save() }

    func update(_ song: Song) {
        guard let i = songs.firstIndex(where: { $0.id == song.id }), songs[i] != song else { return }
        songs[i] = song
        save()
    }

    /// Moves the audio to the Trash (recoverable) and drops the entry.
    func remove(_ song: Song) {
        try? FileManager.default.trashItem(at: url(for: song), resultingItemURL: nil)
        songs.removeAll { $0.id == song.id }
        save()
    }

    private func load() {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: indexURL), let s = try? d.decode([Song].self, from: data) else { return }
        songs = s
    }

    private func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        if let data = try? e.encode(songs) { try? data.write(to: indexURL, options: .atomic) }
    }
}

enum Stem: String, CaseIterable, Codable {
    case bass = "Bass", other = "Other", vocals = "Vocals"
}
