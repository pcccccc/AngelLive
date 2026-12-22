import Testing
import AngelLiveDependencies

@MainActor
struct KFImageVisibleContentPolicyTests {
    @Test("Both Kingfisher views retain their concrete type and decode asynchronously")
    func visibleContent() {
        let image: KFImage = KFImage(nil).visibleContentLoadingPolicy()
        let animated: KFAnimatedImage = KFAnimatedImage(nil).visibleContentLoadingPolicy()
        #expect(!image.options.loadDiskFileSynchronously)
        #expect(image.options.backgroundDecode)
        #expect(!animated.options.loadDiskFileSynchronously)
        #expect(animated.options.backgroundDecode)
    }
}
