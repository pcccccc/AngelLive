#if canImport(KSPlayer)
import AVFoundation
import MediaToolbox
import Synchronization

@available(iOS 26, macOS 26, tvOS 26, *)
private final class SubtitleTapStorage: Sendable {
    let buffer: SubtitlePCMBuffer
    // Prepare and unprepare own format changes. The render callback may only
    // borrow the ASBD without waiting, never a Swift actor or a converter.
    let format = Mutex<AudioStreamBasicDescription?>(nil)

    init(buffer: SubtitlePCMBuffer) { self.buffer = buffer }

    static func storage(_ tap: MTAudioProcessingTap) -> SubtitleTapStorage {
        Unmanaged<Self>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    static func makeTap(buffer: SubtitlePCMBuffer) throws -> MTAudioProcessingTap {
        let owner = Unmanaged.passRetained(SubtitleTapStorage(buffer: buffer))
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: owner.toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in
                Unmanaged<SubtitleTapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let storage = SubtitleTapStorage.storage(tap)
                storage.format.withLock { $0 = format.pointee }
            },
            unprepare: { tap in
                let storage = SubtitleTapStorage.storage(tap)
                storage.format.withLock { $0 = nil }
                storage.buffer.restart()
            },
            process: { tap, frames, _, planes, count, flags in
                // Always pull once and pass through the exact count, flags and
                // unmodified source buffers, even after the consumer retires.
                var range = CMTimeRange.invalid
                count.pointee = 0
                flags.pointee = 0
                let result = MTAudioProcessingTapGetSourceAudio(tap, frames, planes, flags, &range, count)
                let storage = SubtitleTapStorage.storage(tap)
                if result != noErr || (storage.buffer.receivedAudio && flags.pointee & kMTAudioProcessingTapFlag_StartOfStream != 0) {
                    storage.buffer.restart()
                }
                guard result == noErr, count.pointee > 0 else { return }
                let copied = storage.format.withLockIfAvailable { description -> Bool in
                    guard let description else { return false }
                    storage.buffer.append(UnsafeMutableAudioBufferListPointer(planes), format: description,
                                          frames: count.pointee, start: range.start, duration: range.duration)
                    return true
                }
                if copied != true { storage.buffer.restart() }
            }
        )
        var tap: MTAudioProcessingTap?
        let result = MTAudioProcessingTapCreate(nil, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard result == noErr, let tap else {
            owner.release()
            throw SubtitleCaptureFailure.unavailable
        }
        return tap
    }
}

@available(iOS 26, macOS 26, tvOS 26, *)
@MainActor
final class SubtitleFileAudioTap {
    private let item: AVPlayerItem
    private let tap: MTAudioProcessingTap
    private let original: AVAudioMix?
    private let installed: AVAudioMix?

    init(item: AVPlayerItem, track: AVAssetTrack, buffer: SubtitlePCMBuffer) throws {
        let original = item.audioMix
        let mix = original?.mutableCopy() as? AVMutableAudioMix ?? AVMutableAudioMix()
        var inputs = mix.inputParameters
        let index = inputs.firstIndex { $0.trackID == track.trackID }
        let parameters: AVMutableAudioMixInputParameters
        if let index {
            guard inputs[index].audioTapProcessor == nil,
                  let copy = inputs[index].mutableCopy() as? AVMutableAudioMixInputParameters
            else { throw SubtitleCaptureFailure.unavailable }
            parameters = copy
        } else {
            parameters = AVMutableAudioMixInputParameters(track: track)
        }
        let tap = try SubtitleTapStorage.makeTap(buffer: buffer)
        parameters.audioTapProcessor = tap
        if let index { inputs[index] = parameters } else { inputs.append(parameters) }
        mix.inputParameters = inputs
        self.tap = tap
        self.item = item
        self.original = original
        item.audioMix = mix
        installed = item.audioMix
    }

    func stop() {
        guard let current = item.audioMix,
              let index = current.inputParameters.firstIndex(where: { $0.audioTapProcessor === tap })
        else { return }
        if current === installed {
            item.audioMix = original
        } else if let mix = current.mutableCopy() as? AVMutableAudioMix,
                  let input = mix.inputParameters[index].mutableCopy() as? AVMutableAudioMixInputParameters {
            // Another owner edited the mix. Remove just our processor.
            input.audioTapProcessor = nil
            var inputs = mix.inputParameters
            inputs[index] = input
            mix.inputParameters = inputs
            item.audioMix = mix
        }
    }
}
#endif
