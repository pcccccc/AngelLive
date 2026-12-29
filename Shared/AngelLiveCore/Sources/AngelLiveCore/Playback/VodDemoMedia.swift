#if DEBUG
internal import AVFoundation
import AudioToolbox
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

public actor VodDemoMedia {
    public static let shared = VodDemoMedia()

    public struct Files: Sendable {
        public let directory: URL
    }

    /// The catalog uses real artwork but doesn't need to encode a minute of video.
    @concurrent
    static func prepareCatalogArtwork(in directory: URL) async throws -> Files {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = try DemoWriter.writeArtwork(in: directory)
        return Files(directory: directory)
    }

    private var files: Files?
    private var shortDramaURL: URL?

    func shortDramaSample() async throws -> URL {
        if let shortDramaURL { return shortDramaURL }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        try await DemoWriter.writeShortDrama(to: url)
        shortDramaURL = url
        return url
    }

    public func prepare() async throws -> Files {
        if let files { return files }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let generated = try await DemoWriter.generate(in: directory)
        files = generated
        return generated
    }
}

nonisolated private enum DemoWriter {
    private enum MediaError: Error { case writer, sample, artwork }
    private static let frameRate: Int32 = 24
    private static let duration: Int = 60
    private static let sampleRate = 24_000
    private static let width = 480
    private static let height = 270

    @concurrent
    static func generate(in directory: URL) async throws -> VodDemoMedia.Files {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let stills = try writeArtwork(in: directory)
            try await video(at: directory.appendingPathComponent("sample.mp4"), stills: stills)
            try writeSubtitles(in: directory)
            return .init(directory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func videoTrack(frameRate: Int32) -> (AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor) {
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_200_000,
                AVVideoExpectedSourceFrameRateKey: frameRate,
                AVVideoMaxKeyFrameIntervalKey: frameRate * 2,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        return (video, pixels)
    }

    /// Short-drama demos need a seekable timeline and real preview frames, without waiting
    /// for the full multi-track fixture to encode before the first episode can open.
    @concurrent
    static func writeShortDrama(to url: URL) async throws {
        let stills = try DemoArtwork.stills(width: width, height: height).map { image in
            guard let image else { throw MediaError.artwork }
            return image
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let fps: Int32 = 2
        let frameCount = 178 * Int(fps)
        let (video, pixels) = videoTrack(frameRate: fps)
        guard writer.canAdd(video) else { throw MediaError.writer }
        writer.add(video)
        guard writer.startWriting() else { throw writer.error ?? MediaError.writer }
        writer.startSession(atSourceTime: .zero)
        do {
            guard let pool = pixels.pixelBufferPool else { throw MediaError.writer }
            for index in 0..<frameCount {
                try Task.checkCancellation()
                while !video.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? MediaError.writer }
                    try await Task.sleep(for: .milliseconds(3))
                }
                let frame = index * duration * Int(frameRate) / frameCount
                let pixel = try frameBuffer(pool: pool, frame: frame, stills: stills)
                let time = CMTime(value: Int64(index), timescale: fps)
                guard pixels.append(pixel, withPresentationTime: time) else { throw writer.error ?? MediaError.writer }
            }
            video.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: Int64(frameCount), timescale: fps))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? MediaError.writer }
        } catch {
            writer.cancelWriting()
            throw error
        }
    }

    private static func video(at url: URL, stills: [CGImage]) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let (video, pixels) = videoTrack(frameRate: frameRate)
        let aac: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ]
        let audio = [
            AVAssetWriterInput(mediaType: .audio, outputSettings: aac),
            AVAssetWriterInput(mediaType: .audio, outputSettings: aac)
        ]
        audio[0].extendedLanguageTag = "zh"
        audio[1].extendedLanguageTag = "en"
        let audioFormat = try pcmFormat()
        let subtitleFormat = try textFormat()
        let subtitles = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: subtitleFormat)
        subtitles.extendedLanguageTag = "zh"
        let inputs = [video] + audio + [subtitles]
        for input in inputs {
            guard writer.canAdd(input) else { throw MediaError.writer }
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? MediaError.writer }
        writer.startSession(atSourceTime: .zero)

        do {
            guard let pool = pixels.pixelBufferPool else { throw MediaError.writer }
            let cue = try textSample("内嵌字幕 · 演示", at: 0, duration: duration, format: subtitleFormat)
            let frameCount = duration * Int(frameRate)
            var videoFrame = 0
            var audioFrames = Array(repeating: 0, count: audio.count)
            var wroteSubtitle = false
            while videoFrame < frameCount || audioFrames.contains(where: { $0 < frameCount }) || !wroteSubtitle {
                try Task.checkCancellation()
                guard writer.status == .writing else { throw writer.error ?? MediaError.writer }
                // The writer interleaves tracks. A temporarily blocked input must
                // let the other inputs advance before it can accept more data.
                var wroteSample = false
                if !wroteSubtitle && subtitles.isReadyForMoreMediaData {
                    guard subtitles.append(cue) else { throw writer.error ?? MediaError.writer }
                    subtitles.markAsFinished()
                    wroteSubtitle = true
                    wroteSample = true
                }
                if videoFrame < frameCount && video.isReadyForMoreMediaData {
                    let pixel = try frameBuffer(pool: pool, frame: videoFrame, stills: stills)
                    let time = CMTime(value: Int64(videoFrame), timescale: frameRate)
                    guard pixels.append(pixel, withPresentationTime: time) else { throw writer.error ?? MediaError.writer }
                    videoFrame += 1
                    if videoFrame == frameCount { video.markAsFinished() }
                    wroteSample = true
                }
                for (index, input) in audio.enumerated()
                    where audioFrames[index] < frameCount && input.isReadyForMoreMediaData {
                    let sample = try audioSample(frame: audioFrames[index], frequency: index == 0 ? 220 : 330,
                                                 format: audioFormat)
                    guard input.append(sample) else { throw writer.error ?? MediaError.writer }
                    audioFrames[index] += 1
                    if audioFrames[index] == frameCount { input.markAsFinished() }
                    wroteSample = true
                }
                if !wroteSample { try await Task.sleep(for: .milliseconds(3)) }
            }
            writer.endSession(atSourceTime: CMTime(value: Int64(duration), timescale: 1))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? MediaError.writer }
        } catch {
            writer.cancelWriting()
            throw error
        }
    }

    private static func frameBuffer(pool: CVPixelBufferPool, frame: Int, stills: [CGImage]) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &result) == kCVReturnSuccess, let pixel = result,
              CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { throw MediaError.sample }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { throw MediaError.sample }
        let shotLength = duration * Int(frameRate) / stills.count
        let shot = frame / shotLength
        let progress = CGFloat(frame % shotLength) / CGFloat(shotLength - 1)
        let eased = progress * progress * (3 - 2 * progress)
        let travel = shot.isMultiple(of: 2) ? eased : 1 - eased
        let scale = 1.02 + 0.08 * travel
        let w = CGFloat(width), h = CGFloat(height)
        let rect = CGRect(x: -w * (scale - 1) * (0.3 + 0.4 * eased),
                          y: -h * (scale - 1) * 0.5, width: w * scale, height: h * scale)
        context.interpolationQuality = .high
        context.draw(stills[shot], in: rect)
        return pixel
    }

    private static func pcmFormat() throws -> CMAudioFormatDescription {
        var stream = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &stream, layoutSize: 0, layout: nil,
                                                    magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                    formatDescriptionOut: &format)
        guard status == noErr, let format else { throw MediaError.sample }
        return format
    }

    private static func audioSample(frame: Int, frequency: Double, format: CMAudioFormatDescription) throws -> CMSampleBuffer {
        let count = sampleRate / Int(frameRate)
        let start = frame * count
        let samples = (0..<count).map { index -> Float in
            let t = Double(start + index) / Double(sampleRate)
            let envelope = pow(max(0, sin(t * .pi / 2)), 2)
            return Float(sin(t * frequency * 2 * .pi) * envelope * 0.035)
        }
        let buffer = try samples.withUnsafeBytes { try blockBuffer(copying: $0) }
        return try makeSample(
            buffer, format: format, count: count, bytesPerSample: MemoryLayout<Float>.size,
            start: CMTime(value: Int64(start), timescale: Int32(sampleRate)),
            duration: CMTime(value: 1, timescale: Int32(sampleRate))
        )
    }

    private static func textFormat() throws -> CMFormatDescription {
        // ISO timed-text sample description. The writer needs the default style
        // and font table to serialize an embedded subtitle track in MP4.
        let description: [UInt8] = [
            0, 0, 0, 64, 0x74, 0x78, 0x33, 0x67, // Size and tx3g format code
            0, 0, 0, 0, 0, 0, 0, 1, // Reserved bytes and data reference
            0, 0, 0, 0, 0, 255, // Display flags, centered text, bottom alignment
            0, 0, 0, 0, // Transparent background
            0, 0, 0, 0, 0, 0, 0, 0, // Default text box
            0, 0, 0, 0, 0, 1, 0, 20, 255, 255, 255, 255, // White 20pt text, font 1
            0, 0, 0, 18, 0x66, 0x74, 0x61, 0x62, // Font table size and format code
            0, 1, 0, 1, 5, 0x53, 0x65, 0x72, 0x69, 0x66 // One font: Serif
        ]
        var format: CMFormatDescription?
        let status = CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(
            allocator: nil, bigEndianTextDescriptionData: description, size: description.count,
            flavor: nil, mediaType: kCMMediaType_Subtitle, formatDescriptionOut: &format
        )
        guard status == noErr, let format else { throw MediaError.sample }
        return format
    }

    private static func textSample(_ text: String, at start: Int, duration: Int,
                                   format: CMFormatDescription) throws -> CMSampleBuffer {
        let data = Array(text.utf8)
        let bytes = [UInt8(data.count >> 8), UInt8(data.count & 255)] + data
        let buffer = try bytes.withUnsafeBytes { try blockBuffer(copying: $0) }
        return try makeSample(buffer, format: format, count: 1, bytesPerSample: bytes.count,
                              start: CMTime(value: Int64(start), timescale: 1),
                              duration: CMTime(value: Int64(duration), timescale: 1))
    }

    private static func blockBuffer(copying bytes: UnsafeRawBufferPointer) throws -> CMBlockBuffer {
        var buffer: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count,
                                                       blockAllocator: nil, customBlockSource: nil,
                                                       offsetToData: 0, dataLength: bytes.count, flags: 0,
                                                       blockBufferOut: &buffer)
        guard status == noErr, let buffer, let base = bytes.baseAddress,
              CMBlockBufferReplaceDataBytes(with: base, blockBuffer: buffer, offsetIntoDestination: 0,
                                            dataLength: bytes.count) == noErr else { throw MediaError.sample }
        return buffer
    }

    private static func makeSample(_ block: CMBlockBuffer, format: CMFormatDescription, count: Int, bytesPerSample: Int,
                                   start: CMTime, duration: CMTime) throws -> CMSampleBuffer {
        var result: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: start, decodeTimeStamp: .invalid)
        var bytesPerSample = bytesPerSample
        let status = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                                               sampleCount: count, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                               sampleSizeEntryCount: 1, sampleSizeArray: &bytesPerSample,
                                               sampleBufferOut: &result)
        guard status == noErr, let result else { throw MediaError.sample }
        return result
    }

    static func writeArtwork(in directory: URL) throws -> [CGImage] {
        func write(_ image: CGImage?, name: String) throws -> CGImage {
            let url = directory.appendingPathComponent(name)
            guard let image,
                  let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw MediaError.artwork }
            let options = [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary
            CGImageDestinationAddImage(destination, image, options)
            guard CGImageDestinationFinalize(destination) else { throw MediaError.artwork }
            return image
        }
        _ = try write(DemoArtwork.seriesImage, name: "series-hero.jpg")
        _ = try write(DemoArtwork.movieImage, name: "movie-hero.jpg")
        _ = try write(DemoArtwork.seriesPoster, name: "series.jpg")
        _ = try write(DemoArtwork.moviePoster, name: "movie.jpg")
        if PosterDemoPage.current?.usesLiveFavorites == true {
            for (index, file) in PosterDemoSource.liveArtwork.enumerated() {
                _ = try write(liveCover(index), name: file)
            }
        }
        let stills = DemoArtwork.stills(width: width, height: height)
        return try stills.enumerated().map { index, image in
            try write(image, name: "still-\(index + 1).jpg")
        }
    }

    /// 纯色图案与人形剪影，让上缘裁切、左右羽化和不同明度下的内环均可量测。
    static func liveCover(_ index: Int) -> CGImage? {
        let portrait = index.isMultiple(of: 2)
        let width = portrait ? 540 : 960
        let height = portrait ? 960 : 540
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: CGFloat(width), y: CGFloat(height))
        let tint = CGFloat(index % 7) / 8
        context.setFillColor(red: 0.14 + tint, green: 0.43, blue: 0.78 - tint * 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        context.setFillColor(red: 1, green: 0.83, blue: 0.44, alpha: 0.5)
        context.fillEllipse(in: CGRect(x: 0.16 + tint / 4, y: 0.44, width: 0.58, height: 0.58))
        context.setFillColor(red: 0.06, green: 0.1, blue: 0.23, alpha: 0.85)
        if portrait {
            context.fillEllipse(in: CGRect(x: 0.25, y: 0.65, width: 0.5, height: 0.29))
            context.fillEllipse(in: CGRect(x: -0.04, y: -0.15, width: 1.08, height: 0.78))
            context.setFillColor(red: 0.96, green: 0.73, blue: 0.58, alpha: 1)
            context.fillEllipse(in: CGRect(x: 0.31, y: 0.61, width: 0.38, height: 0.24))
        } else {
            for column in 0..<12 {
                context.fill(CGRect(x: CGFloat(column) / 12, y: 0, width: 0.084,
                                    height: 0.18 + CGFloat((column * 13 + index) % 7) / 18))
            }
        }
        return context.makeImage()
    }

    private static func writeSubtitles(in directory: URL) throws {
        let srt = "1\n00:00:01,000 --> 00:00:59,000\n雾灯亮起 · SRT\n"
        let vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:59.000\n潮声渐近 · VTT\n"
        let ass = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 640
        PlayResY: 360
        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,PingFang SC,20,&H0038D7FF,&H00FFFFFF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,12,12,24,1
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:01.00,0:00:59.00,Default,,0,0,0,,灯光照向海面 · ASS

        """
        for (name, text) in [("srt", srt), ("vtt", vtt), ("ass", ass)] {
            try text.write(to: directory.appendingPathComponent("sample.\(name)"), atomically: true, encoding: .utf8)
        }
    }
}
#endif
