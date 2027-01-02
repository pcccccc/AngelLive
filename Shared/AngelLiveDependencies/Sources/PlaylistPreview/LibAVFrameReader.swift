import AngelLiveCore
import Foundation
import Libavcodec
import Libavformat
import Libavutil

public struct LibAVFrameReader: PreviewFrameProviding {
    private let loopback: Bool
    private let origins: Set<URL>
    private let release: PreviewReleaseObserver?

    /// 除线路同源资源外，仅接受宿主明确授权的 HTTP(S) 子资源来源。
    public init(authorizedOrigins: Set<URL> = []) {
        origins = authorizedOrigins
        loopback = false
        release = nil
    }

    init(testLoopbackOrigins: Set<URL>, release: PreviewReleaseObserver? = nil) {
        self.release = release
        origins = testLoopbackOrigins
        loopback = true
    }

    public func frame(for input: PlaylistPreviewInput, limits: PreviewFrameLimits) async -> PreviewFrameResult {
        let transfer = StreamPreviewInput(line: input, limits: limits, loopback: loopback, origins: origins, release: release)
        return await transfer.run()
    }

    /// 同步 AVIO 读可能等待下一个网络分块。专用线程只持有受控输入，
    /// 所有 C 句柄在这个线程分配和销毁，然后才恢复调用任务。
    static func decode(_ pipe: PreviewTransfer, format: String, requireIndependent: Bool) async throws -> PreviewImage {
        try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                let result = autoreleasepool {
                    Result { try read(pipe, format: format, requireIndependent: requireIndependent) }
                }
                continuation.resume(with: result)
            }
        }
    }

    private static func check(_ pipe: PreviewTransfer) throws {
        if let error = pipe.issue { throw error }
        guard !pipe.interrupted else { throw PreviewFrameFailure.timeout }
    }

    private static func read(_ pipe: PreviewTransfer, format: String, requireIndependent: Bool) throws -> PreviewImage {
        try check(pipe)
        guard ["flv", "mpegts", "mov"].contains(format), let demux = av_find_input_format(format),
              let buffer = av_malloc(32 << 10) else { throw PreviewFrameFailure.unsupported }
        let opaque = Unmanaged.passUnretained(pipe).toOpaque()
        defer { withExtendedLifetime(pipe) {} }
        var io = avio_alloc_context(buffer.assumingMemoryBound(to: UInt8.self), 32 << 10, 0, opaque, {
            opaque, data, size in
            guard let opaque, let data, size > 0 else { return -1 }
            let transfer = Unmanaged<PreviewTransfer>.fromOpaque(opaque).takeUnretainedValue()
            return transfer.read(data, count: Int(size))
        }, nil, nil)
        guard let input = io else { av_free(buffer); throw PreviewFrameFailure.noFrame }
        defer {
            // libavformat 可能替换初始缓冲区，释放 AVIO 当前拥有的那一份。
            av_freep(&input.pointee.buffer)
            avio_context_free(&io)
            pipe.release?(.avio, io == nil)
        }
        var context = avformat_alloc_context()
        guard let allocated = context else { throw PreviewFrameFailure.noFrame }
        defer {
            avformat_close_input(&context)
            pipe.release?(.format, context == nil)
        }
        allocated.pointee.pb = input
        allocated.pointee.flags |= AVFMT_FLAG_CUSTOM_IO
        allocated.pointee.max_streams = 32
        allocated.pointee.probesize = 256 << 10
        allocated.pointee.io_open = { _, _, _, _, _ in -1 }
        allocated.pointee.interrupt_callback = AVIOInterruptCB(callback: { opaque in
            guard let opaque else { return 1 }
            return Unmanaged<PreviewTransfer>.fromOpaque(opaque).takeUnretainedValue().interrupted ? 1 : 0
        }, opaque: opaque)
        // 指定已嗅探的容器并禁用嵌套打开，不把 URL 或头传入 libavformat。
        guard avformat_open_input(&context, nil, demux, nil) >= 0, let opened = context else {
            try check(pipe)
            throw PreviewFrameFailure.noFrame
        }
        return try decodeFirst(opened, pipe: pipe, requireIndependent: requireIndependent)
    }

    private static func decodeFirst(_ context: UnsafeMutablePointer<AVFormatContext>, pipe: PreviewTransfer,
                                    requireIndependent: Bool) throws -> PreviewImage {
        var codec: UnsafeMutablePointer<AVCodecContext>?
        var frame = av_frame_alloc()
        var packet = av_packet_alloc()
        defer {
            let hasDecoder = codec != nil
            avcodec_free_context(&codec)
            av_frame_free(&frame)
            av_packet_free(&packet)
            if hasDecoder { pipe.release?(.decoder, codec == nil) }
            pipe.release?(.frame, frame == nil)
            pipe.release?(.packet, packet == nil)
        }
        guard let frame, let packet else { throw PreviewFrameFailure.noFrame }
        var selected: Int32?
        while true {
            try check(pipe)
            let status = av_read_frame(context, packet)
            defer { av_packet_unref(packet) }
            try check(pipe)
            if status < 0 {
                guard let decoder = codec, avcodec_send_packet(decoder, nil) >= 0,
                      avcodec_receive_frame(decoder, frame) >= 0 else { throw PreviewFrameFailure.noFrame }
                return try PreviewFrameScaler.convert(frame, transfer: pipe)
            }
            let index = packet.pointee.stream_index
            guard index >= 0, index < context.pointee.nb_streams,
                  let stream = context.pointee.streams[Int(index)], let parameters = stream.pointee.codecpar else { continue }
            guard parameters.pointee.codec_type == AVMEDIA_TYPE_VIDEO,
                  stream.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0, selected == nil || index == selected else {
                stream.pointee.discard = AVDISCARD_ALL
                continue
            }
            if selected == nil {
                guard packet.pointee.flags & AV_PKT_FLAG_KEY != 0 else {
                    if requireIndependent { throw PreviewFrameFailure.noFrame }
                    continue
                }
                let w = Int(parameters.pointee.width)
                let h = Int(parameters.pointee.height)
                guard w >= 0, h >= 0, w * h <= PreviewFrameScaler.maximumPixels,
                      let decoder = avcodec_find_decoder(parameters.pointee.codec_id) else {
                    throw PreviewFrameFailure.unsupported
                }
                codec = avcodec_alloc_context3(decoder)
                guard let codec, avcodec_parameters_to_context(codec, parameters) >= 0 else {
                    throw PreviewFrameFailure.noFrame
                }
                codec.pointee.thread_count = 1
                codec.pointee.max_pixels = Int64(PreviewFrameScaler.maximumPixels)
                try check(pipe)
                guard avcodec_open2(codec, decoder, nil) >= 0 else { throw PreviewFrameFailure.unsupported }
                selected = index
            }
            guard let codec, avcodec_send_packet(codec, packet) >= 0 else { throw PreviewFrameFailure.noFrame }
            try check(pipe)
            let read = avcodec_receive_frame(codec, frame)
            if read == -EAGAIN { continue }
            guard read >= 0 else { throw PreviewFrameFailure.noFrame }
            try check(pipe)
            return try PreviewFrameScaler.convert(frame, transfer: pipe)
        }
    }
}
