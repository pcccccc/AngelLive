#if canImport(KSPlayer)
import AVFoundation
import KSPlayer
import Synchronization

/// Owned, tightly packed planes. No KS or Core Audio pointers escape the callback.
struct TimedPCM: Sendable {
    let start: CMTime
    let duration: CMTime
    let sequence: UInt64
    let format: AudioStreamBasicDescription
    let frameLength: UInt32
    let bytes: Data

    var sampleRate: Double { format.mSampleRate }

    func breaksContinuity(after other: Self) -> Bool {
        sequence != other.sequence || format.mSampleRate != other.format.mSampleRate ||
            format.mChannelsPerFrame != other.format.mChannelsPerFrame ||
            format.mFormatFlags != other.format.mFormatFlags || format.mBitsPerChannel != other.format.mBitsPerChannel ||
            abs((start - (other.start + other.duration)).seconds) > 0.25
    }

    init(start: CMTime, duration: CMTime, sequence: UInt64, format: AudioStreamBasicDescription,
         frameLength: UInt32, bytes: Data) {
        self.start = start
        self.duration = duration
        self.sequence = sequence
        self.format = format
        self.frameLength = frameLength
        self.bytes = bytes
    }

    init?(monoSamples: [Float]) {
        guard !monoSamples.isEmpty, let count = UInt32(exactly: monoSamples.count),
              let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else { return nil }
        self.init(start: .zero, duration: CMTime(value: Int64(count), timescale: 16_000),
                  sequence: 0, format: mono.streamDescription.pointee,
                  frameLength: count, bytes: monoSamples.withUnsafeBytes { Data($0) })
    }

    func makePCMBuffer() -> AVAudioPCMBuffer? {
        var description = format
        guard let source = AVAudioFormat(streamDescription: &description),
              let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frameLength) else { return nil }
        buffer.frameLength = frameLength
        let planes = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let size = Int(frameLength) * Int(format.mBytesPerFrame)
        guard planes.count * size == bytes.count else { return nil }
        return bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            for index in planes.indices {
                guard let destination = planes[index].mData, planes[index].mDataByteSize >= size else { return nil }
                destination.copyMemory(from: base.advanced(by: index * size), byteCount: size)
            }
            return buffer
        }
    }
}

@available(iOS 26, macOS 26, tvOS 26, *)
final class SubtitlePCMBuffer: Sendable {
    // Indices belong to separate producers and consumer. Only a slot's owner
    // touches its bytes. Render callbacks never wait for another callback or
    // the reader. Even contention retires the sequence, including queued audio.
    private struct Storage {
        var bytes: [UInt8]
        var size = 0
        var sequence: UInt64 = 0
        var start = CMTime.invalid
        var duration = CMTime.invalid
        var format = AudioStreamBasicDescription()
        var frames: UInt32 = 0
    }

    private final class Slot: Sendable {
        let storage: Mutex<Storage>
        init(capacity: Int) {
            storage = Mutex(Storage(bytes: .init(repeating: 0, count: capacity)))
        }
    }

    private let slots: [Slot]
    private let writer = Mutex(0)
    private let reader = Mutex(0)
    private let serial = Atomic<UInt64>(0)
    private let occupied = Atomic<Int>(0)
    var isNearlyFull: Bool { occupied.load(ordering: .acquiring) >= slots.count - 1 }
    private let enabled = Atomic(true)
    private let received = Atomic(false)
    var sequence: UInt64 { serial.load(ordering: .acquiring) }
    var receivedAudio: Bool { received.load(ordering: .acquiring) }

    init(capacity: Int = 24, bytesPerSlot: Int = 65_536) {
        precondition(capacity > 0 && bytesPerSlot > 0)
        slots = (0..<capacity).map { _ in Slot(capacity: bytesPerSlot) }
    }

    func restart() {
        serial.wrappingAdd(1, ordering: .acquiringAndReleasing)
    }

    func retire() {
        enabled.store(false, ordering: .releasing)
        restart()
    }

