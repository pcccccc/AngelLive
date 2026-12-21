import Foundation
import SWCompression
import UniformTypeIdentifiers
import zlib

public enum PlatformAppearanceThemeError: LocalizedError, Equatable, Sendable {
    case fileTooLarge
    case invalidArchive
    case unsafeEntryPath
    case unsupportedFormatVersion(Int)
    case missingManifest
    case invalidAsset(String)

    public var errorDescription: String? {
        switch self {
        case .fileTooLarge: "主题文件过大，请减少图片或单卡设置后重试。"
        case .invalidArchive: "主题文件格式无效或已损坏。"
        case .unsafeEntryPath: "主题文件包含不安全的文件路径。"
        case .unsupportedFormatVersion(let version): "不支持版本 \(version) 的主题文件。"
        case .missingManifest: "主题文件缺少配置清单。"
        case .invalidAsset: "主题图片缺失或无效。"
        }
    }
}

public struct PlatformAppearanceThemeManifest: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 1
    public var formatVersion = Self.currentFormatVersion
    public var name: String
    public var author: String?
    public var exportedAt: Date
    public var snapshot: PlatformAppearanceThemePayload

    public init(name: String, author: String? = nil, exportedAt: Date = .now, snapshot: PlatformAppearanceThemePayload) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = name.isEmpty ? "配置页外观主题" : String(name.prefix(60))
        self.author = author.isEmpty ? nil : String(author.prefix(40))
        self.exportedAt = exportedAt
        self.snapshot = snapshot
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .formatVersion)
        guard (1...Self.currentFormatVersion).contains(version) else {
            throw PlatformAppearanceThemeError.unsupportedFormatVersion(version)
        }
        try self.init(
            name: container.decode(String.self, forKey: .name),
            author: container.decodeIfPresent(String.self, forKey: .author),
            exportedAt: container.decode(Date.self, forKey: .exportedAt),
            snapshot: container.decode(PlatformAppearanceThemePayload.self, forKey: .snapshot)
        )
        formatVersion = version
    }
}

public struct PlatformAppearanceThemeCardPayload: Codable, Equatable, Sendable {
    public var pluginId: String
    public var logoMode: PlatformLogoMode
    public var titleVisibility: PlatformTitleVisibility
    public var backgroundOverride: PlatformBackgroundStyle?
    public var spansTwoColumns: Bool

    init(_ card: PlatformCardAppearanceOverride) {
        pluginId = card.pluginId
        logoMode = card.logoMode
        titleVisibility = card.titleVisibility
        backgroundOverride = card.backgroundOverride
        spansTwoColumns = card.spansTwoColumns
    }

    fileprivate func card(updatedAt: Date) -> PlatformCardAppearanceOverride {
        .init(pluginId: pluginId, logoMode: logoMode, titleVisibility: titleVisibility,
              backgroundOverride: backgroundOverride, spansTwoColumns: spansTwoColumns, updatedAt: updatedAt)
    }
}

/// Only visual settings cross the file boundary. Sync state belongs to the receiving account.
public struct PlatformAppearanceThemePayload: Codable, Equatable, Sendable {
    public var globalBackground: PlatformBackgroundStyle
    public var backgroundBlurRadius: Double
    public var contrastScrimEnabled: Bool
    public var gridDensity: PlatformGridDensity
    public var cardAspect: PlatformCardAspectPreset
    public var idiomMetrics: [PlatformDeviceIdiom: PlatformIdiomCustomMetrics]
    public var orderedPluginIds: [String]
    public var cardOverrides: [String: PlatformAppearanceThemeCardPayload]

    public init(snapshot: PlatformAppearanceSnapshot) {
        let value = snapshot.normalized
        globalBackground = value.globalBackground
        backgroundBlurRadius = value.backgroundBlurRadius
        contrastScrimEnabled = value.contrastScrimEnabled
        gridDensity = value.gridDensity
        cardAspect = value.cardAspect
        idiomMetrics = value.idiomMetrics
        orderedPluginIds = value.orderedPluginIds.filter(Self.isShareable)
        cardOverrides = value.cardOverrides.filter { Self.isShareable($0.key) }
            .mapValues(PlatformAppearanceThemeCardPayload.init)
    }

