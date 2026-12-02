import Foundation

public struct LiveParsePluginState: Codable, Equatable, Sendable {
    public struct PluginRecord: Codable, Equatable, Sendable {
        public var pinnedVersion: String?
        public var lastGoodVersion: String?
        public var enabled: Bool
        public var sourceURL: String?
        public var approvedLoginRequired: Bool?
        public var approvedCredentialDomains: [String]?

        public init(
            pinnedVersion: String? = nil, lastGoodVersion: String? = nil, enabled: Bool = true,
            sourceURL: String? = nil, approvedLoginRequired: Bool? = nil, approvedCredentialDomains: [String]? = nil
        ) {
            self.pinnedVersion = pinnedVersion
            self.lastGoodVersion = lastGoodVersion
            self.enabled = enabled
            self.sourceURL = sourceURL
            self.approvedLoginRequired = approvedLoginRequired
            self.approvedCredentialDomains = approvedCredentialDomains
        }
    }

    public var plugins: [String: PluginRecord]

    public init(plugins: [String: PluginRecord] = [:]) {
        self.plugins = plugins
    }
}

