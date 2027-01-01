import Foundation

/// 模板仅随受保护的列表原文和内存线路保存，没有可执行状态。
public struct CatchupDescriptor: Sendable, Equatable, CustomStringConvertible {
    public enum Provenance: Sendable { case header, line }
    public enum SupportState: Sendable { case disabled, metadataOnly }
    public let modeRaw: String?
    public let days: Int?
    public let provenance: Provenance
    public let supportState: SupportState
    let templateRef: String?
    public var description: String { "CatchupDescriptor(\(supportState))" }

    static func parse(_ fields: [String: String], defaults: Self? = nil, header: Bool = false) -> Self? {
        guard fields["catchup"] != nil || fields["catchup-source"] != nil || fields["catchup-days"] != nil else {
            return defaults
        }
        let mode = fields["catchup"] ?? defaults?.modeRaw
        let disabled = ["", "0", "false", "none", "off", "disabled"].contains(mode?.lowercased() ?? "unknown")
        var days = defaults?.days
        if let raw = fields["catchup-days"] {
            // 能安全换算成秒，不把负数、浮点数或溢出解释为授权。
            days = raw.utf8.allSatisfy({ (48...57).contains($0) }) ? Int(raw) : nil
            if let count = days, count > Int.max / 86400 { days = nil }
        }
        let source = fields["catchup-source"] ?? defaults?.templateRef
        return Self(modeRaw: mode, days: days, provenance: header ? .header : .line,
                    supportState: disabled || days == 0 ? .disabled : .metadataOnly,
                    templateRef: disabled || source?.isEmpty == true ? nil : source)
    }
}
