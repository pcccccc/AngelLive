import Foundation
import Testing
@testable import AngelLiveCore

@Suite("LAN favorite import")
struct LANFavoriteImportHardeningTests {
    private static let available = LiveType(rawValue: "source-a")!
    private static let unavailable = LiveType(rawValue: "source-b")!

    private static func room(_ id: String, type: LiveType, userID: String = "") -> LiveModel {
        LiveModel(userName: id, roomTitle: "", roomCover: "", userHeadImg: "", liveType: type,
                  liveState: nil, userId: userID, roomId: id, liveWatchedCount: nil)
    }

    @Test("Partial platform replacement preserves unavailable favorites and existing targets")
    func replacementPreservesUnavailableAndExisting() {
        let existing = Self.room("room-1", type: Self.available, userID: "user-1")
        let unavailable = Self.room("room-2", type: Self.unavailable)
        let stale = Self.room("room-3", type: Self.available)
        let incoming = Self.room("room-1", type: Self.available, userID: "user-1")
        let changes = FavoriteSyncImportChanges(current: [existing, unavailable, stale], incoming: [incoming],
                                                availableLiveTypes: [Self.available], overlay: true)
        #expect(changes.additions.isEmpty)
        #expect(changes.removals.map(\.roomId) == ["room-3"])
    }

    @Test("Known entries preserve user identity and unknown entries are counted")
    func resolvePreservesUserID() throws {
        let data = Data(#"[{"siteId":"source-a","userName":"Fixture","face":"","roomId":"room-1","userId":"user-1"},{"siteId":"source-b","roomId":"room-2"}]"#.utf8)
        let resolved = try LANRoomImport.decode(data).resolve { $0 == "source-a" ? Self.available : nil }
        #expect(resolved.totalCount == 2)
        #expect(resolved.skippedCount == 1)
        #expect(resolved.resolvedRooms.first?.userId == "user-1")
        #expect(resolved.canApply(overlay: true))
    }

    @Test("Unrecognized nonempty list cannot overwrite, but empty list can")
    func emptyAndUnrecognizedDiffer() throws {
        let unknown = try LANRoomImport.decode(Data(#"[{"siteId":"source-b","roomId":"room-1"}]"#.utf8))
            .resolve { _ in nil }
        #expect(!unknown.canApply(overlay: true))
        let empty = try LANRoomImport.decode(Data("[]".utf8)).resolve { _ in nil }
        #expect(empty.canApply(overlay: true))
        let availableRoom = Self.room("room-1", type: Self.available)
        let unavailableRoom = Self.room("room-2", type: Self.unavailable)
        let changes = FavoriteSyncImportChanges(current: [availableRoom, unavailableRoom], incoming: empty.resolvedRooms,
                                                availableLiveTypes: [Self.available], overlay: true)
        #expect(changes.removals.map(\.roomId) == ["room-1"])
    }

    @Test("Invalid payloads and invalid identities are rejected")
    func invalidPayloadsAreRejected() {
        for json in ["{}", "not-json", #"[{"siteId":"","roomId":"room-1"}]"#,
                     #"[{"siteId":"source-a","roomId":"0"}]"#,
                     #"[{"siteId":"source-a","roomId":123}]"#] {
            #expect(throws: (any Error).self) { try LANRoomImport.decode(Data(json.utf8)) }
        }
    }

    @Test("Metadata aliases resolve and older peers retain existing user identity")
    func aliasesAndLegacyIdentity() throws {
        let data = Data(#"[{"siteId":" source-a ","roomId":"room-1","userName":"Fixture","title":"Title","cover":"cover","userHeadImg":"head"}]"#.utf8)
        let resolved = try LANRoomImport.decode(data).resolve { $0 == "source-a" ? Self.available : nil }
        let incoming = try #require(resolved.resolvedRooms.first)
        #expect(incoming.roomTitle == "Title")
        #expect(incoming.roomCover == "cover")
        #expect(incoming.userHeadImg == "head")
        #expect(incoming.userId.isEmpty)
        let existing = Self.room("room-1", type: Self.available, userID: "user-1")
        let changes = FavoriteSyncImportChanges(current: [existing], incoming: [incoming],
                                                availableLiveTypes: [Self.available], overlay: true)
        #expect(changes.additions.isEmpty)
        #expect(changes.removals.isEmpty)
    }
}
