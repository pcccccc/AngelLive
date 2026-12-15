import Foundation
import os

public struct LiveParsePluginStorage: Sendable {
    // All in-process state.json mutations, including manager-less installs,
    // read and replace the file under this lock. Readers see an atomic snapshot.
    private static let stateWriteLock = NSLock()
    // The lock owns the process-wide revision. Readers sample it before disk I/O.
    private static let mutationRevision = OSAllocatedUnfairLock(initialState: UInt64(1))

    static var currentMutationRevision: UInt64 {
        mutationRevision.withLock { $0 }
    }

    static func bumpMutationRevision() {
        mutationRevision.withLock { $0 &+= 1 }
    }

    public let baseDirectory: URL

    public init(baseDirectory: URL? = nil) throws {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
            return
        }

        let supportDir = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        self.baseDirectory = supportDir.appendingPathComponent("LiveParse", isDirectory: true)
    }

    public var pluginsRootDirectory: URL {
        baseDirectory.appendingPathComponent("plugins", isDirectory: true)
    }

    public var stateFileURL: URL {
        baseDirectory.appendingPathComponent("state.json", isDirectory: false)
    }

    public func ensureDirectories() throws {
        try Self.rejectSymbolicLink(pluginsRootDirectory)
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pluginsRootDirectory, withIntermediateDirectories: true)
    }

    public func loadState() -> LiveParsePluginState {
        (try? readStoredState()) ?? .init()
    }

    private func readStoredState() throws -> LiveParsePluginState {
        do {
            let data = try Data(contentsOf: stateFileURL)
            return try JSONDecoder().decode(LiveParsePluginState.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return .init()
        }
    }

    public func saveState(_ state: LiveParsePluginState) throws {
        for (pluginId, record) in state.plugins {
            try Self.validatePathComponent(pluginId)
            if let version = record.pinnedVersion { try Self.validatePathComponent(version) }
            if let version = record.lastGoodVersion { try Self.validatePathComponent(version) }
        }
        try Self.stateWriteLock.withLock { try writeState(state) }
    }

    private func writeState(_ state: LiveParsePluginState) throws {
        try ensureDirectories()
        try JSONEncoder().encode(state).write(to: stateFileURL, options: .atomic)
        Self.bumpMutationRevision()
    }

    private func updateStoredState(_ update: (inout LiveParsePluginState) -> Void) throws -> LiveParsePluginState {
        try Self.stateWriteLock.withLock {
            var stored = try readStoredState()
            update(&stored)
            try writeState(stored)
            return stored
        }
    }

    func removePluginRecord(pluginId: String) throws {
        try Self.validatePathComponent(pluginId)
        _ = try updateStoredState { $0.plugins.removeValue(forKey: pluginId) }
    }

    func setPinnedVersion(pluginId: String, version: String?) throws -> LiveParsePluginState {
        try Self.validatePathComponent(pluginId)
        if let version { try Self.validatePathComponent(version) }
        return try updateStoredState { $0.plugins[pluginId, default: .init()].pinnedVersion = version }
    }

    @discardableResult
    func setLastGoodVersion(
        pluginId: String,
        version: String?,
        sourceURL: String? = nil,
        approvedLoginRequired: Bool? = nil,
        approvedCredentialDomains: [String]? = nil
    ) throws -> LiveParsePluginState {
        try Self.validatePathComponent(pluginId)
        if let version { try Self.validatePathComponent(version) }
        return try updateStoredState { stored in
            var record = stored.plugins[pluginId] ?? .init()
            record.lastGoodVersion = version
            if let sourceURL { record.sourceURL = Self.normalizedSourceURL(sourceURL) }
            if let approvedLoginRequired { record.approvedLoginRequired = approvedLoginRequired }
            if let approvedCredentialDomains {
                record.approvedCredentialDomains = Set(approvedCredentialDomains).sorted()
            }
            stored.plugins[pluginId] = record
        }
    }

    static func normalizedSourceURL(_ source: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed) else { return trimmed }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        parts.fragment = nil
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        return parts.string ?? trimmed
    }

    /// Identifies the logical publisher of a subscription URL so official and test
    /// channels hosted under the same origin (or same repository tenant on shared
    /// code hosts) can publish higher-version test/release updates for each other
    /// without opening cross-publisher hijacking across unrelated origins.
    static func publisherIdentity(for source: String) -> String {
        let normalized = normalizedSourceURL(source)
        guard let parts = URLComponents(string: normalized),
              let scheme = parts.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = parts.host?.lowercased(),
              !host.isEmpty else {
            return normalized
        }
        let portSuffix = parts.port.map { ":\($0)" } ?? ""
        let origin = "\(scheme)://\(host)\(portSuffix)"
        let segments = parts.path.split(separator: "/").map(String.init)
        if (host == "raw.githubusercontent.com" || host == "github.com"), segments.count >= 2 {
            return "\(origin)/\(segments[0].lowercased())/\(segments[1].lowercased())"
        }
        if (host == "gist.githubusercontent.com" || host == "gist.github.com"), let owner = segments.first {
            return "\(origin)/\(owner.lowercased())"
        }
        return origin
    }

    static func isSamePublisher(_ lhs: String, _ rhs: String) -> Bool {
        publisherIdentity(for: lhs) == publisherIdentity(for: rhs)
    }

    public static func validatePathComponent(_ value: String) throws {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\"))
        guard !value.isEmpty, value != ".", value != "..",
              value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              value.rangeOfCharacter(from: forbidden) == nil else {
            throw LiveParsePluginError.invalidManifest("Expected a single plugin path component")
        }
    }

    private static func rejectSymbolicLink(_ directory: URL) throws {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: directory.path)) != nil {
            throw LiveParsePluginError.invalidManifest("Symbolic link in plugin directory path")
        }
    }

    private static func childDirectory(_ component: String, of parent: URL) throws -> URL {
        try validatePathComponent(component)
        let child = parent.appendingPathComponent(component, isDirectory: true)
        try rejectSymbolicLink(child)
        let directory = child.standardizedFileURL
        guard directory.deletingLastPathComponent().path == parent.standardizedFileURL.path else {
            throw LiveParsePluginError.invalidManifest("Plugin directory has an unexpected parent")
        }
        return directory
    }

    public func validatedPluginDirectory(pluginId: String) throws -> URL {
        try Self.rejectSymbolicLink(pluginsRootDirectory)
        return try Self.childDirectory(pluginId, of: pluginsRootDirectory)
    }

    public func validatedPluginVersionDirectory(pluginId: String, version: String) throws -> URL {
        try Self.childDirectory(version, of: validatedPluginDirectory(pluginId: pluginId))
    }

    /// Convenience for in-module demo and test fixtures with known identifiers.
    func pluginVersionDirectory(pluginId: String, version: String) -> URL {
        do {
            return try validatedPluginVersionDirectory(pluginId: pluginId, version: version)
        } catch {
            preconditionFailure("Invalid fixture plugin directory")
        }
    }

    public func listInstalledVersions(pluginId: String) -> [URL] {
        guard let dir = try? validatedPluginDirectory(pluginId: pluginId),
              let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
            return try? Self.childDirectory(url.lastPathComponent, of: dir)
        }
    }
}

