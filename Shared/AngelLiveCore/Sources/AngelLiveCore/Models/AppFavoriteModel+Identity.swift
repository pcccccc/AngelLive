//
//  AppFavoriteModel+Identity.swift
//  AngelLiveCore
//
//  收藏「身份/去重」的单一 SSOT:多维度识别同一主播、稳定主键(recordName)、多维度去重。
//  从 AppFavoriteModel 主文件抽出(纯搬迁,调用点不变),集中承载领域规则。
//

import Foundation

/// 与 isSameStreamer 一致，两个维度各自按平台计数。移除当前槽位后仍能识别存量重复项。
struct FavoriteIdentityIndex {
    private struct Key: Hashable {
        let source: LiveType
        let field: FavoriteIdentityKey
        let value: String
    }

    private var counts: [Key: Int] = [:]

    init(_ rooms: [LiveModel]) {
        counts.reserveCapacity(rooms.count * 2)
        for room in rooms { insert(room) }
    }

    private func keys(_ room: LiveModel) -> [Key] {
        var result: [Key] = []
        if let user = AppFavoriteModel.validIdentity(room.userId) {
            result.append(Key(source: room.liveType, field: .userId, value: user))
        }
        if let id = AppFavoriteModel.validIdentity(room.roomId) {
            result.append(Key(source: room.liveType, field: .roomId, value: id))
        }
        return result
    }

    func contains(_ room: LiveModel) -> Bool {
        keys(room).contains { counts[$0] != nil }
    }

    mutating func insert(_ room: LiveModel) {
        for key in keys(room) { counts[key, default: 0] += 1 }
    }

    mutating func remove(_ room: LiveModel) {
        for key in keys(room) {
            if counts[key] == 1 { counts[key] = nil }
            else { counts[key]? -= 1 }
        }
    }
}

extension AppFavoriteModel {
    /// 一批成员共享各来源的身份策略。导入时不应为每一行重复解析同一份 manifest。
    static func identityKeys(
        for rooms: [LiveModel], startingWith known: [String: FavoriteIdentityKey] = [:]
    ) -> [String: FavoriteIdentityKey] {
        var identities = known
        for room in rooms where identities[room.liveType.rawValue] == nil {
            identities[room.liveType.rawValue] = PlatformHostBehavior.favoriteIdentityKey(for: room.liveType)
        }
        return identities
    }

    static func stableKeys(for rooms: [LiveModel]) -> [String] {
        let identities = identityKeys(for: rooms)
        return rooms.map { favoriteUniqueKey(for: $0, identityKey: identities[$0.liveType.rawValue] ?? .roomId) }
    }

