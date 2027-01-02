import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing

/// 本机锁定版本提供 MPEG-4 编码和 TS 复用。FLV 使用相同的内存视频包，只写容器头与标签。
struct PreviewVideoFixture {
    let video: Data
    let flv: Data

    init(width: Int32 = 320, height: Int32 = 180, fragmented: Bool = false) throws {
        let encoder = try #require(avcodec_find_encoder(AV_CODEC_ID_MPEG4))
        var context = avcodec_alloc_context3(encoder)
        var frame = av_frame_alloc()
        var packet = av_packet_alloc()
        var output: UnsafeMutablePointer<AVFormatContext>?
        var buffer: UnsafeMutablePointer<UInt8>?
        defer {
            if let pb = output?.pointee.pb { avio_close_dyn_buf(pb, &buffer) }
            av_free(buffer)
            avformat_free_context(output)
            av_packet_free(&packet)
            av_frame_free(&frame)
            avcodec_free_context(&context)
        }
        let codec = try #require(context)
        codec.pointee.width = width
        codec.pointee.height = height
        codec.pointee.time_base = .init(num: 1, den: 25)
        codec.pointee.pix_fmt = AV_PIX_FMT_YUV420P
        codec.pointee.gop_size = 1
        codec.pointee.thread_count = 1
        if fragmented { codec.pointee.flags |= Int32(AV_CODEC_FLAG_GLOBAL_HEADER) }
        try #require(avcodec_open2(codec, encoder, nil) >= 0)
        try #require(avformat_alloc_output_context2(&output, nil, fragmented ? "mp4" : "mpegts", nil) >= 0)
        let mux = try #require(output)
        if fragmented {
            try #require(av_opt_set(mux.pointee.priv_data, "movflags", "empty_moov+default_base_moof+frag_keyframe", 0) >= 0)
        }
        let video = try #require(avformat_new_stream(mux, nil))
        video.pointee.time_base = codec.pointee.time_base
        try #require(avcodec_parameters_from_context(video.pointee.codecpar, codec) >= 0)
        try #require(avio_open_dyn_buf(&mux.pointee.pb) >= 0)
        try #require(avformat_write_header(mux, nil) >= 0)
        let picture = try #require(frame)
        picture.pointee.width = width
        picture.pointee.height = height
        picture.pointee.format = AV_PIX_FMT_YUV420P.rawValue
        try #require(av_frame_get_buffer(picture, 32) >= 0)
        let compressed = try #require(packet)
        var flv = Data([0x46, 0x4c, 0x56, 1, 1, 0, 0, 0, 9, 0, 0, 0, 0])
        for index in 0..<6 {
            try #require(av_frame_make_writable(picture) >= 0)
            let p = picture.pointee
            for row in 0..<Int(height) {
                let start = p.data.0! + row * Int(p.linesize.0)
                memset(start, 40, Int(width / 2))
                memset(start + Int(width / 2), 180, Int(width / 2))
            }
            memset(p.data.1!, 100, Int(height / 2 * p.linesize.1))
            memset(p.data.2!, 150, Int(height / 2 * p.linesize.2))
            picture.pointee.pts = Int64(index)
            try #require(avcodec_send_frame(codec, picture) >= 0)
            try #require(avcodec_receive_packet(codec, compressed) >= 0)
            defer { av_packet_unref(compressed) }
            let data = Data(bytes: compressed.pointee.data!, count: Int(compressed.pointee.size))
            let size = data.count + 5
            func bytes(_ value: Int) -> [UInt8] {
                [16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
            }
            flv.append(9)
            flv.append(contentsOf: bytes(size))
            flv.append(contentsOf: bytes(40 * index))
            flv.append(contentsOf: [0, 0, 0, 0, 0x19, 1, 0, 0, 0])
            flv.append(data)
            flv.append(0)
            flv.append(contentsOf: bytes(11 + size))
            compressed.pointee.duration = 1
            av_packet_rescale_ts(compressed, codec.pointee.time_base, video.pointee.time_base)
            try #require(av_write_frame(mux, compressed) >= 0)
        }
        try #require(av_write_trailer(mux) >= 0)
        let length = avio_close_dyn_buf(mux.pointee.pb, &buffer)
        mux.pointee.pb = nil
        try #require(length > 0)
        self.video = Data(bytes: try #require(buffer), count: Int(length))
        self.flv = flv
    }
}