    func append(_ frame: AudioFrame) {
        let format = frame.audioFormat.streamDescription.pointee
        copy(format: format, frames: Int(frame.numberOfSamples), planeCount: frame.data.count,
             start: frame.cmtime, duration: frame.timebase.cmtime(for: frame.duration)) { index, size in
            guard size <= frame.dataSize, let source = frame.data[index] else { return nil }
            return UnsafeRawPointer(source)
        }
    }

    func copySample(_ sample: CMSampleBuffer, sequenceWasRestarted: Bool) throws -> TimeInterval? {
        // A restart can arrive on a marker with no PCM.
        if sequenceWasRestarted && receivedAudio { restart() }
        guard sample.numSamples > 0 else { return nil }
        let start = sample.outputPresentationTimeStamp
        guard start.isNumeric, let description = sample.formatDescription,
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate > 0 else {
            throw SubtitleCaptureFailure.unavailable
        }
        let duration = sample.duration
        try sample.withAudioBufferList { planes, _ in
            append(planes, format: format, frames: sample.numSamples, start: start, duration: duration)
        }
        return start.seconds + (duration.isNumeric && duration.value > 0
            ? duration.seconds : Double(sample.numSamples) / format.mSampleRate)
    }

    func append(_ planes: UnsafeMutableAudioBufferListPointer, format: AudioStreamBasicDescription,
                frames: Int, start: CMTime, duration: CMTime) {
        copy(format: format, frames: frames, planeCount: planes.count, start: start, duration: duration) { index, size in
            let plane = planes[index]
            guard size <= plane.mDataByteSize, let source = plane.mData else { return nil }
            return UnsafeRawPointer(source)
        }
    }

    private func copy(format: AudioStreamBasicDescription, frames: Int, planeCount: Int,
                      start: CMTime, duration: CMTime, plane: (Int, Int) -> UnsafeRawPointer?) {
        guard enabled.load(ordering: .acquiring), frames > 0 else { return }
        let token = sequence
        let expected = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 ? 1 : Int(format.mChannelsPerFrame)
        guard format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate.isFinite, format.mSampleRate > 0,
              format.mChannelsPerFrame > 0, format.mBytesPerFrame > 0, start.isNumeric,
              planeCount == expected, let count = UInt32(exactly: frames) else { restart(); return }

        let accepted = writer.withLockIfAvailable { index -> Bool in
            let stored = slots[index].storage.withLockIfAvailable { slot -> Bool in
                guard slot.size == 0, frames <= slot.bytes.count / planeCount / Int(format.mBytesPerFrame) else {
                    return false
                }
                let size = frames * Int(format.mBytesPerFrame)
                let copied = slot.bytes.withUnsafeMutableBytes { raw -> Bool in
                    guard let destination = raw.baseAddress else { return false }
                    for channel in 0..<planeCount {
                        guard let source = plane(channel, size) else { return false }
                        destination.advanced(by: channel * size).copyMemory(from: source, byteCount: size)
                    }
                    return true
                }
                guard copied else { return false }
                slot.format = format
                slot.frames = count
                slot.start = start
                slot.duration = duration.isNumeric && duration.value > 0
                    ? duration : CMTime(seconds: Double(frames) / format.mSampleRate, preferredTimescale: 1_000_000_000)
                slot.sequence = token
                slot.size = size * planeCount
                occupied.wrappingAdd(1, ordering: .releasing)
                return true
            }
            guard stored == true else { return false }
            index = (index + 1) % slots.count
            return true
        }
        if accepted != true { restart() }
        else { received.store(true, ordering: .releasing) }
    }

    func take(in expectedSequence: UInt64? = nil) -> TimedPCM? {
        reader.withLock { index in
            for _ in slots.indices {
                guard occupied.load(ordering: .acquiring) > 0 else { break }
                let packet = slots[index].storage.withLock { slot -> TimedPCM? in
                    guard slot.size > 0 else { return nil }
                    if let expectedSequence, expectedSequence != sequence { return nil }
                    defer {
                        slot.size = 0
                        occupied.wrappingSubtract(1, ordering: .releasing)
                    }
                    return TimedPCM(start: slot.start, duration: slot.duration, sequence: slot.sequence,
                                    format: slot.format, frameLength: slot.frames,
                                    bytes: slot.bytes.withUnsafeBytes { Data($0.prefix(slot.size)) })
                }
                guard let packet else { break }
                index = (index + 1) % slots.count
                if packet.sequence == sequence && enabled.load(ordering: .acquiring) { return packet }
            }
            return nil
        }
    }
}