    private static func isShareable(_ id: String) -> Bool {
        guard let type = LiveType(rawValue: id) else { return false }
        let normalized = type.rawValue.lowercased()
        return !PlaylistPlatformIdentity.isPlaylist(normalized) && !DirectStreamPlatformIdentity.isDirectStream(normalized)
    }

    fileprivate func filtered(for installed: Set<String>?) -> Self {
        var result = self
        result.orderedPluginIds = orderedPluginIds.preservingFirstOccurrence.filter(Self.isShareable)
        result.cardOverrides = cardOverrides.filter { id, card in id == card.pluginId && Self.isShareable(id) }
        guard let installed else { return result }
        let dormant = Set(result.cardOverrides.keys).subtracting(installed)
        guard dormant.count > PlatformAppearanceThemeArchive.maxDormantOverrides else { return result }
        let ordered = result.orderedPluginIds.filter(dormant.contains)
        let ranked = ordered + dormant.subtracting(ordered).sorted()
        for id in ranked.dropFirst(PlatformAppearanceThemeArchive.maxDormantOverrides) {
            result.cardOverrides.removeValue(forKey: id)
        }
        return result
    }

    fileprivate mutating func normalizeVisuals() {
        globalBackground = globalBackground.normalized
        backgroundBlurRadius = (0...20).clamping(backgroundBlurRadius, fallback: 0)
        for (idiom, metrics) in idiomMetrics {
            idiomMetrics[idiom] = metrics.clamped(for: idiom)
        }
        for (id, var card) in cardOverrides {
            card.logoMode = card.logoMode.normalized
            card.backgroundOverride = card.backgroundOverride?.normalized
            cardOverrides[id] = card
        }
    }

    public var referencedAssetIDs: Set<String> {
        var ids = Set<String>()
        if let id = globalBackground.assetID { ids.insert(id) }
        for card in cardOverrides.values {
            if let id = card.logoMode.assetID { ids.insert(id) }
            if let id = card.backgroundOverride?.assetID { ids.insert(id) }
        }
        return ids
    }

    fileprivate mutating func remapAssets(_ exportedIDs: [String: String]) {
        func remap(_ style: PlatformBackgroundStyle) -> PlatformBackgroundStyle {
            guard case let .customImage(id, focalY) = style else { return style }
            guard let newID = exportedIDs[id] else { return .defaultAsset }
            return .customImage(assetID: newID, focalY: focalY)
        }
        globalBackground = remap(globalBackground)
        for (id, var card) in cardOverrides {
            card.backgroundOverride = card.backgroundOverride.map(remap)
            if let oldID = card.logoMode.assetID {
                card.logoMode = exportedIDs[oldID].map(PlatformLogoMode.customImage) ?? .auto
            }
            cardOverrides[id] = card
        }
    }

    public func applying(
        to base: PlatformAppearanceSnapshot, installedPluginIds: [String],
        keepCurrentOrder: Bool = true, applyCardOverrides: Bool = true, now: Date = .now
    ) -> PlatformAppearanceSnapshot {
        func timestamp(after previous: Date) -> Date {
            max(now, previous.addingTimeInterval(0.001))
        }
        let theme = filtered(for: Set(installedPluginIds))
        var next = base
        next.globalBackground = theme.globalBackground
        next.backgroundBlurRadius = theme.backgroundBlurRadius
        next.contrastScrimEnabled = theme.contrastScrimEnabled
        next.gridDensity = theme.gridDensity
        next.cardAspect = theme.cardAspect
        next.idiomMetrics = theme.idiomMetrics
        next.globalUpdatedAt = timestamp(after: base.globalUpdatedAt)
        for idiom in PlatformDeviceIdiom.allCases {
            next.idiomUpdatedAt[idiom] = timestamp(after: base.idiomUpdatedAt[idiom] ?? .distantPast)
        }
        if !keepCurrentOrder {
            next.orderedPluginIds = (theme.orderedPluginIds + base.orderedPluginIds + installedPluginIds)
                .preservingFirstOccurrence
            next.orderUpdatedAt = timestamp(after: base.orderUpdatedAt)
        }
        if applyCardOverrides {
            for (id, card) in theme.cardOverrides {
                let previous = max(base.appearance(for: id).updatedAt, base.latestReset(for: id) ?? .distantPast)
                next.cardOverrides[id] = card.card(updatedAt: timestamp(after: previous))
                next.resetTombstones.removeValue(forKey: id)
            }
        }
        return next.normalized
    }
}

