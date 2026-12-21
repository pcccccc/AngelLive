import Foundation
import SwiftUI
import Testing
@testable import AngelLiveCore

@MainActor
struct PlatformAppearanceCardTests {
    @Test("Only a focused TV card builds its focus overlay")
    func focusOverlayLifetime() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root.appending(path: "plugins"))
        let library = PlatformAppearanceLibrary(
            store: PlatformAppearanceStore(directory: root),
            artwork: PlatformAppearanceArtworkLoader(storage: storage),
            assets: PlatformAppearanceAssetCache(directory: root.appending(path: "assets"))
        )
        await library.store.ready()
        var snapshot = PlatformAppearanceSnapshot()
        snapshot.globalBackground = .systemSurface
        for idiom in [PlatformDeviceIdiom.tv, .phone] {
            for focused in [false, true] {
                var built = false
                func overlay() -> Color {
                    built = true
                    return .white
                }
                let card = PlatformAppearanceCard(
                    pluginID: "fixture.plugin", title: "Fixture", liveType: "fixture.plugin",
                    appearance: .init(pluginId: "fixture.plugin"), snapshot: snapshot, idiom: idiom,
                    defaultBackground: Image(systemName: "photo"), isFocused: focused
                ) { _ in overlay() }
                .frame(width: 320, height: 180)
                .environment(\.platformAppearanceLibrary, library)
                let image = try #require(ImageRenderer(content: card).cgImage)
                #expect(image.width == 320 && image.height == 180)
                #expect(built == (idiom == .tv && focused))
            }
        }
    }
}
