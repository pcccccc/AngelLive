import Foundation
import ImageIO
import UniformTypeIdentifiers

/// PreviewSnapshotStore 独占。单个二进制文件把图像和版本一起原子发布。
final class PreviewSnapshotDisk {
    private struct File: Codable {
        let metadata: PreviewSnapshot.Metadata
        let jpeg: Data
    }
    private struct Item {
        var metadata: PreviewSnapshot.Metadata
        let allocated: Int64
    }

    #if os(tvOS)
    static let defaultLimit: Int64 = 100 << 20
    #elseif os(macOS)
    static let defaultLimit: Int64 = 192 << 20
    #else
    static let defaultLimit: Int64 = 128 << 20
    #endif

    private let directory: URL
    private let limit: Int64
    private var privacy: GuidePrivacy?
    private var items: [URL: Item] = [:]
    private var prepared = false
    private let manager = FileManager.default

    init(directory: URL, limit: Int64, privacy: GuidePrivacy?) {
        self.directory = directory.resolvingSymlinksInPath()
        self.limit = limit
        self.privacy = privacy
    }

    private func digest(_ parts: [String]) throws -> String {
        if privacy == nil { privacy = try GuidePrivacy.device(owner: "preview", account: "preview-storage-key") }
        guard let privacy else { throw GuideIssue.unavailable }
        return privacy.key(parts).replacingOccurrences(of: "/", with: "_")
    }

    private func folder(_ key: ChannelKey) throws -> URL {
        try directory.appendingPathComponent(digest([key.scope]), isDirectory: true)
            .appendingPathComponent(digest([key.scope, key.instanceID.uuidString]), isDirectory: true)
    }

    private func url(_ key: ChannelKey, kind: PreviewSnapshotKind) throws -> URL {
        try folder(key).appendingPathComponent(digest([key.roomID, kind.rawValue])).appendingPathExtension("snapshot")
    }

    private func valid(_ file: File) -> Bool {
        let info = file.metadata
        guard file.jpeg.count == info.byteCount, file.jpeg.count <= 2 << 20,
              (1...960).contains(info.pixelWidth), (1...960).contains(info.pixelHeight),
              let source = CGImageSourceCreateWithData(file.jpeg as CFData, nil),
              CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString,
              CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              props[kCGImagePropertyPixelWidth] as? Int == info.pixelWidth,
              props[kCGImagePropertyPixelHeight] as? Int == info.pixelHeight else { return false }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 16,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) != nil && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    private func load(_ url: URL) throws -> File {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              (values.fileSize ?? .max) < 3 << 20 else { throw GuideIssue.limit }
        let result = try PropertyListDecoder().decode(File.self, from: Data(contentsOf: url))
        guard valid(result) else { throw GuideIssue.unavailable }
        return result
    }

