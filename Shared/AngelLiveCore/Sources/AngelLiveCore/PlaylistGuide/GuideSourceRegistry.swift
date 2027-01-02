import Foundation
import CryptoKit

/// 每安装密钥仅存本机钥匙串。地址指纹用于同步偏好，设备索引使用带密钥的隔离键。
struct GuidePrivacy: Sendable {
    private let secret: SymmetricKey
    let scope: String

    init(secret: SymmetricKey, owner: String) {
        self.secret = secret
        scope = Data(HMAC<SHA256>.authenticationCode(for: Data(owner.utf8), using: secret)).base64EncodedString()
    }

    static func device(owner: String, account: String = "guide-index-key") throws -> Self {
        let storage = PlaylistInstanceKeychain(account: account)
        if let saved = try storage.load() {
            guard saved.count == 32 else { throw GuideSettingsError.unavailable }
            return Self(secret: SymmetricKey(data: saved), owner: owner)
        }
        let key = SymmetricKey(size: .bits256)
        try storage.save(key.withUnsafeBytes { Data($0) })
        return Self(secret: key, owner: owner)
    }

    func key(_ parts: [String]) -> String {
        var mac = HMAC<SHA256>(key: secret)
        for part in [scope] + parts {
            mac.update(data: Data("\(part.utf8.count):".utf8))
            mac.update(data: Data(part.utf8))
        }
        return Data(mac.finalize()).base64EncodedString()
    }

    func seal(_ value: String, context: String) throws -> String {
        let box = try AES.GCM.seal(Data(value.utf8), using: secret, authenticating: Data((scope + context).utf8))
        guard let bytes = box.combined else { throw GuideIssue.database }
        return bytes.base64EncodedString()
    }

    func open(_ text: String, context: String) throws -> String {
        guard let data = Data(base64Encoded: text) else { throw GuideIssue.database }
        let bytes = try AES.GCM.open(.init(combined: data), using: secret, authenticating: Data((scope + context).utf8))
        return String(decoding: bytes, as: UTF8.self)
    }
}

struct GuideSource: Sendable {
    struct Member: Sendable {
        let catalog: PlaylistCatalogSnapshot
        let priority: Int
        let frequency: GuideFrequency
        let revision: String
        let fingerprints: [String: String]
        var overrides: [String: ChannelBindingOverrideStore.Entry] = [:]

        var bindingStamp: String {
            guard !overrides.isEmpty else { return revision }
            return revision + overrides.keys.sorted().compactMap { overrides[$0]?.revision.uuidString }.joined()
        }
    }

    let key: String
    let url: URL
    let privacy: GuidePrivacy
    var members: [UUID: Member] = [:]

    var interval: TimeInterval? { members.values.compactMap { $0.frequency.seconds }.min() }

    var identity: [UUID: String] { members.mapValues(\.bindingStamp) }

    static func fingerprint(_ channel: PlaylistCatalogSnapshot.Channel) -> String {
        let guide = channel.metadata
        return PlaylistGuideCandidate.digest(
            [channel.roomID, channel.group, channel.name, guide.tvgID ?? "", guide.tvgName ?? "",
             String(guide.names.count), String(guide.hasConflictingIDs), String(channel.identityCollision)]
                .map { "\($0.utf8.count):\($0)" }.joined()
        )
    }
}

struct GuideSourceRegistry: Sendable {
    let privacy: GuidePrivacy
    private(set) var sources: [String: GuideSource] = [:]

    mutating func include(_ catalog: PlaylistCatalogSnapshot, settings: GuideSettings) {
        guard settings.enabled, settings.instanceID == catalog.instanceID,
              settings.sourceRevision == catalog.sourceRevision else { return }
        let manual = settings.manual.filter(\.enabled).map { PlaylistGuideCandidate($0.address) }
        let automatic = catalog.candidates.filter { settings.automatic[$0.reference] == true }
        var selected: [String: PlaylistGuideCandidate] = [:]
        var fallback: [String] = []
        for item in manual + automatic where item.host != nil && selected[item.reference] == nil {
            selected[item.reference] = item
            fallback.append(item.reference)
        }
        var revision = SHA256()
        var fingerprints: [String: String] = [:]
        for channel in catalog.channels {
            let fingerprint = GuideSource.fingerprint(channel)
            revision.update(data: Data(fingerprint.utf8))
            fingerprints[channel.roomID] = fingerprint
        }
        let stamp = privacy.key([catalog.sourceRevision, Data(revision.finalize()).base64EncodedString()])
        // 来源键同时区分解析语言和请求身份。
        let language = Locale.preferredLanguages.first ?? ""
        for (rank, ref) in (settings.order + fallback).enumerated() {
            guard let item = selected.removeValue(forKey: ref),
                  let url = PlaylistGuideCandidate.normalized(item.address) else { continue }
            let key = privacy.key(["xmltv-v1-utc", url.absoluteString, "anonymous", language])
            let initial = GuideSource(key: key, url: url, privacy: privacy)
            sources[key, default: initial]
                .members[catalog.instanceID] = GuideSource.Member(
                    catalog: catalog, priority: rank, frequency: settings.sourceFrequencies[ref] ?? settings.frequency,
                    revision: stamp, fingerprints: fingerprints
                )
        }
    }
}
