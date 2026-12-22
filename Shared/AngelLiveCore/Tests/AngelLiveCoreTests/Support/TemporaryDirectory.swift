import Foundation

/// Keep lazy creation for tests that exercise the first write or a missing path.
func temporaryDirectoryURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

func makeTemporaryDirectory() throws -> URL {
    let url = temporaryDirectoryURL()
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}