public struct PlatformAppearanceThemePackage: Sendable {
    public let manifest: PlatformAppearanceThemeManifest
    public let assets: [String: Data]

    public struct PreviewSummary: Equatable, Sendable {
        public let matchedOverrideCount: Int
        public let dormantOverrideCount: Int
        public let totalAssetBytes: Int
    }

    public func previewSummary(installedPluginIds: Set<String>) -> PreviewSummary {
        let theme = manifest.snapshot.filtered(for: installedPluginIds)
        let matched = theme.cardOverrides.keys.filter(installedPluginIds.contains).count
        return .init(
            matchedOverrideCount: matched,
            dormantOverrideCount: theme.cardOverrides.count - matched,
            totalAssetBytes: theme.referencedAssetIDs.reduce(0) { $0 + (assets[$1]?.count ?? 0) }
        )
    }

    func storeAssets(in cache: PlatformAppearanceAssetCache, installedPluginIds: Set<String>) async throws {
        for id in manifest.snapshot.filtered(for: installedPluginIds).referencedAssetIDs.sorted() {
            try Task.checkCancellation()
            guard let data = assets[id] else { throw PlatformAppearanceThemeError.invalidAsset(id) }
            do {
                try await cache.storeDownloaded(data, assetID: id)
            } catch is PlatformAppearanceAssetCache.AssetError {
                throw PlatformAppearanceThemeError.invalidAsset(id)
            }
        }
    }

    @MainActor
    public func makePreviewLibrary(
        baseSnapshot: PlatformAppearanceSnapshot, installedPluginIds: [String],
        keepCurrentOrder: Bool, applyCardOverrides: Bool, baseDirectory: URL
    ) async throws -> PlatformAppearanceLibrary {
        let snapshot = manifest.snapshot.applying(
            to: baseSnapshot, installedPluginIds: installedPluginIds,
            keepCurrentOrder: keepCurrentOrder, applyCardOverrides: applyCardOverrides
        )
        let directory = baseDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        // Keep previews in memory. Cards left unchanged by the import still use their local images.
        var previewAssets: [String: Data] = [:]
        for id in snapshot.referencedAssetIDs {
            try Task.checkCancellation()
            if let bytes = assets[id] {
                previewAssets[id] = bytes
            } else {
                previewAssets[id] = try await PlatformAppearanceAssetCache.shared.data(for: id)
            }
        }
        let cache = PlatformAppearanceAssetCache(directory: directory.appending(path: "assets"), previewAssets: previewAssets)
        let store = PlatformAppearanceStore(directory: directory, useHostDefaults: false, initialSnapshot: snapshot)
        await store.ready()
        guard store.isReady else { throw CocoaError(.fileReadCorruptFile) }
        return PlatformAppearanceLibrary(store: store, artwork: .shared, assets: cache)
    }
}

public enum PlatformAppearanceThemeArchive {
    public static let fileExtension = "angellivetheme"
    public static var contentType: UTType {
        UTType(filenameExtension: fileExtension, conformingTo: .data) ?? .data
    }

    public static let maxDormantOverrides = 32
    private static let maxOverrides = 128
    private static let maxBytes = 10_000_000
    private static let maxExpandedBytes = 12_000_000
    private static let maxEntries = 48
    private static let manifestPath = "manifest.json"

