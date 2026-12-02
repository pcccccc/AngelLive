//
//  FavoriteService.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/10/19.
//

import Foundation
import CloudKit

private enum CloudFavoriteFields {
    static let roomId = "room_id"
    static let userId = "user_id"
    static let userName = "user_name"
    static let roomTitle = "room_title"
    static let roomCover = "room_cover"
    static let userHeadImage = "user_head_img"
    static let liveType = "live_type"
    static let containerIdentifier = "iCloud.icloud.dev.igod.simplelive"
}

public final class FavoriteService: NSObject {
    
    public static func saveRecord(liveModel: LiveModel) async throws {
        let rec = CKRecord(recordType: "favorite_streamers")
        rec.setValue(liveModel.roomId, forKey: CloudFavoriteFields.roomId)
        rec.setValue(liveModel.userId, forKey: CloudFavoriteFields.userId)
        rec.setValue(liveModel.userName, forKey: CloudFavoriteFields.userName)
        rec.setValue(liveModel.roomTitle, forKey: CloudFavoriteFields.roomTitle)
        rec.setValue(liveModel.roomCover, forKey: CloudFavoriteFields.roomCover)
        rec.setValue(liveModel.userHeadImg, forKey: CloudFavoriteFields.userHeadImage)
        rec.setValue(liveModel.liveType.rawValue, forKey: CloudFavoriteFields.liveType)
        _ = try await CKContainer(identifier: CloudFavoriteFields.containerIdentifier).privateCloudDatabase.save(rec)
    }
    
    public static func searchRecord(roomId: String) async throws -> [LiveModel] {
        let container = CKContainer(identifier: CloudFavoriteFields.containerIdentifier)
        let database = container.privateCloudDatabase
        let predicate = NSPredicate(format: " \(CloudFavoriteFields.roomId) = '\(roomId)' ")
        let query = CKQuery(recordType: "favorite_streamers", predicate: predicate)
        // 使用新的 API
        let recordArray = try await database.records(matching: query)
        var temp: Array<LiveModel> = []
        for record in recordArray.matchResults.compactMap({ try? $0.1.get() }) {
            guard let liveType = LiveType(rawValue: record.value(forKey: CloudFavoriteFields.liveType) as? String ?? "") else {
                continue
            }
            temp.append(LiveModel(userName: record.value(forKey: CloudFavoriteFields.userName) as? String ?? "",
                                  roomTitle: record.value(forKey: CloudFavoriteFields.roomTitle) as? String ?? "",
                                  roomCover: record.value(forKey: CloudFavoriteFields.roomCover) as? String ?? "",
                                  userHeadImg: record.value(forKey: CloudFavoriteFields.userHeadImage) as? String ?? "",
                                  liveType: liveType,
                                  liveState: nil,
                                  userId: record.value(forKey: CloudFavoriteFields.userId) as? String ?? "",
                                  roomId: record.value(forKey: CloudFavoriteFields.roomId) as? String ?? "",
                                  liveWatchedCount: nil))
        }
        return temp
    }
    
    public static func searchRecord() async throws -> [LiveModel] {
        try await searchRecord(in: CKRecordZone.default().zoneID)
    }

    static func searchRecord(in zone: CKRecordZone.ID) async throws -> [LiveModel] {
        let container = CKContainer(identifier: CloudFavoriteFields.containerIdentifier)
        let database = container.privateCloudDatabase
        let query = CKQuery(recordType: "favorite_streamers", predicate: NSPredicate(value: true))
        var page = try await database.records(matching: query, inZoneWith: zone)
        var temp: Array<LiveModel> = []
        var seenKeys: Set<String> = []
        while true {
            for (_, result) in page.matchResults {
                let record: CKRecord
                do {
                    record = try result.get()
                } catch let error as CKError where error.code == .unknownItem {
                    continue
                }
                guard let type = LiveType(rawValue: record[CloudFavoriteFields.liveType] as? String ?? "") else { continue }
                let model = LiveModel(
                    userName: record[CloudFavoriteFields.userName] as? String ?? "",
                    roomTitle: record[CloudFavoriteFields.roomTitle] as? String ?? "",
                    roomCover: record[CloudFavoriteFields.roomCover] as? String ?? "",
                    userHeadImg: record[CloudFavoriteFields.userHeadImage] as? String ?? "",
                    liveType: type, liveState: nil,
                    userId: record[CloudFavoriteFields.userId] as? String ?? "",
                    roomId: record[CloudFavoriteFields.roomId] as? String ?? "",
                    liveWatchedCount: nil
                )
                if seenKeys.insert(AppFavoriteModel.favoriteUniqueKey(for: model)).inserted {
                    temp.append(model)
                }
            }
            guard let cursor = page.queryCursor else { break }
            page = try await database.records(continuingMatchFrom: cursor)
        }
        return temp
    }
    
