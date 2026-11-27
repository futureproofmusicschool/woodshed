import Accelerate
import AVFoundation
import CoreAudio

/// Records one app's sound straight from Core Audio (a process tap, macOS 14.2 and later).
/// The app is muted while tapped, so the recording happens silently in the background.
/// This replaces the BlackHole + Ableton routine.
final class ProcessTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "woodshed.tap", qos: .userInteractive)

    // Touched only on `queue`.
    private var file: AVAudioFile?
    private var format: AVAudioFormat?
    private var armed = false
    private var limit = AVAudioFramePosition.max
    private var written: AVAudioFramePosition = 0
    private var peak: Float = 0
    private var writeError: Error?

    func start(processes: [AudioObjectID], writingTo url: URL) throws {
        do { try setUp(processes, url) } catch { stop(); throw error }
    }

    private func setUp(_ processes: [AudioObjectID], _ url: URL) throws {
        let desc = CATapDescription(stereoMixdownOfProcesses: processes)
        desc.uuid = UUID()
        desc.name = "Woodshed"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        try CA.check(AudioHardwareCreateProcessTap(desc, &tapID), "create the audio tap")

        var asbd = AudioStreamBasicDescription()
        try CA.get(tapID, kAudioTapPropertyFormat, &asbd)
        guard let fmt = AVAudioFormat(streamDescription: &asbd) else { throw FetchError.message("The tap reported an audio format Woodshed can't read.") }

        var output = AudioDeviceID(kAudioObjectUnknown)
        try CA.get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, &output)
        guard let outputUID = CA.string(output, kAudioDevicePropertyDeviceUID) else { throw FetchError.message("Couldn't find the Mac's sound output.") }

        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Woodshed Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        try CA.check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregateID), "create the recording device")

        // Apple Lossless: any sample rate, no quality loss, about a third the size of raw audio.
        let out = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatAppleLossless,
            AVSampleRateKey: fmt.sampleRate,
            AVNumberOfChannelsKey: fmt.channelCount,
            AVEncoderBitDepthHintKey: 24,
        ], commonFormat: fmt.commonFormat, interleaved: fmt.isInterleaved)
        queue.sync { file = out; format = fmt }

        try CA.check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.handle(input)
        }, "start recording")
        try CA.check(AudioDeviceStart(aggregateID, procID), "start recording")
    }

    private func handle(_ input: UnsafePointer<AudioBufferList>) {
        guard armed, let file, let format, written < limit,
              let buf = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil), buf.frameLength > 0 else { return }
        let room = limit - written
        if AVAudioFramePosition(buf.frameLength) > room { buf.frameLength = AVAudioFrameCount(room) }
        if format.commonFormat == .pcmFormatFloat32 {
            for b in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
                guard let d = b.mData else { continue }
                var m: Float = 0
                vDSP_maxmgv(d.assumingMemoryBound(to: Float.self), 1, &m, vDSP_Length(b.mDataByteSize / 4))
                peak = max(peak, m)
            }
        }
        do {
            try file.write(from: buf)
            written += AVAudioFramePosition(buf.frameLength)
        } catch { writeError = error }
    }

    /// Starts (or resumes) writing. Stops by itself after `seconds` in total.
    func arm(limitSeconds seconds: Double) {
        queue.sync {
            if let format { limit = AVAudioFramePosition(seconds * format.sampleRate) }
            armed = true
        }
    }

    func hold() { queue.sync { armed = false } }

    var seconds: Double { queue.sync { format.map { Double(written) / $0.sampleRate } ?? 0 } }
    var loudest: Float { queue.sync { peak } }
    var failure: Error? { queue.sync { writeError } }

    func stop() {
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
            self.procID = nil
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID); aggregateID = AudioObjectID(kAudioObjectUnknown) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID); tapID = AudioObjectID(kAudioObjectUnknown) }
        queue.sync {
            armed = false
            if #available(macOS 15.0, *) { file?.close() }
            file = nil
        }
    }

    deinit { stop() }

    /// Core Audio's handles for every running process whose bundle ID starts with `prefix`.
    static func processes(bundlePrefix prefix: String) -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = CA.address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { (CA.string($0, kAudioProcessPropertyBundleID) ?? "").hasPrefix(prefix) }
    }
}

enum CA {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw FetchError.message("Couldn't \(what) (Core Audio error \(status)).") }
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) throws {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value), "read an audio setting")
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: CFString = "" as CFString
        guard (try? get(object, selector, &value)) != nil else { return nil }
        return value as String
    }
}
