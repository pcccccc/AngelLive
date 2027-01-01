import Foundation
import Testing
import zlib
@testable import AngelLiveCore

final class ReaderSink: XMLTVConsumer {
    var slots: [ProgrammeSlot] = []
    var ids = Set<String>()
    func declare(_ channel: XMLTVChannel) { ids.insert(channel.id) }
    func beginProgrammes() {}
    func identify(_ id: String) -> Int64? { id == "a" ? 1 : nil }
    func boundary(channel: Int64, start: Int64) {}
    func append(channel: Int64, slot: ProgrammeSlot) { slots.append(slot) }
}

enum GuideFixture {
    static func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func gzip(_ data: Data, level: Int32 = 1) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, level, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw GuideIssue.compression }
        defer { deflateEnd(&stream) }
        let capacity = Int(deflateBound(&stream, uLong(data.count)))
        var result = Data(count: capacity)
        let status = data.withUnsafeBytes { input in
            result.withUnsafeMutableBytes { output in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                stream.next_out = output.bindMemory(to: UInt8.self).baseAddress
                stream.avail_in = uInt(data.count)
                stream.avail_out = uInt(capacity)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { throw GuideIssue.compression }
        result.count = Int(stream.total_out)
        return result
    }
}

struct XMLTVReaderTests {
    let block = """
    <programme channel="a" start="19700101000000 Z"><title>Fallback</title><title lang="en">First<![CDATA[ part]]> &amp; last</title></programme>
    <programme channel="b" start="bad"><title>Skip</title></programme>
    <programme channel="a" start="19710101000000"><title>Later</title></programme>
    """

    private func parse(_ data: Data, sink: ReaderSink = ReaderSink()) throws -> XMLTVStatistics {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("fixture")
        try data.write(to: file)
        return try XMLTVReader(window: .init(lower: -10, upper: 1000), consumer: sink, language: "en").read(file)
    }

    @Test func plainAndMultiMember() throws {
        let header = Data("<!DOCTYPE tv SYSTEM 'https://guide.example.invalid/fixture.dtd'><tv>".utf8)
        let body = Data((block + "</tv>").utf8)
        for data in [header + body, try GuideFixture.gzip(header) + GuideFixture.gzip(body)] {
            let sink = ReaderSink()
            let stats = try parse(data, sink: sink)
            #expect(stats.matches == 2 && stats.programmes == 3 && stats.builders == 1)
            #expect(stats.retained == 1 && stats.outside == 1)
            #expect(sink.slots.first?.title == "First part & last")
            #expect(stats.expanded == header.count + body.count)
        }
    }

    @Test func truncatedCorruptTrailingAndInflationLimit() throws {
        let bytes = try GuideFixture.gzip(Data(("<tv>" + block + "</tv>").utf8))
        var corrupt = bytes
        corrupt[corrupt.count - 6] ^= 1
        for data in [Data(bytes.dropLast()), corrupt, bytes + Data("trailing".utf8)] {
            #expect(throws: GuideIssue.compression) { try parse(data) }
        }
        let stream = GzipInputStream(source: InputStream(data: bytes), limit: 12)
        var buffer = [UInt8](repeating: 0, count: 128)
        stream.open()
        defer { stream.close() }
        #expect(stream.read(&buffer, maxLength: 128) == -1)
        #expect(stream.streamError as? GuideIssue == .limit)
    }

    @Test func rejectsUntrustedXML() {
        for text in [
            "<!DOCTYPE tv [<!ENTITY x SYSTEM 'file:///fixture'>]><tv>&x;</tv>",
            "<!DOCTYPE tv [<!ENTITY x 'test'>]><tv>&x;</tv>",
            "<invalid/>", "<tv>", "<tv><channel id='" + String(repeating: "x", count: 70000) + "'/></tv>",
            "<tv>" + String(repeating: "<b>", count: 33) + String(repeating: "</b>", count: 33) + "</tv>"
        ] {
            #expect(throws: GuideIssue.self) { try parse(Data(text.utf8)) }
        }
    }

    @Test func strictTimesAndDST() throws {
        #expect(XMLTVDateParser.parse("19700101000000") == 0)
        #expect(XMLTVDateParser.parse("19700101080000 +0800") == 0)
        #expect(XMLTVDateParser.parse("19691231190000-0500") == 0)
        #expect(XMLTVDateParser.parse("20000229000000Z") != nil)
        for value in ["20230229000000", "19000229000000", "20200101240000", "20200000000000",
                      "20200101000000 ", "20200101000000 XYZ", "20200101000000 +2460", "202001010000"] {
            #expect(XMLTVDateParser.parse(value) == nil)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        for (raw, length) in [("20260308120000", 23), ("20261101120000", 25)] {
            let date = Date(timeIntervalSince1970: Double(try #require(XMLTVDateParser.parse(raw))))
            #expect(GuideWindow.day(containing: date, calendar: calendar)?.duration == Double(length * 3600))
        }
    }
}
