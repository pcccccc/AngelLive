import Foundation
import zlib

/// 顺序消费实际交付的字节，不依赖文件名、响应头或 gzip ISIZE。
final class GzipInputStream: InputStream {
    private static let chunk = 64 * 1024
    private let source: InputStream
    private let input = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
    private var start = 0
    private var count = 0
    private var stream = z_stream()
    private var initialized = false
    private var memberEnded = false
    private var detected = false
    private var state: Stream.Status = .notOpen
    private var failure: Error?
    private let limit: Int
    private let deadline: ContinuousClock.Instant
    private var guardXML: XMLTokenGuard?
    private(set) var expanded = 0
    private(set) var members = 0
    override var streamStatus: Stream.Status { state }
    override var streamError: Error? { failure }
    override var hasBytesAvailable: Bool { state == .open || state == .reading }

    init(source: InputStream, limit: Int = 768 * 1024 * 1024, xml: Bool = false,
         deadline: ContinuousClock.Instant = .now.advanced(by: .seconds(300))) {
        self.source = source
        self.limit = limit
        self.deadline = deadline
        guardXML = xml ? XMLTokenGuard() : nil
        super.init(data: Data())
    }

    deinit {
        if initialized { inflateEnd(&stream) }
        input.deallocate()
        source.close()
    }

    override func open() {
        guard state == .notOpen else { return }
        source.open()
        state = .open
    }

    override func close() {
        source.close()
        state = .closed
    }

    override func getBuffer(_ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
                            length len: UnsafeMutablePointer<Int>) -> Bool { false }

    private func refill() throws -> Bool {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw GuideIssue.limit }
        let read = source.read(input.advanced(by: count), maxLength: Self.chunk - count)
        if read < 0 { throw source.streamError ?? GuideIssue.compression }
        count += read
        return read > 0
    }

    private func detect() throws {
        while count < 2 { if try !refill() { break } }
        detected = true
        guard count >= 2, input[0] == 0x1f, input[1] == 0x8b else { return }
        guard inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw GuideIssue.compression }
        initialized = true
    }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        if failure != nil { return -1 }
        if state == .notOpen { open() }
        guard len > 0, state == .open else { return 0 }
        do {
            try Task.checkCancellation()
            if !detected { try detect() }
            let length = try produce(buffer, length: min(Self.chunk, len))
            guard length <= limit - expanded else { throw GuideIssue.limit }
            if length == 0 {
                state = .atEnd
            } else {
                try guardXML?.accept(buffer, length)
                expanded += length
            }
            return length
        } catch {
            failure = error
            state = .error
            return -1
        }
    }

    private func produce(_ buffer: UnsafeMutablePointer<UInt8>, length: Int) throws -> Int {
        while true {
            if start == count {
                count = 0
                start = 0
                if try !refill() {
                    if initialized && !memberEnded { throw GuideIssue.compression }
                    return 0
                }
            }
            if !initialized {
                let n = min(length, count - start)
                buffer.update(from: input.advanced(by: start), count: n)
                start += n
                return n
            }
            if memberEnded {
                guard inflateReset(&stream) == Z_OK else { throw GuideIssue.compression }
                memberEnded = false
            }
            stream.next_in = input.advanced(by: start)
            stream.avail_in = uInt(count - start)
            stream.next_out = buffer
            stream.avail_out = uInt(length)
            let code = inflate(&stream, Z_NO_FLUSH)
            let written = length - Int(stream.avail_out)
            let position = count - Int(stream.avail_in)
            stream.next_out = nil
            stream.next_in = nil
            if code == Z_STREAM_END {
                memberEnded = true
                members += 1
            } else if code != Z_OK || (position == start && written == 0) {
                throw GuideIssue.compression
            }
            start = position
            if written > 0 { return written }
        }
    }

    /// XMLParser 可能在根节点结束时返回。必须确认读到了真正的 EOF 和最后一段校验尾。
    func verifyEnd() throws {
        if let failure { throw failure }
        guard state == .atEnd || state == .closed, !initialized || memberEnded,
              start == count else { throw GuideIssue.compression }
    }
}

/// 在交给 XMLParser 之前约束令牌，避免超大属性、实体和内部子集进入解析器。
/// 不接受含 NUL 的多字节编码，以免字节检查与解析器对声明的解释不同。
private struct XMLTokenGuard {
    private var inTag = false
    private var quote: UInt8 = 0
    private var prefix = [UInt8]()
    private var length = 0
    private var prologue = 0
    private var sawRoot = false
    private var declaration = false

    mutating func accept(_ bytes: UnsafePointer<UInt8>, _ count: Int) throws {
        guard memchr(bytes, 0, count) == nil else { throw GuideIssue.malformedXML }
        var i = 0
        while i < count {
            if !inTag {
                let current = bytes.advanced(by: i)
                let next = memchr(current, 60, count - i)?.assumingMemoryBound(to: UInt8.self)
                let span = next.map { current.distance(to: $0) } ?? count - i
                length += span
                if !sawRoot { prologue += span }
                guard length <= 64 * 1024 else { throw GuideIssue.limit }
                i += span
                if i == count { break }
                length = 0
                inTag = true
                prefix.removeAll(keepingCapacity: true)
                declaration = false
            }
            let byte = bytes[i]
            i += 1
            length += 1
            if !sawRoot { prologue += 1 }
            guard length <= 64 * 1024, prologue <= 64 * 1024 else { throw GuideIssue.limit }
            if prefix.count < 10 {
                prefix.append(byte)
                if prefix.count == 3, prefix == [60, 116, 118] { sawRoot = true }
                if prefix.count == 8, prefix == Array("<!ENTITY".utf8) { throw GuideIssue.malformedXML }
                if prefix.count == 9, prefix == Array("<!DOCTYPE".utf8) { declaration = true }
            }
            if quote != 0 {
                if byte == quote { quote = 0 }
            } else if byte == 39 || byte == 34 {
                quote = byte
            } else if declaration && byte == 91 {
                throw GuideIssue.malformedXML
            } else if byte == 62 {
                inTag = false
                length = 0
            }
        }
    }
}
