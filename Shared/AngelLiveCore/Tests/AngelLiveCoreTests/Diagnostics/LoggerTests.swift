import Testing
@testable import AngelLiveCore

@Suite("Logger")
struct LoggerTests {

    @Test("LogLevel ordering")
    func levelOrdering() {
        #expect(LogLevel.debug < LogLevel.info)
        #expect(LogLevel.info < LogLevel.warning)
        #expect(LogLevel.warning < LogLevel.error)
    }
}