    public static func exportData(
        from snapshot: PlatformAppearanceSnapshot, name: String, author: String? = nil,
        assets: PlatformAppearanceAssetCache = .shared
    ) async throws -> Data {
        var payload = PlatformAppearanceThemePayload(snapshot: snapshot)
        guard payload.cardOverrides.count <= maxOverrides else { throw PlatformAppearanceThemeError.fileTooLarge }
        var images: [String: Data] = [:]
        var exportedIDs: [String: String] = [:]
        var size = 0
        for id in payload.referencedAssetIDs.sorted() {
            try Task.checkCancellation()
            do {
                guard let data = try await assets.data(for: id) else { continue }
                try PlatformAppearanceAssetCache.validate(data, assetID: id)
                let clean = try PlatformAppearanceAssetCache.stripMetadataIfNeeded(data)
                let newID = PlatformAppearanceAssetCache.assetID(for: clean)
                exportedIDs[id] = newID
                if images.updateValue(clean, forKey: newID) == nil { size += clean.count }
                guard size <= maxBytes, images.count < maxEntries else { throw PlatformAppearanceThemeError.fileTooLarge }
            } catch is PlatformAppearanceAssetCache.AssetError {
                throw PlatformAppearanceThemeError.invalidAsset(id)
            }
        }
        payload.remapAssets(exportedIDs)
        let manifest = PlatformAppearanceThemeManifest(name: name, author: author, snapshot: payload)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(manifest)
        guard size + json.count <= maxBytes else { throw PlatformAppearanceThemeError.fileTooLarge }
        var zip = ZIPWriter()
        zip.append(manifestPath, data: json)
        for (id, data) in images.sorted(by: { $0.key < $1.key }) {
            zip.append("assets/" + id, data: data)
        }
        let data = zip.finish()
        guard data.count <= maxBytes else { throw PlatformAppearanceThemeError.fileTooLarge }
        return data
    }

    public static func readPackage(
        from url: URL, installedPluginIds: Set<String>? = nil
    ) throws -> PlatformAppearanceThemePackage {
        guard url.isFileURL else { throw PlatformAppearanceThemeError.invalidArchive }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize else { throw PlatformAppearanceThemeError.invalidArchive }
        guard size <= maxBytes else { throw PlatformAppearanceThemeError.fileTooLarge }
        return try readPackage(from: Data(contentsOf: url), installedPluginIds: installedPluginIds)
    }

    public static func readPackage(
        from data: Data, installedPluginIds: Set<String>? = nil
    ) throws -> PlatformAppearanceThemePackage {
        guard data.count <= maxBytes else { throw PlatformAppearanceThemeError.fileTooLarge }
        do {
            let files = try readZIP(data)
            guard let json = files[manifestPath] else { throw PlatformAppearanceThemeError.missingManifest }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var manifest = try decoder.decode(PlatformAppearanceThemeManifest.self, from: json)
            guard manifest.snapshot.cardOverrides.count <= maxOverrides else { throw PlatformAppearanceThemeError.fileTooLarge }
            manifest.snapshot = manifest.snapshot.filtered(for: installedPluginIds)
            var images: [String: Data] = [:]
            // Check IDs before normalization can replace a malformed image reference with a fallback.
            for id in manifest.snapshot.referencedAssetIDs.sorted() {
                guard let image = files["assets/" + id] else { throw PlatformAppearanceThemeError.invalidAsset(id) }
                do {
                    try PlatformAppearanceAssetCache.validate(image, assetID: id)
                } catch {
                    throw PlatformAppearanceThemeError.invalidAsset(id)
                }
                images[id] = image
            }
            manifest.snapshot.normalizeVisuals()
            return .init(manifest: manifest, assets: images)
        } catch let error as PlatformAppearanceThemeError {
            throw error
        } catch {
            throw PlatformAppearanceThemeError.invalidArchive
        }
    }
}

// MARK: - ZIP32

#if DEBUG && os(tvOS)
extension PlatformAppearanceThemeArchive {
    static func tvAuditZIP(manifest: LiveParsePluginManifest, script: Data) throws -> Data {
        var zip = ZIPWriter()
        zip.append("manifest.json", data: try JSONEncoder().encode(manifest))
        zip.append(manifest.entry, data: script)
        return zip.finish()
    }
}
#endif

private extension PlatformAppearanceThemeArchive {
    /// Images are already compressed. Store the entries verbatim with their IEEE CRC-32.
    struct ZIPWriter {
        private var bytes = Data()
        private var directory = Data()
        private var count: UInt16 = 0

