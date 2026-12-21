import AcknowList
import Foundation

@MainActor
public enum OpenSourceAcknowledgementsLoader {
    // Neither AcknowList nor Acknow is Sendable. Only the main actor owns the
    // decoded list after it is transferred from the worker.
    @MainActor
    private final class Packages {
        let list: AcknowList

        init(_ list: AcknowList) { self.list = list }
    }

    private static var loads: [URL: Task<Packages, Error>] = [:]

    public static func load(bundle: Bundle = .main) async throws -> AcknowList {
        try await load(bundle: bundle, read: { try Data(contentsOf: $0) })
    }

    static func load(bundle: Bundle, read: @escaping @Sendable (URL) throws -> Data) async throws -> AcknowList {
        try Task.checkCancellation()
        let key = bundle.bundleURL
        let task: Task<Packages, Error>
        if let existing = loads[key] {
            task = existing
        } else {
            // The bundle is immutable. A disappearing view must not cancel another
            // consumer's read. Keep successful tasks and allow retries on failure.
            task = Task {
                do {
                    let list = try await decode(bundle: bundle, read: read)
                    return Packages(list)
                } catch {
                    loads[key] = nil
                    throw error
                }
            }
            loads[key] = task
        }
        let packages = try await task.value
        try Task.checkCancellation()
        return packages.list
    }

    @concurrent
    private static func decode(
        bundle: Bundle,
        read: @Sendable (URL) throws -> Data
    ) async throws -> sending AcknowList {
        guard let url = bundle.url(forResource: "Package", withExtension: "resolved") else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return try AcknowPackageDecoder().decode(from: read(url))
    }
}
