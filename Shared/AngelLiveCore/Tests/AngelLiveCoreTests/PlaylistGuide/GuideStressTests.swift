import Darwin
import Foundation
import Testing
@testable import AngelLiveCore

/// 运行期分块生成，测试本身也不构造完整 XML 或 gzip。仅采集本进程和本次测试的目录。
struct GuideStressTests {
    private static func memory() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }

    private static func generate(_ file: URL, megabytes: Int, compression: Int32?, hours: Int) throws -> (Int, Int) {
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var expanded = 0
        var transferred = 0
        func write(_ data: Data, count: Int = 1) throws {
            let payload = try compression.map { try GuideFixture.gzip(data, level: $0) } ?? data
            for _ in 0..<count { try handle.write(contentsOf: payload) }
            expanded += data.count * count
            transferred += payload.count * count
        }
        try write(Data("<tv>".utf8))
        for channel in 0..<40 {
            try write(Data("<channel id='id-\(channel)'><display-name>Channel \(channel)</display-name></channel>".utf8))
        }
        for channel in 0..<40 {
            var text = ""
            for hour in 0..<hours {
                let start = String(format: "19700102%02d0000", hour)
                let stop = String(format: "19700102%02d3000", hour)
                text += "<programme channel='id-\(channel)' start='\(start)' stop='\(stop)'><title>Slot \(hour)</title></programme>"
            }
            try write(Data(text.utf8))
        }
        let miss = "<programme channel='excluded' start='19700102000000'><title>Other</title><desc>" +
            String(repeating: "x", count: 888) + "</desc></programme>\n"
        let block = Data(String(repeating: miss, count: 128).utf8)
        try write(block, count: ((megabytes << 20) - expanded + block.count - 1) / block.count)
        try write(Data("</tv>".utf8))
        return (expanded, transferred)
    }

    @Test func streamingAndHotBatch() async throws {
        let fixture = GuideHarness()
        let source = try fixture.source((0..<40).map { "tvg-id=id-\($0)" })
        let keys = (0..<40).map { fixture.key(source, $0) }
        for size in [20, 80, 150] {
            for compression: Int32? in [nil, 1, 0] {
                let compressed = compression.map { $0 == 0 ? "stored" : "deflate" } ?? "plain"
                let dir = try GuideFixture.directory()
                defer { try? FileManager.default.removeItem(at: dir) }
                let file = dir.appendingPathComponent("large.xml")
                let hours = size == 20 ? 0 : size == 80 ? 8 : 24
                let (expanded, transferred) = try Self.generate(file, megabytes: size, compression: compression, hours: hours)
                let writer = GuideIndexWriter(directory: dir)
                let reader = GuideReader(directory: dir)
                let baseline = Self.memory()
                let sampler = Task.detached(priority: .utility) {
                    var peak = baseline
                    var wal = 0
                    let url = dir.appendingPathComponent("guide.sqlite-wal")
                    repeat {
                        peak = max(peak, Self.memory())
                        wal = max(wal, (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                        do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
                    } while !Task.isCancelled
                    return (peak, wal)
                }
                defer { sampler.cancel() }
                let start = ContinuousClock.now
                let (_, stats) = try await writer.publish(file, source: source,
                    retained: GuideWindow.required(at: fixture.date), validators: .init(),
                    date: fixture.date, deadline: .now.advanced(by: .seconds(300)))
                let elapsed = start.duration(to: .now)
                sampler.cancel()
                let (peak, wal) = await sampler.value
                #expect(stats.expanded == expanded)
                #expect(stats.programmes > size * 1000)
                #expect(stats.builders == hours * 40)
                #expect(stats.matches == stats.builders && stats.retained == stats.builders)
                #expect(peak >= baseline && baseline > 0)
                print("GUIDE_STRESS mb=\(size) gzip=\(compressed) bytes=\(expanded) input=\(transferred) programmes=\(stats.programmes) builders=\(stats.builders) rssBase=\(baseline) rssPeak=\(peak) rssDelta=\(peak - baseline) wal=\(wal) seconds=\(elapsed)")
                if size == 150 {
                    var times: [Double] = []
                    for i in 0..<105 {
                        let now = ContinuousClock.now
                        let batch = try await reader.nowNext(keys, date: fixture.date, sources: [source], failed: [])
                        let duration = now.duration(to: .now).components
                        if i >= 5 {
                            times.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
                        }
                        #expect(batch.count == 40)
                        #expect(batch.values.allSatisfy { $0.current?.title == "Slot 0" && $0.next?.title == "Slot 1" })
                    }
                    times.sort()
                    print("GUIDE_BATCH gzip=\(compressed) n=\(times.count) keys=40 p50Ms=\(times[49]) p95Ms=\(times[94]) maxMs=\(times[99])")
                    #expect(times[94] <= 50)
                }
                await writer.close()
                await reader.close()
            }
        }
    }
}
