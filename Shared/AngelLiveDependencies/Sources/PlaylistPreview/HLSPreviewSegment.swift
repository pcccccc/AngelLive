import AngelLiveCore
import Foundation
import Libavcodec

enum HLSPreviewSegment: Equatable {
    case variant(URL)
    case segment(initialization: URL?, media: URL)

    private static func supported(_ attributes: [String: String]) -> Bool {
        if let raw = attributes["RESOLUTION"] {
            let size = raw.lowercased().split(separator: "x").compactMap { Int($0) }
            guard size.count == 2, size[0] > 0, size[1] > 0, size[0] <= 1920 * 1080 / size[1] else { return false }
        }
        guard let codecs = attributes["CODECS"] else { return attributes["RESOLUTION"] != nil }
        return codecs.lowercased().split(separator: ",").contains { raw in
            let name = raw.trimmingCharacters(in: .whitespaces).split(separator: ".").first
            let codec: AVCodecID
            switch name {
            case "avc1", "avc3": codec = AV_CODEC_ID_H264
            case "hvc1", "hev1": codec = AV_CODEC_ID_HEVC
            case "av01": codec = AV_CODEC_ID_AV1
            case "mp4v": codec = AV_CODEC_ID_MPEG4
            case "vp09": codec = AV_CODEC_ID_VP9
            default: return false
            }
            return avcodec_find_decoder(codec) != nil
        }
    }

    static func parse(_ data: Data, relativeTo base: URL) throws -> Self {
        guard data.count <= 256 << 10, let text = String(data: data, encoding: .utf8) else {
            throw PreviewFrameFailure.unsupported
        }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "#EXTM3U" else { throw PreviewFrameFailure.unsupported }
        var master = false
        var candidate: [String: String]?
        var variant: (Int, URL)?
        var complete = false
        var initialization: URL?
        var result: Self?
        for line in lines.dropFirst() where !line.isEmpty {
            if line.hasPrefix("#EXT-X-KEY:") || line.hasPrefix("#EXT-X-SESSION-KEY:") ||
                line.hasPrefix("#EXT-X-I-FRAMES-ONLY") || line.hasPrefix("#EXT-X-BYTERANGE:") {
                throw PreviewFrameFailure.unsupported
            }
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                master = true
                candidate = HLSMasterPlaylistParser.parseAttributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let attrs = HLSMasterPlaylistParser.parseAttributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                guard let uri = attrs["URI"], attrs["BYTERANGE"] == nil,
                      let url = URL(string: uri, relativeTo: base)?.absoluteURL else { throw PreviewFrameFailure.unsupported }
                initialization = url
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst(8).prefix(while: { $0 != "," })
                complete = Double(value).map { $0.isFinite && $0 > 0 } ?? false
            } else if line == "#EXT-X-GAP" { complete = false }
            else if !line.hasPrefix("#") {
                defer { candidate = nil; complete = false }
                guard let url = URL(string: line, relativeTo: base)?.absoluteURL else { continue }
                if let attrs = candidate {
                    if let rate = attrs["BANDWIDTH"].flatMap(Int.init), rate > 0,
                       rate < (variant?.0 ?? .max), supported(attrs) { variant = (rate, url) }
                } else if complete { result = .segment(initialization: initialization, media: url) }
            }
        }
        if master, let variant { return .variant(variant.1) }
        if !master, let result { return result }
        throw PreviewFrameFailure.unsupported
    }
}
