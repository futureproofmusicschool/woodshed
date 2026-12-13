import AppKit
import Foundation

enum FetchError: LocalizedError {
    case message(String)
    case cancelled
    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .cancelled: return "Cancelled."
        }
    }
}

/// What was typed into the box.
enum Source: Equatable {
    case spotify(trackID: String)
    case youtube(String)
    case search(String)

    static func parse(_ raw: String) -> Result<Source, FetchError> {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return .failure(.message("Type a song name or paste a link.")) }
        if let id = match(#"spotify:track:([A-Za-z0-9]+)"#, s) ?? match(#"open\.spotify\.com/(?:intl-[a-z-]+/)?track/([A-Za-z0-9]+)"#, s) {
            return .success(.spotify(trackID: id))
        }
        if s.contains("spotify.com") || s.hasPrefix("spotify:") {
            return .failure(.message("That's a Spotify album or playlist. Paste a link to one track (Share > Copy Song Link)."))
        }
        if let url = URL(string: s), let host = url.host?.lowercased(), host.contains("youtube.com") || host.contains("youtu.be") {
            return .success(.youtube(s))
        }
        if s.hasPrefix("http") { return .failure(.message("Woodshed takes Spotify and YouTube links.")) }
        return .success(.search(s))
    }

    private static func match(_ pattern: String, _ s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }
}