/// Installed before the inner ME starts or before KSPlayerLayer constructs
/// its ready list. A stopped subtitle session leaves an inert endpoint.
@available(iOS 26, macOS 26, tvOS 26, *)
final class SubtitleMEReceiver: AudioRecognize {
    let subtitleID = "host.live-subtitle"
    let name = "实时字幕"
    let delay: TimeInterval = 0
    let languageCode: String? = nil
    let isSrt = false
    private let selected = Atomic(false)
    private let aligned = Atomic(true)
    private let epoch = Atomic<UInt64>(0)
    // The optional owner is swapped only on the main actor. A callback borrows
    // it under try-lock for the duration of its copy, never across an await.
    private let destination = Mutex<SubtitlePCMBuffer?>(nil)

    var isSelected: Bool {
        get { selected.load(ordering: .acquiring) && aligned.load(ordering: .acquiring) }
        set { selected.store(newValue, ordering: .releasing) }
    }

    @MainActor func bind(_ buffer: SubtitlePCMBuffer) {
        destination.withLock {
            epoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
            $0?.retire()
            $0 = buffer
            isSelected = true
        }
    }

    @MainActor func unbind(_ buffer: SubtitlePCMBuffer) {
        destination.withLock {
            guard $0 === buffer else { return }
            epoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
            isSelected = false
            $0 = nil
        }
    }

    @MainActor func setAligned(_ value: Bool) {
        if aligned.exchange(value, ordering: .acquiringAndReleasing) && !value {
            destination.withLock { $0?.restart() }
        }
    }

    func append(frame: AudioFrame) {
        let token = epoch.load(ordering: .acquiring)
        guard isSelected else { return }
        destination.withLockIfAvailable { buffer in
            if token == epoch.load(ordering: .acquiring), isSelected { buffer?.append(frame) }
        }
    }

    func search(with _: KSSubtitleQuery) -> [SubtitlePart] { [] }
}

extension KSOptions {
    /// Use only on a private options snapshot, before constructing its player.
    @MainActor func prepareSubtitleReceiver() -> (any AudioRecognize)? {
        guard #available(iOS 26, macOS 26, tvOS 26, *) else { return nil }
        if let existing = audioRecognizes.first(where: { $0 is SubtitleMEReceiver }) { return existing }
        let receiver = SubtitleMEReceiver()
        audioRecognizes.insert(receiver, at: 0)
        return receiver
    }
}

@available(iOS 26, macOS 26, tvOS 26, *)
struct LiveAudioConverter {
    private let analyzerFormat: AVAudioFormat
    private var sourceFormat: AVAudioFormat?
    private var converter: AVAudioConverter?

    init(analyzerFormat: AVAudioFormat) {
        self.analyzerFormat = analyzerFormat
    }

    mutating func convert(_ chunk: TimedPCM) throws -> AVAudioPCMBuffer? {
        guard let sourceBuffer = chunk.makePCMBuffer() else {
            throw LiveSubtitleError.invalidAudioFrame
        }
        if sourceBuffer.format == analyzerFormat {
            return sourceBuffer
        }
        if sourceFormat != sourceBuffer.format {
            sourceFormat = sourceBuffer.format
            converter = AVAudioConverter(from: sourceBuffer.format, to: analyzerFormat)
        }
        guard let converter else {
            throw LiveSubtitleError.audioConversionUnavailable
        }

        let rateRatio = analyzerFormat.sampleRate / sourceBuffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(sourceBuffer.frameLength) * rateRatio)) + 32
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: analyzerFormat,
            frameCapacity: max(capacity, 1)
        ) else {
            throw LiveSubtitleError.audioConversionUnavailable
        }

        var suppliedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
            if suppliedInput {
                inputStatus.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            inputStatus.pointee = .haveData
            return sourceBuffer
        }
        if status == .error || conversionError != nil {
            throw LiveSubtitleError.audioConversionFailed
        }
        return outputBuffer.frameLength > 0 ? outputBuffer : nil
    }
}
#endif
