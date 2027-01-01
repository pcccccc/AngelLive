import Foundation

/// 只接受公历完整秒及明确的数字偏移。缺省为 UTC，绝不使用设备当前时区。
enum XMLTVDateParser {
    static func parse(_ value: String) -> Int64? {
        guard (14...20).contains(value.utf8.count) else { return nil }
        let bytes = Array(value.utf8)
        func decimal(_ i: Int, _ count: Int = 2) -> Int? {
            var result = 0
            for byte in bytes[i..<(i + count)] {
                guard byte >= 48, byte <= 57 else { return nil }
                result = result * 10 + Int(byte - 48)
            }
            return result
        }
        guard let year = decimal(0, 4), year > 0, let month = decimal(4), (1...12).contains(month),
              let day = decimal(6), day > 0, let hour = decimal(8), hour < 24,
              let minute = decimal(10), minute < 60, let second = decimal(12), second < 60 else { return nil }
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= lengths[month - 1] else { return nil }
        var offset = 0
        if bytes.count > 14 {
            let i = bytes[14] == 32 ? 15 : 14
            if bytes.count == i + 5, bytes[i] == 43 || bytes[i] == 45 {
                guard let h = decimal(i + 1), h < 24, let m = decimal(i + 3), m < 60 else { return nil }
                offset = (h * 60 + m) * (bytes[i] == 43 ? 1 : -1)
            } else if bytes.count != i + 1 || bytes[i] != 90 { return nil }
        }
        let previous = year - 1
        let elapsedYears = previous * 365 + previous / 4 - previous / 100 + previous / 400
        let days = elapsedYears - 719162 + lengths.prefix(month - 1).reduce(0, +) + day - 1
        return Int64(days * 86400 + hour * 3600 + (minute - offset) * 60 + second)
    }
}
