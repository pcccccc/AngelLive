#if canImport(KSPlayer)
import AVFoundation
import KSPlayer
import Libavcodec
import Libavformat
import Libavutil
import Libswscale

/// iOS and tvOS 17 cannot bind KSPlayer's async thumbnail API to a task executor.
/// Keep the entire synchronous demux and decode lifetime on one utility queue.
enum LegacySeekThumbnails {
    private static let queue = DispatchQueue(label: "AngelLive.LegacySeekThumbnails", qos: .utility)

    static func generate(
        url: URL, options: KSOptions, count: Int = 24, onFrame: @escaping @Sendable (SeekPreviewFrame) -> Void
    ) async -> [SeekPreviewFrame] {
        guard !Task.isCancelled, (1...24).contains(count) else { return [] }
        let cancellation = Progress.discreteProgress(totalUnitCount: Int64(count))
        let frames = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    let frames = read(url: url, options: options, count: count,
                                      cancellation: cancellation, onFrame: onFrame)
                    continuation.resume(returning: frames)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
        return Task.isCancelled ? [] : frames
    }

    private static func read(
        url: URL, options: KSOptions, count: Int, cancellation: Progress, onFrame: (SeekPreviewFrame) -> Void
    ) -> [SeekPreviewFrame] {
        guard !cancellation.isCancelled,
              let input = open(url: url, options: options, cancellation: cancellation) else { return [] }
        defer { input.close() }
        let tracks = input.assetTracks.filter { $0.mediaType == .video }
        let interval = Int(input.duration) / count
        guard !cancellation.isCancelled, interval > 0,
              let track = options.wantedVideo(tracks: tracks) as? FFmpegAssetTrack ?? tracks.first else { return [] }
        track.isEnabled = true
        // These options belong exclusively to this preview batch. The scaler needs
        // CPU-readable planes and never allocates full-size display surfaces.
        options.videoDecodeType = .software
        var decoder = try? track.createContext(options: options)
        var frame = av_frame_alloc()
        var scaled = av_frame_alloc()
        var scaler = sws_alloc_context()
        defer {
            sws_free_context(&scaler)
            av_frame_free(&scaled)
            av_frame_free(&frame)
            avcodec_free_context(&decoder)
        }
        guard let decoder, let frame, let scaled, let scaler else { return [] }

        var frames: [SeekPreviewFrame] = []
        for index in 0..<count {
            guard !cancellation.isCancelled else { return [] }
            guard input.performSeek(time: Double(interval * index)) >= 0 else { continue }
            avcodec_flush_buffers(decoder)
            guard decodeFirstFrame(into: frame, decoder: decoder, input: input, track: track,
                                   cancellation: cancellation) else { continue }
            defer {
                av_frame_unref(frame)
                av_frame_unref(scaled)
            }
            guard !cancellation.isCancelled,
                  let time = input.time(index: track.trackID, timestamp: frame.pointee.best_effort_timestamp) else { continue }
            let thumbnail = SeekPreviewFrame(
                sourceWidth: Int(frame.pointee.width), sourceHeight: Int(frame.pointee.height), time: time
            ) { context in
                // libswscale owns the aligned temporary planes. Copy only the
                // visible RGBA pixels into the independent, bounded bitmap.
                scaled.pointee.format = AV_PIX_FMT_RGBA.rawValue
                scaled.pointee.width = Int32(context.width)
                scaled.pointee.height = Int32(context.height)
                guard sws_scale_frame(scaler, scaled, frame) >= 0, let pixels = scaled.pointee.data.0,
                      let destination = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
                av_image_copy_plane(destination, Int32(context.bytesPerRow), pixels, scaled.pointee.linesize.0,
                                    Int32(context.width * 4), Int32(context.height))
                return true
            }
            if let thumbnail, !cancellation.isCancelled {
                frames.append(thumbnail)
                onFrame(thumbnail)
            }
        }
        return frames
    }

    private static func decodeFirstFrame(
        into frame: UnsafeMutablePointer<AVFrame>, decoder: UnsafeMutablePointer<AVCodecContext>,
        input: FormatContext, track: FFmpegAssetTrack, cancellation: Progress
    ) -> Bool {
        while !cancellation.isCancelled, let packet = input.read() {
            guard packet.assetTrack === track, let raw = packet.corePacket else { continue }
            let sent = withExtendedLifetime(packet) { avcodec_send_packet(decoder, raw) }
            guard sent >= 0 else { return false }
            let result = avcodec_receive_frame(decoder, frame)
            if result != KSPlayerError.tryAgain.code { return result >= 0 }
        }
        // Near the end of the stream, the decoder can still hold delayed frames.
        return !cancellation.isCancelled && avcodec_send_packet(decoder, nil) >= 0
            && avcodec_receive_frame(decoder, frame) >= 0
    }

    // SeekPreviewModel supplies plain KSOptions for an independent URL input. Preserve
    // its request, decryption and timeout options when opening the same URL synchronously.
    private static func open(url: URL, options: KSOptions, cancellation: Progress) -> FormatContext? {
        var context = avformat_alloc_context()
        guard let allocated = context else { return nil }
        let interrupt = IOInterruptContext { cancellation.isCancelled }
        // FormatContext retains the callback owner after a successful transfer.
        defer { withExtendedLifetime(interrupt) {} }
        allocated.pointee.interrupt_callback = AVIOInterruptCB(callback: { opaque in
            guard let opaque else { return 1 }
            return Unmanaged<IOInterruptContext>.fromOpaque(opaque).takeUnretainedValue().interrupt ? 1 : 0
        }, opaque: Unmanaged.passUnretained(interrupt).toOpaque())
        var dictionary = options.formatContextOptions.avOptions
        defer { av_dict_free(&dictionary) }
        av_dict_set(&dictionary, "cues_parsing_deferred", "0", 0)
        guard avformat_open_input(&context, url.ffmpegString, nil, &dictionary) >= 0, let opened = context,
              !cancellation.isCancelled, avformat_find_stream_info(opened, nil) >= 0, !cancellation.isCancelled else {
            avformat_close_input(&context)
            return nil
        }
        opened.pointee.pb?.pointee.eof_reached = 0
        return FormatContext(formatCtx: opened, fileSize: 0, interrupt: interrupt, options: options)
    }
}
#endif
