import Foundation
import SWCompression
import os.lock

public enum LiveParsePluginInstaller {
    // Every installer for this storage shares the reservation, including the synchronous ZIP API.
    // Only Set mutations run under the lock. Consent, script loading and disk I/O run outside it.
    private static let reservations = OSAllocatedUnfairLock(initialState: Set<String>())

    static func reserve(pluginId: String, storage: LiveParsePluginStorage) throws -> String {
        let directory = try storage.validatedPluginDirectory(pluginId: pluginId)
        let key = directory.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        guard reservations.withLock({ $0.insert(key).inserted }) else {
            throw LiveParsePluginError.installFailed("An installation is already in progress for this plugin")
        }
        return key
    }

    static func release(_ reservation: String) {
        _ = reservations.withLock { $0.remove(reservation) }
    }

    public static func install(zipData: Data, storage: LiveParsePluginStorage) throws -> LiveParsePluginManifest {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveParsePluginInstall", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let manifest = try extractPlugin(zipData: zipData, to: tempRoot)
        let reservation = try reserve(pluginId: manifest.pluginId, storage: storage)
        defer { release(reservation) }
        try placeExtractedPlugin(at: tempRoot, manifest: manifest, storage: storage, replacingExisting: false)
        return manifest
    }

    static func extractPlugin(zipData: Data, to directory: URL) throws -> LiveParsePluginManifest {
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.path) {
            let attributes = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink != true,
                  try fm.contentsOfDirectory(atPath: directory.path).isEmpty else {
                throw LiveParsePluginError.installFailed("Expected an empty staging directory")
            }
        }
        try extract(zipData: zipData, to: directory)
        let manifestURL = directory.appendingPathComponent("manifest.json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw LiveParsePluginError.invalidManifest("manifest.json not found")
        }
        return try LiveParsePluginManifest.load(from: manifestURL)
    }

    static func placeExtractedPlugin(
        at directory: URL,
        manifest: LiveParsePluginManifest,
        storage: LiveParsePluginStorage,
        replacingExisting: Bool,
        commit: (URL) throws -> Void = { _ in }
    ) throws {
        let fm = FileManager.default
        let destination = try storage.validatedPluginVersionDirectory(pluginId: manifest.pluginId, version: manifest.version)
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        // Finish any cross-volume copy before touching the old installation. The remaining
        // moves are between siblings, and hidden transaction directories are never candidates.
        let incoming = parent.appendingPathComponent(".incoming-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: incoming) }
        try fm.moveItem(at: directory, to: incoming)
        var backup: URL?
        var changedInstallation = false
        defer {
            if changedInstallation { LiveParsePluginStorage.bumpMutationRevision() }
        }
        if fm.fileExists(atPath: destination.path) {
            guard replacingExisting else { throw CocoaError(.fileWriteFileExists) }
            let previous = parent.appendingPathComponent(".backup-" + UUID().uuidString, isDirectory: true)
            try fm.moveItem(at: destination, to: previous)
            backup = previous
            changedInstallation = true
        }
        do {
            try fm.moveItem(at: incoming, to: destination)
            changedInstallation = true
            do {
                try commit(destination)
            } catch {
                try fm.removeItem(at: destination)
                throw error
            }
        } catch {
            if let backup { try fm.moveItem(at: backup, to: destination) }
            throw error
        }
        if let backup {
            do { try fm.removeItem(at: backup) }
            catch { Logger.warning("Could not clean up the previous plugin version after activation", category: .plugin) }
        }
    }

    public static func extract(zipData: Data, to destinationDirectory: URL) throws {
        let entries = try ZipContainer.open(container: zipData)

        for entry in entries {
            let relativePath = try sanitize(relativePath: entry.info.name)
            let targetURL = destinationDirectory.appendingPathComponent(relativePath, isDirectory: entry.info.type == .directory)

            if entry.info.type == .directory {
                try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            guard let data = entry.data else {
                continue
            }
            try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: targetURL, options: [.atomic])
        }
    }

    private static func sanitize(relativePath: String) throws -> String {
        // 兼容 Windows 风格的反斜杠路径分隔符
        let normalized = relativePath.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") {
            throw LiveParsePluginError.zipSlipDetected(relativePath)
        }
        let components = normalized.split(separator: "/").map(String.init)
        if components.contains("..") {
            throw LiveParsePluginError.zipSlipDetected(relativePath)
        }
        return components.joined(separator: "/")
    }
}

