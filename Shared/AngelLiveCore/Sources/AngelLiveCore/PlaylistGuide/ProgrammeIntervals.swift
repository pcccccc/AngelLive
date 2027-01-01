import Foundation

struct ProgrammeSlot: Sendable {
    let start: Int64
    let stop: Int64?
    let title: String
    let subtitle: String?
    let brief: String?
    let icon: String?
    let languageRank: Int
    let part: Int?

    /// 有效结束、语言偏好、信息完整度依次决胜。同分保持输入顺序。
    var precedence: Int {
        (stop == nil ? 0 : 100) + (3 - languageRank) * 10 + [subtitle, brief, icon].compactMap { $0 }.count
    }
}

enum ProgrammeIntervals {
    static let inferenceLimit: Int64 = 6 * 3600

    static func end(start: Int64, stop: Int64?, next: Int64?) -> (Int64?, ProgrammeEnd) {
        if let stop {
            if let next, next < stop { return (next, .clipped) }
            return (stop, .explicit)
        }
        if let next, next > start, next - start <= inferenceLimit { return (next, .inferred) }
        return (nil, .unknown)
    }
}
