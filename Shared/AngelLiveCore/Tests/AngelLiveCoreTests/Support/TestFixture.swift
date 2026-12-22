import Foundation
@testable import AngelLiveCore

enum TestFixture {
    static func pluginManifest(
        id: String = "fixture.plugin",
        preloadScripts: [String]? = nil
    ) -> LiveParsePluginManifest {
        LiveParsePluginManifest(
            pluginId: id, version: "1.0.0", apiVersion: 1,
            displayName: "Fixture", liveTypes: ["fixture.plugin"],
            entry: "index.js", preloadScripts: preloadScripts
        )
    }

    static func room(_ id: String, liveType: LiveType = "fixture.plugin", userName: String = "fixture") -> LiveModel {
        LiveModel(
            userName: userName, roomTitle: id, roomCover: "", userHeadImg: "",
            liveType: liveType, liveState: nil, userId: id, roomId: id, liveWatchedCount: nil
        )
    }

    static func bookmark(_ key: String, addedAt: TimeInterval) -> StreamBookmark {
        StreamBookmark(
            id: "source-\(key)", title: key.uppercased(), url: "https://\(key).example.invalid",
            addedAt: Date(timeIntervalSince1970: addedAt)
        )
    }
}