/// Gets a song into the library: records it from Spotify, or downloads it from YouTube,
/// then finds its tempo.
@MainActor final class Fetcher: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var status: String?
    @Published private(set) var progress: Double?
    @Published var error: String?

    var onSong: ((Song) -> Void)?
    private var task: Task<Void, Never>?
    private var process: Process?
    private var recorder: SpotifyRecorder?

    func get(_ input: String) {
        guard !busy else { return }
        let source: Source
        switch Source.parse(input) {
        case .failure(let e): error = e.localizedDescription; return
        case .success(let s): source = s
        }
        error = nil
        busy = true
        status = "Starting…"
        progress = nil
        let typed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        task = Task {
            do {
                var song = try await fetch(source, typed)
                status = "Finding the tempo…"
                progress = nil
                let url = Library.folder.appending(path: song.file)
                let result = try await Task.detached(priority: .userInitiated) { try Analysis.run(url) }.value
                song.duration = result.duration
                if let t = result.tempo {
                    song.bpm = t.bpm
                    song.downbeat = t.offset
                    song.confidence = t.confidence
                }
                onSong?(song)
            } catch FetchError.cancelled {
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
            status = nil
            progress = nil
            process = nil
            recorder = nil
        }
    }

    func cancel() {
        process?.terminate()
        recorder?.cancel()
        task?.cancel()
    }

    private func fetch(_ source: Source, _ typed: String) async throws -> Song {
        switch source {
        case .spotify(let id):
            let file = "\(UUID().uuidString).m4a"
            let rec = SpotifyRecorder()
            recorder = rec
            status = "Opening Spotify…"
            let info = try await rec.record(trackID: id, to: Library.folder.appending(path: file)) { [weak self] pos, dur in
                self?.status = "Recording from Spotify (muted)  \(clock(pos)) / \(clock(dur))"
                self?.progress = dur > 0 ? pos / dur : nil
            }
            return Song(title: info.name, artist: info.artist, source: typed, origin: "Spotify", file: file)
        case .youtube(let link):
            return try await download(link, typed: typed)
        case .search(let words):
            return try await download("ytsearch1:\(words) audio", typed: typed)
        }
    }

    // MARK: YouTube

    private static let ytdlp = ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"].first { FileManager.default.isExecutableFile(atPath: $0) }

    private func download(_ target: String, typed: String) async throws -> Song {
        guard let tool = Self.ytdlp else {
            throw FetchError.message("YouTube downloads need yt-dlp. In Terminal: brew install yt-dlp")
        }
        status = target.hasPrefix("ytsearch") ? "Searching YouTube…" : "Downloading from YouTube…"
        let stem = UUID().uuidString
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = [
            "--no-playlist", "--no-simulate", "--progress", "--newline",
            // m4a only: macOS plays it natively, so no ffmpeg needed.
            "-f", "bestaudio[ext=m4a]/bestaudio[ext=mp4]/best[ext=mp4]",
            "--print", "video:T=%(title)s",
            "--print", "video:A=%(artist,creator,uploader|)s",
            "--print", "after_move:F=%(filepath)s",
            "-o", Library.folder.path + "/\(stem).%(ext)s",
            target,
        ]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        process = p
        try p.run()

        var title = "", artist = "", path = "", tail = [String]()
        let percent = try NSRegularExpression(pattern: #"\[download\]\s+([0-9.]+)%"#)
        for try await line in pipe.fileHandleForReading.bytes.lines {
            if line.hasPrefix("T=") { title = String(line.dropFirst(2)); status = "Downloading “\(title)”…" }
            else if line.hasPrefix("A=") { artist = String(line.dropFirst(2)) }
            else if line.hasPrefix("F=") { path = String(line.dropFirst(2)) }
            else if let m = percent.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                    let r = Range(m.range(at: 1), in: line), let v = Double(line[r]) { progress = v / 100 }
            else { tail.append(line); if tail.count > 6 { tail.removeFirst() } }
        }
        p.waitUntilExit()
        if Task.isCancelled || p.terminationReason == .uncaughtSignal {
            if !path.isEmpty { try? FileManager.default.removeItem(atPath: path) }
            throw FetchError.cancelled
        }
        guard p.terminationStatus == 0, !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            let why = tail.last(where: { $0.contains("ERROR") }) ?? tail.last ?? "no details"
            throw FetchError.message("YouTube download failed: \(why)")
        }
        let (t, a) = Self.tidy(title: title, uploader: artist)
        return Song(title: t, artist: a, source: typed, origin: "YouTube", file: (path as NSString).lastPathComponent)
    }

    /// "Daft Punk - Around the World (Official Audio)" by "Daft Punk - Topic" becomes
    /// "Around the World" by "Daft Punk".
    static func tidy(title: String, uploader: String) -> (String, String) {
        var t = title, a = uploader.replacingOccurrences(of: " - Topic", with: "")
        if let re = try? NSRegularExpression(pattern: #"\s*[\(\[][^\)\]]*(official|audio|video|lyric|visuali[sz]er|hd|hq|4k|remaster)[^\)\]]*[\)\]]"#, options: .caseInsensitive) {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        }
        if let dash = t.range(of: " - ") {
            let left = t[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = t[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            if !left.isEmpty, !right.isEmpty { a = left; t = right }
        }
        return (t.trimmingCharacters(in: .whitespaces), a)
    }
}

// MARK: Spotify

/// Talks to the Spotify desktop app through AppleScript.
@MainActor enum SpotifyApp {
    struct State {
        var player: String
        var position: Double
        var id: String
        var name: String
        var artist: String
        var duration: Double
    }

    @discardableResult
    static func run(_ body: String) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: "tell application id \"com.spotify.client\"\n\(body)\nend tell") else {
            throw FetchError.message("Couldn't build the Spotify command.")
        }
        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        if let err {
            let code = err[NSAppleScript.errorNumber] as? Int ?? 0
            if code == -1743 {
                throw FetchError.message("Woodshed isn't allowed to control Spotify. Turn it on in System Settings > Privacy & Security > Automation > Woodshed > Spotify, then try again.")
            }
            throw FetchError.message("Spotify didn't answer: \(err[NSAppleScript.errorMessage] as? String ?? "error \(code)")")
        }
        return result
    }

    static func state() throws -> State {
        let r = try run("return {player state as string, player position, id of current track, name of current track, artist of current track, duration of current track}")
        func s(_ i: Int) -> String { r.atIndex(i)?.stringValue ?? "" }
        return State(player: s(1), position: r.atIndex(2)?.doubleValue ?? 0, id: s(3), name: s(4), artist: s(5),
                     duration: Double(r.atIndex(6)?.int32Value ?? 0) / 1000)
    }
}

@MainActor final class SpotifyRecorder {
    struct Info { var name: String; var artist: String; var duration: Double }
    private var cancelled = false
    func cancel() { cancelled = true }

    private func pause(_ ms: Int) async throws {
        try await Task.sleep(for: .milliseconds(ms))
        if cancelled || Task.isCancelled { throw FetchError.cancelled }
    }

    func record(trackID: String, to url: URL, progress: @escaping (Double, Double) -> Void) async throws -> Info {
        let uri = "spotify:track:\(trackID)"
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") else {
                throw FetchError.message("The Spotify app isn't installed on this Mac.")
            }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: cfg)
            try await pause(4000)
        }

        let tap = ProcessTap()
        var tapping = false
        do {
            let before = (try? SpotifyApp.state())?.id
            // If Spotify has made sound this session, tap it first so nothing is ever heard.
            let known = ProcessTap.processes(bundlePrefix: "com.spotify.client")
            if !known.isEmpty { try tap.start(processes: known, writingTo: url); tapping = true }

            try SpotifyApp.run("play track \"\(uri)\"")
            var target = ""
            for _ in 0..<60 {
                try await pause(250)
                if let s = try? SpotifyApp.state(), s.player == "playing", s.id == uri || (s.id != before && !s.id.isEmpty) {
                    target = s.id
                    break
                }
            }
            guard !target.isEmpty else { throw FetchError.message("Spotify didn't start the track. Is it available in your region, and is Spotify logged in?") }

            if !tapping {
                try SpotifyApp.run("pause")
                let procs = ProcessTap.processes(bundlePrefix: "com.spotify.client")
                guard !procs.isEmpty else { throw FetchError.message("Couldn't find Spotify's audio to record.") }
                try tap.start(processes: procs, writingTo: url)
                tapping = true
            }

            let first = try SpotifyApp.state()
            var info = Info(name: first.name, artist: first.artist, duration: first.duration)
            guard info.duration > 1 else { throw FetchError.message("Spotify reported no length for this track.") }

            try SpotifyApp.run("set player position to 0\nplay")
            try await pause(60)
            tap.arm(limitSeconds: info.duration + 0.6)

            var misses = 0
            var furthest = 0.0          // the furthest position Spotify has played to
            var pausedAt: Date?
            // Spotify's reported length can run a few seconds past the audio it actually plays,
            // and it doesn't always report the last moments. Once it has played this close to
            // the end, a stop, a pause or a jump back to the start means the track is over.
            func nearEnd() -> Bool { max(furthest, tap.seconds) >= info.duration - 10 }
            loop: while true {
                try await pause(200)
                guard let s = try? SpotifyApp.state() else {
                    misses += 1
                    if misses > 25 {
                        if nearEnd() { break loop }
                        throw FetchError.message("Lost contact with Spotify while recording.")
                    }
                    continue
                }
                misses = 0
                // Spotify sometimes reports a stale length at first. Trust the latest.
                if s.duration > info.duration { info.duration = s.duration }
                let got = tap.seconds
                if s.id != target || got >= info.duration + 0.55 { break loop }
                if s.player == "playing" {
                    // Back at the start after reaching the end: Spotify is repeating the track.
                    if s.position < 5, furthest >= info.duration - 10 { break loop }
                    // Recording began at 0:00, so a position far ahead of it is a stale reading.
                    if s.position <= got + 3 { furthest = max(furthest, s.position) }
                    pausedAt = nil
                    tap.arm(limitSeconds: info.duration + 0.6)
                    progress(s.position, info.duration)
                    if s.position >= info.duration - 0.12 { try await Task.sleep(for: .milliseconds(150)); break loop }
                } else {
                    if got >= info.duration - 2 || nearEnd() { break loop }
                    // Someone paused Spotify partway through. Wait a while for it to carry on.
                    tap.hold()
                    let since = pausedAt ?? Date()
                    pausedAt = since
                    if Date().timeIntervalSince(since) > 60 {
                        throw FetchError.message("Spotify was paused partway through the track, so the recording stopped. Paste the link again to start over.")
                    }
                }
            }
            try? SpotifyApp.run("pause")
            try? await Task.sleep(for: .milliseconds(250))
            tap.stop()

            if let e = tap.failure { throw FetchError.message("Couldn't save the recording: \(e.localizedDescription)") }
            if tap.loudest < 0.0005 {
                throw FetchError.message("The recording came out silent. Allow Woodshed in System Settings > Privacy & Security > Screen & System Audio Recording (the System Audio Recording Only list), then try again.")
            }
            return info
        } catch {
            if tapping { try? SpotifyApp.run("pause") }
            tap.stop()
            try? FileManager.default.removeItem(at: url)
            if cancelled { throw FetchError.cancelled }
            throw error
        }
    }
}