        mutating func append(_ path: String, data: Data) {
            let name = Data(path.utf8)
            let crc = data.withUnsafeBytes { buffer in
                UInt32(crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)))
            }
            let offset = UInt32(bytes.count)
            var header = Data()
            header.appendLE(UInt16(20))       // version needed
            header.appendLE(UInt16(1 << 11))  // UTF-8
            header.appendLE(UInt16(0))        // stored
            header.appendLE(UInt16(0))        // midnight
            header.appendLE(UInt16(0x21))     // 1980-01-01, earliest DOS date
            header.appendLE(crc)
            header.appendLE(UInt32(data.count))
            header.appendLE(UInt32(data.count))
            header.appendLE(UInt16(name.count))
            header.appendLE(UInt16(0))        // no extra fields

            bytes.appendLE(UInt32(0x04034b50))
            bytes.append(header)
            bytes.append(name)
            bytes.append(data)

            directory.appendLE(UInt32(0x02014b50))
            directory.appendLE(UInt16(20))
            directory.append(header)
            directory.append(Data(count: 10)) // comment length, disk, internal and external attributes
            directory.appendLE(offset)
            directory.append(name)
            count += 1
        }

        mutating func finish() -> Data {
            let offset = UInt32(bytes.count)
            bytes.append(directory)
            bytes.appendLE(UInt32(0x06054b50))
            bytes.appendLE(UInt32(0))
            bytes.appendLE(count)
            bytes.appendLE(count)
            bytes.appendLE(UInt32(directory.count))
            bytes.appendLE(offset)
            bytes.appendLE(UInt16(0))
            return bytes
        }
    }

    static func readZIP(_ input: Data) throws -> [String: Data] {
        // SWCompression reads offsets directly and materializes every entry before returning.
        // Check both headers, including local names, and bound deflate output before opening.
        var data = Data(input)
        try preflight(&data)
        let entries: [ZipEntry]
        do {
            entries = try ZipContainer.open(container: data)
        } catch ZipError.wrongCRC(let processed) {
            if let name = processed.last?.info.name, name.hasPrefix("assets/") {
                throw PlatformAppearanceThemeError.invalidAsset(String(name.dropFirst("assets/".count)))
            }
            throw PlatformAppearanceThemeError.invalidArchive
        }
        var files: [String: Data] = [:]
        var total = 0
        for entry in entries {
            let name = entry.info.name
            guard entry.info.type != .symbolicLink else { throw PlatformAppearanceThemeError.unsafeEntryPath }
            if (name == "assets/" || name == "assets") && entry.info.size == 0 { continue }
            guard entry.info.type == .regular else { throw PlatformAppearanceThemeError.unsafeEntryPath }
            guard let bytes = entry.data, bytes.count == entry.info.size else {
                throw PlatformAppearanceThemeError.invalidArchive
            }
            total += bytes.count
            guard total <= maxExpandedBytes else { throw PlatformAppearanceThemeError.fileTooLarge }
            files[name] = bytes
        }
        return files
    }

    static func preflight(_ data: inout Data) throws {
        let invalid = PlatformAppearanceThemeError.invalidArchive
        let unsafe = PlatformAppearanceThemeError.unsafeEntryPath
        guard data.count >= 22,
              let end = data.range(of: Data([0x50, 0x4b, 0x05, 0x06]), options: .backwards,
                                   in: max(0, data.count - 22 - 65535)..<(data.count - 18))?.lowerBound,
              end + 22 + data.zip16(end + 20) == data.count, data.zip32(end + 4) == 0
        else { throw invalid }
        let count = data.zip16(end + 10)
        let directory = data.zip32(end + 16)
        guard count <= maxEntries else { throw PlatformAppearanceThemeError.fileTooLarge }
        guard count == data.zip16(end + 8), directory + data.zip32(end + 12) == end else { throw invalid }
        var cursor = directory
        var total = 0
        var names = Set<String>()
        var records: [Range<Int>] = []
        for _ in 0..<count {
            guard cursor + 46 <= end, data.zip32(cursor) == 0x02014b50, data.zip16(cursor + 34) == 0 else { throw invalid }
            let flags = data.zip16(cursor + 8)
            let method = data.zip16(cursor + 10)
            let compressed = data.zip32(cursor + 20)
            let size = data.zip32(cursor + 24)
            total += size
            guard total <= maxExpandedBytes else { throw PlatformAppearanceThemeError.fileTooLarge }
            guard (method == 0 || method == 8), flags & ~0x080e == 0 else { throw invalid }
            let nameStart = cursor + 46
            let nameEnd = nameStart + data.zip16(cursor + 28)
            let extraEnd = nameEnd + data.zip16(cursor + 30)
            let next = extraEnd + data.zip16(cursor + 32)
            guard next <= end else { throw invalid }
            let name = String(decoding: data[nameStart..<nameEnd], as: UTF8.self)
            let attributes = data.zip32(cursor + 38)
            let kind = attributes >> 28
            let isDirectory = kind == 4 || attributes & 0x10 != 0 || name.hasSuffix("/")
            guard kind == 0 || kind == 4 || kind == 8 else { throw unsafe }
            if isDirectory {
                guard (name == "assets/" || name == "assets"), size == 0 else { throw unsafe }
            } else if name != manifestPath {
                guard name.hasPrefix("assets/"),
                      PlatformAppearanceAssetCache.isValidID(String(name.dropFirst("assets/".count)))
                else { throw unsafe }
            }
            guard names.insert(name).inserted else { throw invalid }

            let local = data.zip32(cursor + 42)
            guard local + 30 <= directory, data.zip32(local) == 0x04034b50,
                  data.zip16(local + 6) == flags, data.zip16(local + 8) == method else { throw invalid }
            let localNameEnd = local + 30 + data.zip16(local + 26)
            let start = localNameEnd + data.zip16(local + 28)
            let payloadEnd = start + compressed
            guard payloadEnd <= directory else { throw invalid }
            guard data[(local + 30)..<localNameEnd] == data[nameStart..<nameEnd] else { throw unsafe }
            var sizes = local + 14
            if flags & 8 != 0 {
                // Streaming ZIP writers put CRC and sizes in a trailing data descriptor.
                guard payloadEnd + 12 <= directory else { throw invalid }
                sizes = payloadEnd + (data.zip32(payloadEnd) == 0x08074b50 ? 4 : 0)
                guard sizes + 12 <= directory else { throw invalid }
            }
            guard data[sizes..<(sizes + 12)] == data[(cursor + 16)..<(cursor + 28)] else { throw invalid }
            let record = local..<max(payloadEnd, sizes + 12)
            guard !records.contains(where: { $0.overlaps(record) }) else { throw invalid }
            records.append(record)
            if method == 0 {
                guard size == compressed else { throw invalid }
            } else {
                try checkDeflate(data[start..<payloadEnd], expected: size)
            }
            try data.ignoreZIPExtras(nameEnd..<extraEnd)
            try data.ignoreZIPExtras(localNameEnd..<start)
            cursor = next
        }
        guard cursor == end else { throw invalid }
    }

    /// A forged uncompressed size must not allow an unbounded allocation in ZipContainer.open.
    static func checkDeflate(_ input: Data, expected: Int) throws {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw PlatformAppearanceThemeError.invalidArchive }
        defer { inflateEnd(&stream) }
        var output = Data(count: expected + 1)
        let result = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(source.count)
                stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(destination.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END, stream.total_in == input.count, stream.total_out == expected else {
            throw PlatformAppearanceThemeError.invalidArchive
        }
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    // Called only inside fixed-length headers whose bounds have already been checked.
    func zip16(_ offset: Int) -> Int {
        withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
    }

    func zip32(_ offset: Int) -> Int {
        withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }

    // The theme format uses only ZIP32 fields. Treat optional timestamp, owner and other
    // metadata as one opaque field so it cannot change the offsets or sizes we checked.
    mutating func ignoreZIPExtras(_ range: Range<Int>) throws {
        guard !range.isEmpty else { return }
        guard range.count >= 4 else { throw PlatformAppearanceThemeError.invalidArchive }
        var header = Data()
        header.appendLE(UInt16.max)
        header.appendLE(UInt16(range.count - 4))
        replaceSubrange(range.prefix(4), with: header)
    }
}
