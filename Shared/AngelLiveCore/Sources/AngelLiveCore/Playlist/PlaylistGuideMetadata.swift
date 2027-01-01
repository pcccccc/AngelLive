import CryptoKit
import Foundation

/// 仅把标签和选择标识给预检表单。地址不进入房间、收藏或诊断。
public struct PlaylistGuideCandidate: Equatable, Sendable, CustomStringConvertible {
    public let host: String?
    public let reference: String
    let address: String
    public var description: String { host ?? "无效地址" }

    /// 只显示不带验证信息的文件名。无常见节目单后缀时不暴露路径片段。
    public var displayName: String {
        guard let host, let url = Self.normalized(address) else { return description }
        let file = url.lastPathComponent
        let suffix = [".xml", ".gz", ".xmltv"].contains { file.lowercased().hasSuffix($0) }
        return suffix && file.count <= 64 ? host + "/…/" + file : host + "/…"
    }

    init(_ address: String) {
        self.address = address
        let url = Self.normalized(address)
        host = url?.host
        reference = Self.digest(url?.absoluteString ?? address)
    }

    static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    static func normalized(_ address: String) -> URL? {
        guard address.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil,
              var parts = URLComponents(string: address, encodingInvalidCharacters: false),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        parts.scheme = scheme
        parts.host = host
        parts.fragment = nil
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        return parts.url
    }
}

public struct PlaylistLineMetadata: Equatable, Sendable {
    public let tvgID: String?
    public let tvgName: String?
    public let channelNumber: String?
    public let logo: String?
    public let catchup: CatchupDescriptor?
    public let headerScopes: Set<HeaderScope>
    public enum HeaderScope: Sendable { case stream, manifest, common }

    init(_ attributes: [String: String], defaults: CatchupDescriptor?, scopes: Set<HeaderScope>) {
        func value(_ key: String) -> String? {
            guard let text = attributes[key], !text.isEmpty else { return nil }
            return text
        }
        tvgID = value("tvg-id")
        tvgName = value("tvg-name")
        channelNumber = value("tvg-chno")
        logo = value("tvg-logo")
        headerScopes = scopes
        catchup = CatchupDescriptor.parse(attributes, defaults: defaults)
    }
}

public struct PlaylistGuideMetadata: Sendable, Equatable {
    public private(set) var ids: Set<String> = []
    public private(set) var names: Set<String> = []
    public private(set) var numbers: Set<String> = []
    public var hasConflictingIDs: Bool { ids.count > 1 }
    public var tvgID: String? { ids.count == 1 ? ids.first : nil }
    public var tvgName: String? { names.count == 1 ? names.first : nil }
    public var channelNumber: String? { numbers.count == 1 ? numbers.first : nil }

    mutating func include(_ line: PlaylistLineMetadata) {
        if let id = line.tvgID { ids.insert(id) }
        if let name = line.tvgName { names.insert(name) }
        if let number = line.channelNumber { numbers.insert(number) }
    }
}
