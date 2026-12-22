#if os(macOS)
import Foundation
@testable import AngelLiveCore

enum PluginArchiveFixture {
    /// Use the same two files and system archiver as installation tests on disk.
    /// Suspend the caller while zip runs so unrelated main-actor tests can make progress.
    @concurrent
    static func write(
        _ manifest: LiveParsePluginManifest,
        script: String = "var LiveParsePlugin = { apiVersion: 1 };",
        in directory: URL,
        to destination: URL
    ) async throws -> Int32 {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        try Data(script.utf8).write(to: directory.appendingPathComponent(manifest.entry))

        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = directory
        zip.arguments = ["-q", destination.path, "manifest.json", manifest.entry]
        return try await withCheckedThrowingContinuation { continuation in
            zip.terminationHandler = { process in
                continuation.resume(returning: process.terminationStatus)
            }
            do {
                try zip.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
#endif