    /// 规整一个标识字段:非空、非 "0"、去空白后才算「有效维度」,否则返回 nil。
    static func validIdentity(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.isEmpty || t == "0") ? nil : t
    }

    /// 多维度判断是否同一主播(平台无关)。同平台下,userId 或 roomId 任一**有效维度**
    /// 相同即视为同一主播。这样不依赖平台适配也能罩住脏数据:
    /// - userId 时有时无(空/0)的平台靠 roomId 命中;
    /// - roomId 每场直播会变的平台靠 userId 命中。
    static func isSameStreamer(_ a: LiveModel, _ b: LiveModel) -> Bool {
        guard a.liveType.rawValue == b.liveType.rawValue else { return false }
        if let au = validIdentity(a.userId), let bu = validIdentity(b.userId), au == bu { return true }
        if let ar = validIdentity(a.roomId), let br = validIdentity(b.roomId), ar == br { return true }
        return false
    }

    /// 身份与置顶共用同一版本，较新的 nil 也要覆盖旧置顶。换键时显式指定保留的身份，
    /// 直播状态与观看人数仍来自本机。
    static func mergingFavoriteMetadata(
        from incoming: LiveModel, into current: LiveModel, keepingIdentityOf member: LiveModel? = nil
    ) -> LiveModel {
        let isNewer = (incoming.identityUpdatedAt ?? .distantPast) > (current.identityUpdatedAt ?? .distantPast)
        guard isNewer || member != nil else { return current }
        let latest = isNewer ? incoming : current
        let identity = member ?? latest
        let resolvedCategory = identity.contentCategory ?? current.contentCategory ?? incoming.contentCategory
        return LiveModel(
            userName: identity.userName,
            roomTitle: identity.roomTitle,
            roomCover: identity.roomCover,
            userHeadImg: identity.userHeadImg,
            liveType: identity.liveType,
            liveState: current.liveState,
            userId: identity.userId,
            roomId: identity.roomId,
            liveWatchedCount: current.liveWatchedCount,
            identityUpdatedAt: latest.identityUpdatedAt,
            pinnedAt: latest.pinnedAt,
            contentCategory: resolvedCategory,
            badgeText: identity.badgeText ?? current.badgeText,
            episodeSummary: identity.episodeSummary ?? current.episodeSummary,
            rating: identity.rating ?? current.rating,
            year: identity.year ?? current.year,
            isCompleted: identity.isCompleted ?? current.isCompleted
        )
    }

    /// 成员快照决定存在性和顺序，已有成员保留内存中最新的直播状态。
    /// 同平台的任一有效 ID 都能匹配。仅在同版本换键时核对成员的稳定主键。
    static func mergingMembership(_ members: [LiveModel], preserving current: [LiveModel]) -> [LiveModel] {
        struct Identity: Hashable {
            enum Dimension: Hashable { case user, room, name }
            let source: String
            let dimension: Dimension
            let value: String
        }

        func identities(for room: LiveModel) -> [Identity] {
            let source = room.liveType.rawValue
            var keys: [Identity] = []
            if let userId = validIdentity(room.userId) {
                keys.append(Identity(source: source, dimension: .user, value: userId))
            }
            if let roomId = validIdentity(room.roomId) {
                keys.append(Identity(source: source, dimension: .room, value: roomId))
            }
            if keys.isEmpty {
                keys.append(Identity(
                    source: source,
                    dimension: .name,
                    value: room.userName.trimmingCharacters(in: .whitespacesAndNewlines)
                ))
            }
            return keys
        }

        // 保留各维度首次出现的位置；多个维度命中时仍取 current 中最早的一项。
        var firstIndex: [Identity: Int] = [:]
        firstIndex.reserveCapacity(current.count)
        for (index, room) in current.enumerated() {
            for identity in identities(for: room) where firstIndex[identity] == nil {
                firstIndex[identity] = index
            }
        }
        return members.map { member in
            guard let index = identities(for: member).compactMap({ firstIndex[$0] }).min() else {
                return member
            }
            let previous = current[index]
            // 同批删除旧键、写入新键时，存储层可能沿用了旧键上更新的置顶版本。
            // 此时两侧时间相同，仍须切换到存储层选定的新键。
            if member.identityUpdatedAt != nil, member.identityUpdatedAt == previous.identityUpdatedAt,
               member.roomId != previous.roomId || member.userId != previous.userId,
               favoriteUniqueKey(for: member) != favoriteUniqueKey(for: previous) {
                return mergingFavoriteMetadata(from: member, into: previous, keepingIdentityOf: member)
            }
            return mergingFavoriteMetadata(from: member, into: previous)
        }
    }

    /// 刷新后判断是否发生**值得回写**的身份变化。身份回写**只服务于声明了
    /// `favoriteIdentityKey: userId` 的平台**(roomId 每场会变、userId 稳定)。
    ///
    /// 默认 `roomId` 身份平台一律返回 false,**不自动回写**,原因:
    /// 1. roomId 即主键且通常稳定,无需回写;
    /// 2. roomId 的"变化"无法区分「真换房」与「占位漂移」——部分平台(如主播未直播时)
    ///    `getRoomDetail` 会返回**共享占位 roomId + userId=0**,多个主播漂到同一占位值。
    ///    若据此回写会把不同主播 re-key 到同一 recordName → CloudKit 碰撞、互相覆盖
    ///    (实测 "record to insert already exists" / Server Record Changed 14/2004)。
    /// 这正是设计 §2.3/§8 的危险组合;这类平台要么 roomId 稳定(无需回写),要么应在
    /// manifest 声明 `preserveFavoriteRoomInfoOnRefresh` 保留原房间信息。
    ///
    /// 也故意**不**把昵称/标题/封面/头像纳入触发条件:高频快照若当触发器会导致几乎每次
    /// 刷新都全量回写 → 写放大(§3 R3)。快照仍随收藏记录上云，只是不单独触发。
    static func favoriteIdentityChanged(old: LiveModel, new: LiveModel) -> Bool {
        favoriteIdentityChanged(
            old: old,
            new: new,
            identityKey: PlatformHostBehavior.favoriteIdentityKey(for: old.liveType)
        )
    }

    static func favoriteIdentityChanged(
        old: LiveModel,
        new: LiveModel,
        identityKey: FavoriteIdentityKey
    ) -> Bool {
        guard identityKey == .userId else {
            return false
        }
        // userId 稳定身份平台:userId 补全,或 userId 仍有效前提下每场换 roomId。
        // 防降级:新 id 必须有效(validIdentity),绝不把有效值回写成空/"0"。
        if let nu = validIdentity(new.userId), validIdentity(old.userId) != nu { return true }
        if validIdentity(new.userId) != nil,
           let nr = validIdentity(new.roomId), validIdentity(old.roomId) != nr { return true }
        return false
    }

    /// 状态/详情刷新不拥有收藏成员关系，只能在当前成员槽位内更新信息。
    /// 主身份按 manifest 契约保持非降级；若候选身份会命中另一收藏，则保留旧身份，
    /// 但仍接受直播状态、标题、封面等非身份元数据。
    static func mergingRefreshIdentity(
        old: LiveModel,
        incoming: LiveModel,
        identityKey: FavoriteIdentityKey,
        otherFavorites: [LiveModel]
    ) -> LiveModel {
        mergingRefreshIdentity(old: old, incoming: incoming, identityKey: identityKey) { candidate in
            otherFavorites.contains { isSameStreamer($0, candidate) }
        }
    }

    static func mergingRefreshIdentity(
        old: LiveModel,
        incoming: LiveModel,
        identityKey: FavoriteIdentityKey,
        conflicts: (LiveModel) -> Bool
    ) -> LiveModel {
        func replacement(userId: String, roomId: String) -> LiveModel {
            LiveModel(
                userName: incoming.userName,
                roomTitle: incoming.roomTitle,
                roomCover: incoming.roomCover,
                userHeadImg: incoming.userHeadImg,
                liveType: old.liveType,
                liveState: incoming.liveState,
                userId: userId,
                roomId: roomId,
                liveWatchedCount: incoming.liveWatchedCount,
                identityUpdatedAt: old.identityUpdatedAt,
                pinnedAt: old.pinnedAt,
                contentCategory: old.contentCategory ?? incoming.contentCategory,
                badgeText: incoming.badgeText ?? old.badgeText,
                episodeSummary: incoming.episodeSummary ?? old.episodeSummary,
                rating: incoming.rating ?? old.rating,
                year: incoming.year ?? old.year,
                isCompleted: incoming.isCompleted ?? old.isCompleted
            )
        }

        let candidateUserId: String
        let candidateRoomId: String

        switch identityKey {
        case .roomId:
            // 有效 roomId 是稳定主键；只在旧值缺失时允许补全。
            candidateRoomId = validIdentity(old.roomId) == nil
                ? (validIdentity(incoming.roomId).map { _ in incoming.roomId } ?? old.roomId)
                : old.roomId
            // userId 是辅助维度，可以从成功详情中补全或更新，但不能降级。
            candidateUserId = validIdentity(incoming.userId).map { _ in incoming.userId }
                ?? old.userId

        case .userId:
            // userId 平台只有在稳定主身份有效时才接受身份变化；roomId 可随直播场次更新。
            guard validIdentity(incoming.userId) != nil else {
                return replacement(userId: old.userId, roomId: old.roomId)
            }
            candidateUserId = incoming.userId
            candidateRoomId = validIdentity(incoming.roomId).map { _ in incoming.roomId }
                ?? old.roomId
        }

        let candidate = replacement(userId: candidateUserId, roomId: candidateRoomId)
        if conflicts(candidate) {
            return replacement(userId: old.userId, roomId: old.roomId)
        }
        return candidate
    }

    /// 同平台任一有效身份相同即合并，保留先到的成员位置和主键，按操作时间合并置顶。
    static func deduplicated(_ rooms: [LiveModel]) -> [LiveModel] {
        struct Identity: Hashable {
            let source: LiveType
            let value: String
        }
        var byUser: [Identity: Int] = [:]
        var byRoom: [Identity: Int] = [:]
        var result: [LiveModel] = []
        result.reserveCapacity(rooms.count)
        for room in rooms {
            let uKey = validIdentity(room.userId).map { Identity(source: room.liveType, value: $0) }
            let rKey = validIdentity(room.roomId).map { Identity(source: room.liveType, value: $0) }
            if let index = uKey.flatMap({ byUser[$0] }) ?? rKey.flatMap({ byRoom[$0] }) {
                let current = result[index]
                result[index] = mergingFavoriteMetadata(
                    from: room, into: current,
                    keepingIdentityOf: favoriteUniqueKey(for: current) != favoriteUniqueKey(for: room) ? current : nil
                )
                if let uKey, result[index].userId != current.userId, byUser[uKey] == nil { byUser[uKey] = index }
                if let rKey, result[index].roomId != current.roomId, byRoom[rKey] == nil { byRoom[rKey] = index }
                continue
            }
            let idx = result.count
            result.append(room)
            if let uKey { byUser[uKey] = idx }
            if let rKey { byRoom[rKey] = idx }
        }
        return result
    }

    /// 收藏同步主键(CKRecord recordName)。按平台 `favoriteIdentityKey` 选主键身份,保留
    /// `_r_/_u_/_n_` 桶前缀,把 ""/"0"/纯空白统一视为"无效"(避免 `_u_0` 这类碰撞桶)。
    ///
    /// - 默认(`.roomId`):roomId 优先、userId 兜底。历史教训:userId 来自各平台插件常空/为 "0"
    ///   (不准),无脑用它当主键会导致同一主播跨时刻/设备生成不同 key → 对不齐、留多份。
    /// - `.userId`(平台 manifest 显式声明):userId 优先、roomId 兜底。用于「roomId 每场会变、
    ///   userId 稳定」的平台,让 recordName 不随 roomId 漂移、同一主播始终一条记录。
    ///
    /// ⚠️ 升级注意:`reKeyRepair.v1` 只跑一次。日后**新增**某平台为 `.userId` 身份时,其存量
    /// recordName 不会自动收敛 —— 那时必须 bump `FavoriteSyncEngine.reKeyRepair` → v2 重跑对账。
    static func favoriteUniqueKey(for room: LiveModel) -> String {
        favoriteUniqueKey(
            for: room,
            identityKey: PlatformHostBehavior.favoriteIdentityKey(for: room.liveType)
        )
    }

    static func favoriteUniqueKey(
        for room: LiveModel,
        identityKey: FavoriteIdentityKey
    ) -> String {
        let liveType = room.liveType.rawValue
        let roomId = validIdentity(room.roomId)
        let userId = validIdentity(room.userId)
        switch identityKey {
        case .userId:
            if let userId { return "\(liveType)_u_\(userId)" }
            if let roomId { return "\(liveType)_r_\(roomId)" }
        case .roomId:
            if let roomId { return "\(liveType)_r_\(roomId)" }
            if let userId { return "\(liveType)_u_\(userId)" }
        }
        return "\(liveType)_n_\(room.userName.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
