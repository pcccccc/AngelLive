import Foundation
import Testing
@testable import AngelLiveDependencies

@Suite("Open source acknowledgements")
@MainActor
struct OpenSourceAcknowledgementsLoaderTests {
    @Test("Concurrent consumers share a background read and successful results stay local to each bundle")
    func sharedReadAndCache() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try fixture(in: root, name: "source-a")
        let second = try fixture(in: root, name: "source-b")
        try await confirmation { read in
            let requests = (0..<2).map { _ in
                Task { @MainActor in
                    let list = try await OpenSourceAcknowledgementsLoader.load(bundle: first.bundle) { url in
                        #expect(!Thread.isMainThread)
                        read()
                        return try Data(contentsOf: url)
                    }
                    return list.acknowledgements.map(\.title)
                }
            }
            for request in requests {
                let titles = try await request.value
                #expect(titles == ["source-a"])
            }
        }
        try Data("changed".utf8).write(to: first.file)
        let cached = try await OpenSourceAcknowledgementsLoader.load(bundle: first.bundle)
        #expect(cached.acknowledgements.map(\.title) == ["source-a"])
        let other = try await OpenSourceAcknowledgementsLoader.load(bundle: second.bundle)
        #expect(other.acknowledgements.map(\.title) == ["source-b"])
    }

    @Test("Cancellation and decoding failures leave the bundle available for a retry")
    func retryAfterFailure() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try fixture(in: root, name: "fixture")
        let cancelled = Task { @MainActor in
            _ = try await OpenSourceAcknowledgementsLoader.load(bundle: fixture.bundle)
        }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let valid = try Data(contentsOf: fixture.file)
        try Data("invalid".utf8).write(to: fixture.file)
        await #expect(throws: DecodingError.self) {
            _ = try await OpenSourceAcknowledgementsLoader.load(bundle: fixture.bundle)
        }
        try valid.write(to: fixture.file)
        let result = try await OpenSourceAcknowledgementsLoader.load(bundle: fixture.bundle)
        #expect(result.acknowledgements.map(\.title) == ["fixture"])
    }

    private func fixture(in root: URL, name: String) throws -> (bundle: Bundle, file: URL) {
        let directory = root.appendingPathComponent("\(name).bundle", isDirectory: true)
        #if os(macOS)
        let contents = directory.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        #else
        let contents = directory
        let resources = contents
        #endif
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "fixture.\(UUID())", "CFBundlePackageType": "BNDL"]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        let file = resources.appendingPathComponent("Package.resolved")
        let json = """
        {"version":3,"pins":[{"identity":"\(name)","location":"https://source.example.invalid/\(name)"}]}
        """
        try Data(json.utf8).write(to: file)
        return (try #require(Bundle(url: directory)), file)
    }
}
