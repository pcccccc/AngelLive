import Testing
@testable import AngelLiveCore

@Suite("PlatformCapability cache")
struct PlatformCapabilityCacheTests {

    @Test("invalidateCache can be called multiple times")
    func invalidateMultiple() {
        PlatformCapability.invalidateCache()
        PlatformCapability.invalidateCache()
        PlatformCapability.invalidateCache()
    }
}