    public static func deleteRecord(liveModel: LiveModel) async throws {
        try await deleteLegacyRecords(identity: LegacyFavoriteIdentity(room: liveModel)) { true }
    }

    /// 删除旧默认 Zone 中与 typed identity 精确匹配的全部记录。
    /// 分页和逐条错误都必须完整处理；调用方可在每页和每条删除前撤销旧 revision。
    public static func deleteLegacyRecords(
        identity: LegacyFavoriteIdentity,
        shouldContinue: @escaping @Sendable () async -> Bool
    ) async throws {
        guard !identity.namespace.isEmpty, !identity.value.isEmpty else { return }
        let database = CKContainer(identifier: CloudFavoriteFields.containerIdentifier).privateCloudDatabase
        let identityField = identity.field == .userID ? CloudFavoriteFields.userId : CloudFavoriteFields.roomId
        let predicate = NSPredicate(
            format: "%K = %@ AND %K = %@",
            identityField, identity.value,
            CloudFavoriteFields.liveType, identity.namespace
        )
        let query = CKQuery(recordType: "favorite_streamers", predicate: predicate)
        let defaultZoneID = CKRecordZone.default().zoneID
        var cursor: CKQueryOperation.Cursor?

        repeat {
            guard await shouldContinue() else { throw CancellationError() }
            let page: (matchResults: [(CKRecord.ID, Result<CKRecord, Error>)], queryCursor: CKQueryOperation.Cursor?)
            if let cursor {
                page = try await database.records(continuingMatchFrom: cursor)
            } else {
                page = try await database.records(
                    matching: query,
                    inZoneWith: defaultZoneID,
                    resultsLimit: CKQueryOperation.maximumResults
                )
            }
            for result in page.matchResults {
                guard await shouldContinue() else { throw CancellationError() }
                let record = try result.1.get()
                do {
                    try await database.deleteRecord(withID: record.recordID)
                } catch let error as CKError where error.code == .unknownItem {
                    continue
                }
            }
            cursor = page.queryCursor
        } while cursor != nil
    }
    
    public static func getCloudState() async -> String {
        // 1. 检查 CloudKit 容器标识符
        guard !CloudFavoriteFields.containerIdentifier.isEmpty else {
            return "CloudKit 配置错误：容器标识符为空"
        }
        
        // 2. 检查 CloudKit 可用性
        guard CKContainer.default().containerIdentifier != nil else {
            return "CloudKit 服务不可用"
        }
        
        do {
            // 3. 使用更安全的容器初始化方式
            let container: CKContainer
            if CloudFavoriteFields.containerIdentifier == CKContainer.default().containerIdentifier {
                container = CKContainer.default()
            } else {
                container = CKContainer(identifier: CloudFavoriteFields.containerIdentifier)
            }
            
            // 4. 添加超时保护
            let status = try await withTimeout(seconds: 10) {
                try await container.accountStatus()
            }
            
            switch status {
                case .available:
                    return "正常"
                case .couldNotDetermine:
                    return "无法确定状态,请检查iCloud服务/网络连接是否正常"
                case .restricted:
                    return "iCloud用户受限"
                case .noAccount:
                    return "未登录iCloud，请进入 系统设置-用户和账户 登录Apple ID"
                case .temporarilyUnavailable:
                    return "iCloud服务不可用，请进入 系统设置-用户和账户 更新用户状态"
                @unknown default:
                    return "未知的iCloud状态"
            }
        } catch let error as CKError {
            return formatErrorCode(error: error)
        } catch is CancellationError {
            return "操作超时，请检查网络连接"
        } catch {
            // 5. 处理其他未预期的错误
            return "获取iCloud状态失败：\(error.localizedDescription)"
        }
    }
    