    private func index(_ url: URL, _ info: PreviewSnapshot.Metadata) throws {
        let values = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .contentModificationDateKey])
        var metadata = info
        metadata.lastAccessedAt = values.contentModificationDate ?? info.lastAccessedAt
        items[url] = Item(metadata: metadata, allocated: Int64(values.totalFileAllocatedSize ?? info.byteCount))
    }

    private func prepare(at now: Date, cancellable: Bool = true) throws {
        guard !prepared else { return }
        if let files = manager.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let url as URL in files where !url.hasDirectoryPath {
                if cancellable { try Task.checkCancellation() }
                guard url.pathExtension == "snapshot", let file = try? load(url) else {
                    try remove(url)
                    continue
                }
                try index(url.resolvingSymlinksInPath(), file.metadata)
            }
        }
        try evict(at: now)
        prepared = true
    }

    private func remove(_ url: URL) throws {
        if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
        items[url] = nil
    }

    private func evict(at now: Date) throws {
        for (url, item) in items where item.metadata.expiresAt <= now { try remove(url) }
        var size = items.values.reduce(Int64(0)) { $0 + $1.allocated }
        guard size > limit else { return }
        for (url, item) in items.sorted(by: { $0.value.metadata.lastAccessedAt < $1.value.metadata.lastAccessedAt }) {
            try remove(url)
            size -= item.allocated
            if size <= limit * 85 / 100 { break }
        }
    }

    func write(_ image: PreviewImage, for identity: PreviewIdentity, kind: PreviewSnapshotKind,
               programme: DateInterval?, capturedAt: Date, now: Date) throws -> Bool {
        try prepare(at: now)
        let target = try url(identity.key, kind: kind)
        let expiry = min(capturedAt + 600, programme?.end ?? .distantFuture)
        guard expiry > now, capturedAt <= now, capturedAt >= (programme?.start ?? .distantPast),
              capturedAt >= (items[target]?.metadata.capturedAt ?? .distantPast) else { return false }
        let info = PreviewSnapshot.Metadata(kind: kind, capturedAt: capturedAt, expiresAt: expiry,
            sourceRevision: identity.sourceRevision, contentRevision: identity.contentRevision,
            byteCount: image.jpeg.count, lastAccessedAt: now, pixelWidth: image.pixelWidth,
            pixelHeight: image.pixelHeight, programme: programme)
        let file = File(metadata: info, jpeg: image.jpeg)
        guard valid(file) else { return false }
        try GuideFiles.prepare(directory)
        try GuideFiles.prepare(target.deletingLastPathComponent())
        let encoded = try PropertyListEncoder().encode(file)
        try Task.checkCancellation()
        // Foundation 的 atomic 选项使用同卷随机临时文件并以 rename 替换。
        try encoded.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try manager.setAttributes([.modificationDate: now], ofItemAtPath: target.path)
        try index(target, info)
        try evict(at: now)
        return items[target] != nil
    }

    func read(_ identity: PreviewIdentity, kind: PreviewSnapshotKind, programme: DateInterval?,
              now: Date, generation: UInt64) throws -> PreviewSnapshot? {
        try prepare(at: now)
        let target = try url(identity.key, kind: kind)
        guard var item = items[target] else { return nil }
        var info = item.metadata
        guard info.sourceRevision == identity.sourceRevision, info.contentRevision == identity.contentRevision,
              info.kind == kind, info.capturedAt <= now else { return nil }
        info.expiresAt = min(info.expiresAt, programme?.end ?? .distantFuture)
        guard info.expiresAt > now, info.capturedAt >= (programme?.start ?? .distantPast),
              let file = try? load(target) else {
            try remove(target)
            return nil
        }
        if let programme {
            guard info.programme == nil || info.programme == programme else { return nil }
            info.programme = programme
        }
        if info.programme != file.metadata.programme || info.expiresAt != file.metadata.expiresAt {
            // 首次晚到的节目边界也必须跨冷启动生效，不能仅缩短进程内索引。
            let encoded = try PropertyListEncoder().encode(File(metadata: info, jpeg: file.jpeg))
            try Task.checkCancellation()
            try encoded.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try index(target, info)
            guard let updated = items[target] else { return nil }
            item = updated
        }
        try manager.setAttributes([.modificationDate: now], ofItemAtPath: target.path)
        info.lastAccessedAt = now
        item.metadata = info
        items[target] = item
        let candidate = PreviewCandidate(level: kind.level, identity: identity,
            reference: try digest([identity.key.scope, identity.key.instanceID.uuidString, target.lastPathComponent,
                                   identity.sourceRevision, identity.contentRevision, String(info.capturedAt.timeIntervalSince1970)]),
            capturedAt: info.capturedAt, programme: programme ?? info.programme,
            pixels: CGSize(width: info.pixelWidth, height: info.pixelHeight), purgeGeneration: generation)
        return PreviewSnapshot(metadata: info, jpeg: file.jpeg, candidate: candidate)
    }

    func size() -> Int64 { CacheMaintenanceService.directorySize(at: directory) }

    func clear(_ kind: PreviewSnapshotKind? = nil, scope: String? = nil, instanceID: UUID? = nil) throws {
        if let kind {
            try prepare(at: .distantPast, cancellable: false)
            for (url, item) in items where item.metadata.kind == kind { try remove(url) }
        } else {
            let target: URL
            if let scope, let instanceID {
                target = try folder(ChannelKey(scope: scope, instanceID: instanceID, roomID: ""))
            } else if let scope {
                target = directory.appendingPathComponent(try digest([scope]), isDirectory: true)
            } else { target = directory }
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            items.removeAll()
            prepared = false
        }
    }
}
