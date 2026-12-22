import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Bounded Bonjour payload")
struct BonjourPayloadBufferTests {
    @Test("Fragments are returned only at FIN")
    func fragmentsWaitForCompletion() throws {
        var buffer = BonjourPayloadBuffer()
        let first = Data(repeating: 0x61, count: 65_536)
        let second = Data(repeating: 0x62, count: 4_096)
        #expect(try buffer.append(first, isComplete: false) == nil)
        #expect(try buffer.append(second, isComplete: false) == nil)
        #expect(try buffer.append(nil, isComplete: true) == first + second)
    }

    @Test("The size limit is inclusive")
    func exactLimitIsAccepted() throws {
        var buffer = BonjourPayloadBuffer()
        let data = Data(repeating: 0x61, count: BonjourPayloadBuffer.maximumSize)
        #expect(try buffer.append(data, isComplete: true) == data)
    }

    @Test("A later fragment exceeding the limit fails")
    func exceedingLimitFails() throws {
        var buffer = BonjourPayloadBuffer()
        #expect(try buffer.append(Data(repeating: 0x61, count: BonjourPayloadBuffer.maximumSize), isComplete: false) == nil)
        #expect(throws: (any Error).self) {
            try buffer.append(Data([0x62]), isComplete: true)
        }
    }
}