    // 添加超时保护的辅助方法
    private static func withTimeout<T: Sendable>(seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { @Sendable in
                try await operation()
            }

            group.addTask { @Sendable in
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw CancellationError()
            }

            guard let result = try await group.next() else {
                throw CancellationError()
            }

            group.cancelAll()
            return result
        }
    }
    
    /// 将任意错误转成可展示文案(人话 + 建议 + 错误码)。
    ///
    /// 实现已迁移到统一的 `SyncError`:
    /// 三端所有 `formatErrorCode` 调用点因此自动升级为「原因 + 建议 + 错误码」。
    /// 保留此静态方法签名以兼容现有调用点;新代码建议直接用 `SyncError.from(_:)`。
    public static func formatErrorCode(error: Error) -> String {
        SyncError.from(error).displayText
    }

    /// 结构化错误,供需要 code / kind / advice 的调用点使用。
    public static func syncError(for error: Error) -> SyncError {
        SyncError.from(error)
    }
}

/// A validated room array received from a device on the local network.
public struct LANRoomImport: Sendable {
    private struct Entry: Decodable, Sendable {
        let siteId: String
        let roomId: String?
        let userId: String?
        let userName: String?
        let roomTitle: String?
        let title: String?
        let roomCover: String?
        let cover: String?
        let face: String?
        let userHeadImg: String?

        var normalizedSiteID: String {
            siteId.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func room(liveType: LiveType) -> LiveModel {
            LiveModel(
                userName: Self.firstNonblank(userName),
                roomTitle: Self.firstNonblank(roomTitle, title),
                roomCover: Self.firstNonblank(roomCover, cover),
                userHeadImg: Self.firstNonblank(face, userHeadImg),
                liveType: liveType,
                liveState: nil,
                userId: Self.firstNonblank(userId),
                roomId: Self.firstNonblank(roomId),
                liveWatchedCount: nil
            )
        }

        private static func firstNonblank(_ values: String?...) -> String {
            values.compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
        }
    }

    private let entries: [Entry]

    public struct Resolved: Sendable {
        public let totalCount: Int
        public let resolvedRooms: [LiveModel]
        public var skippedCount: Int { totalCount - resolvedRooms.count }

        public func canApply(overlay: Bool) -> Bool {
            !overlay || totalCount == 0 || !resolvedRooms.isEmpty
        }
    }

    @MainActor
    public static var isFullUIAvailable: Bool {
        PlatformAPICredentialHostPolicy.shared.isFullUI
    }

    public static func decode(_ data: Data, requiresRoomID: Bool = false) throws -> Self {
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        for (index, entry) in entries.enumerated() {
            let validRoomID = AppFavoriteModel.validIdentity(entry.roomId ?? "") != nil
            let validUserID = AppFavoriteModel.validIdentity(entry.userId ?? "") != nil
            guard !entry.normalizedSiteID.isEmpty, validRoomID || (!requiresRoomID && validUserID) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid room identity at index \(index)."))
            }
        }
        return Self(entries: entries)
    }

    public func resolve(liveTypeForSiteId: (String) -> LiveType?) -> Resolved {
        let rooms = entries.compactMap { entry in
            liveTypeForSiteId(entry.normalizedSiteID).map { entry.room(liveType: $0) }
        }
        return Resolved(totalCount: entries.count, resolvedRooms: rooms)
    }
}

/// Membership changes for a confirmed import. Matching local rooms retain their identity and metadata.
public struct FavoriteSyncImportChanges: Sendable {
    public let additions: [LiveModel]
    public let removals: [LiveModel]

    public init(current: [LiveModel], incoming: [LiveModel], availableLiveTypes: Set<LiveType>, overlay: Bool) {
        let supportedIncoming = incoming.filter { availableLiveTypes.contains($0.liveType) }
        var additions: [LiveModel] = []
        for room in supportedIncoming {
            guard !Self.contains(room, in: current), !Self.contains(room, in: additions) else { continue }
            additions.append(room)
        }
        self.additions = additions
        let canRemove = overlay && (incoming.isEmpty || !supportedIncoming.isEmpty)
        removals = canRemove ? current.filter {
            availableLiveTypes.contains($0.liveType) && !Self.contains($0, in: supportedIncoming)
        } : []
    }

    public static func matches(_ lhs: LiveModel, _ rhs: LiveModel) -> Bool {
        AppFavoriteModel.isSameStreamer(lhs, rhs)
    }

    private static func contains(_ room: LiveModel, in rooms: [LiveModel]) -> Bool {
        rooms.contains { matches($0, room) }
    }
}
