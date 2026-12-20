import CryptoKit
import Foundation

/// Joins a separate video file and audio file into one static DASH manifest, so a
/// single FFmpeg demuxer opens both inputs and the player keeps one audio clock.
struct SeparateAudioManifest: Sendable {
    /// FFmpeg's DASH demuxer only accepts file and http(s) children; a manifest opened
    /// from a local file inherits a whitelist without http, so it must be widened.
    static let protocolWhitelist = "file,http,https,tcp,tls,crypto,data"
    /// The DASH demuxer forwards this option (not `decryption_key`) to its CENC children.
    static let decryptionKeyOption = "cenc_decryption_key"

    // Serialize temporary-file operations without occupying the main actor or a
    // cooperative executor thread. Only immutable URLs cross this boundary.
    static let ioQueue = DispatchQueue(label: "AngelLive.separate-audio.manifest", qos: .utility)
    let fileURL: URL
    private let videoURL: URL
    private let audioURL: URL

    init(videoURL: URL, audioURL: URL, directory: URL = defaultDirectory) {
        self.videoURL = videoURL
        self.audioURL = audioURL
        // Identical streams can be opened concurrently. A cancelled writer must
        // never remove another player's file, even on a same-URL replacement.
        let digest = SHA256.hash(data: Data(UUID().uuidString.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        fileURL = directory.appending(component: "\(name).mpd", directoryHint: .notDirectory)
    }

    static func xml(videoURL: URL, audioURL: URL) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <MPD xmlns="urn:mpeg:DASH:schema:MPD:2011" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" type="static" minBufferTime="PT1.5S">
          <Period>
            <AdaptationSet mimeType="video/mp4"><Representation id="v1"><BaseURL>\(escape(videoURL.absoluteString))</BaseURL></Representation></AdaptationSet>
            <AdaptationSet mimeType="audio/mp4"><Representation id="a1"><BaseURL>\(escape(audioURL.absoluteString))</BaseURL></Representation></AdaptationSet>
          </Period>
        </MPD>
        """
    }

    func write() async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { continuation in
            Self.ioQueue.async {
                continuation.resume(with: Result {
                    try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    try Data(Self.xml(videoURL: videoURL, audioURL: audioURL).utf8)
                        .write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                })
            }
        }
    }

    func remove() {
        Self.ioQueue.async { [fileURL] in
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    static var defaultDirectory: URL {
        URL.temporaryDirectory.appending(component: "SeparateAudioManifests", directoryHint: .isDirectory)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
