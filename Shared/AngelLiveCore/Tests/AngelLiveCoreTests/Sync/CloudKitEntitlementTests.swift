#if os(macOS)
import CloudKit
import Security
import Testing
@testable import AngelLiveCore

struct CloudKitEntitlementTests {
    private static var hasCloudKitService: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let services = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-services" as CFString,
            nil
        ) as? [String]
        return services?.contains("CloudKit") == true
    }

    @Test("Favorites stay local without CloudKit", .enabled(if: !hasCloudKitService))
    func favoriteCloudStateIsUnavailable() async {
        #expect(await FavoriteService.getCloudState() == "CloudKit 服务不可用")
        #expect(throws: CKError(.missingEntitlement)) {
            try LivePersistentSyncRetryExecutor.cloudContainer()
        }
    }

    @Test("Container creation requires the requested identifier")
    func cloudContainerReportsMissingEntitlement() {
        #expect(throws: CKError(.missingEntitlement)) {
            try LivePersistentSyncRetryExecutor.cloudContainer(identifier: "iCloud.example.invalid")
        }
    }
}
#endif
