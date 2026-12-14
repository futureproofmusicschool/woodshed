import AVFoundation

/// One offline engine per solo pass. The live player never hosts RX.
enum StemRenderer {
    static let parts = ["Drums"] + Stem.allCases.map { $0 == .vocals ? "Vocal" : $0.rawValue }

    static func render(source: URL, folder: URL, progress: @Sendable (Double) -> Void) async throws {
        var description = AudioComponentDescription(componentType: kAudioUnitType_Effect,
            componentSubType: 0x725A5132, componentManufacturer: 0x695A7470, // rZQ2, iZtp
            componentFlags: 0, componentFlagsMask: 0)
        guard AudioComponentFindNext(nil, &description) != nil else {
            throw FetchError.message("Install and activate the RX 12 Music Rebalance Audio Unit to split stems.")
        }
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            let effect = try await AVAudioUnit.instantiate(with: description)
            try Task.checkCancellation()
            try pass(source, effect, part, folder.appendingPathComponent(part + ".caf")) { fraction in
                progress((Double(index) + fraction) / Double(parts.count))
            }
        }
    }

    private static func pass(_ source: URL, _ effect: AVAudioUnit, _ part: String, _ url: URL,
                             progress: (Double) -> Void) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        guard input.length > 0, format.channelCount <= 2,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
            throw FetchError.message("Music Rebalance needs a mono or stereo file.")
        }
        engine.attach(node)
        engine.attach(effect)
        engine.connect(node, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: output.frameCapacity)
        let unit = effect.auAudioUnit
        unit.isRenderingOffline = true
        guard let solo = unit.parameterTree?.allParameters.first(where: { $0.displayName == part + " Solo" }) else {
            throw FetchError.message("RX has no solo control for \(part).")
        }
        solo.value = 1
        node.scheduleFile(input, at: nil)
        try engine.start()
        defer { engine.stop() }
        node.play()
        let latency = AVAudioFramePosition((unit.latency * format.sampleRate).rounded())
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: settings)
        var position = -latency
        var lastUpdate = -1
        while position < input.length {
            try Task.checkCancellation()
            // End a block exactly at the latency boundary and flush the delayed tail.
            let remaining = position < 0 ? -position : input.length - position
            let frames = AVAudioFrameCount(min(4096, remaining))
            guard try engine.renderOffline(frames, to: output) == .success, output.frameLength > 0 else {
                throw FetchError.message("RX stopped rendering \(part). Check the plug-in activation.")
            }
            if position >= 0 { try file.write(from: output) }
            position += Int64(output.frameLength)
            let fraction = Double(max(0, position)) / Double(input.length)
            if Int(fraction * 100) != lastUpdate {
                lastUpdate = Int(fraction * 100)
                progress(fraction)
            }
        }
    }
}

@MainActor final class StemJob: ObservableObject {
    @Published private(set) var running: UUID?
    @Published private(set) var progress = 0.0
    @Published var errors: [UUID: String] = [:]
    private var task: Task<Void, Never>?
    private var stagingFolder: URL?

    static func folder(for id: UUID) -> URL {
        Library.folder.appending(path: "Stems/\(id.uuidString)", directoryHint: .isDirectory)
    }

    func cancel() { task?.cancel() }

    func shutdown() {
        cancel()
        if let stagingFolder { try? FileManager.default.removeItem(at: stagingFolder) }
    }

    func start(_ song: Song, source: URL, ready: @escaping () -> Void) {
        guard running == nil else { return }
        let id = song.id
        running = id
        progress = 0
        errors[id] = nil
        let destination = Self.folder(for: id)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
        stagingFolder = staging
        task = Task(priority: .utility) {
            let fm = FileManager.default
            defer {
                try? fm.removeItem(at: staging)
                stagingFolder = nil
                running = nil
                task = nil
            }
            do {
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                try await StemRenderer.render(source: source, folder: staging) { [weak self] value in
                    Task { @MainActor in
                        if self?.running == id { self?.progress = value }
                    }
                }
                try Task.checkCancellation()
                if fm.fileExists(atPath: destination.path) {
                    _ = try fm.replaceItemAt(destination, withItemAt: staging)
                } else {
                    try fm.moveItem(at: staging, to: destination)
                }
                ready()
            } catch {
                if !Task.isCancelled { errors[id] = error.localizedDescription }
            }
        }
    }
}
