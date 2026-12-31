import Foundation

extension AppFavoriteModel {
    // MARK: - Phase② 本地存储(本地优先)

    /// Serialize local edits, preserving any remote membership changes already committed by the store.
    @MainActor
    @discardableResult
    private func enqueueLocalEdit(_ edit: @escaping @Sendable (inout [LiveModel]) -> Bool) async -> Bool {
        let previous = localPersistenceTask
        let task = Task { [localStore] in
            _ = await previous?.value
            return await localStore.editRooms(edit)
        }
        localPersistenceTask = task
        return await task.value
    }

    @MainActor
    func persistRefreshAndWait(_ rooms: [LiveModel], changes: [FavoriteIdentityChange] = []) async {
        var replacements = Dictionary(rooms.map { (favoriteKey(for: $0), $0) }, uniquingKeysWith: { first, _ in first })
        for change in changes { replacements[change.oldKey] = change.newRoom }
        let keysByType = favoriteIdentityKeysByLiveType
        await enqueueLocalEdit { [replacements] stored in
            for index in stored.indices {
                let room = stored[index]
                let identity = keysByType[room.liveType.rawValue] ?? PlatformHostBehavior.favoriteIdentityKey(for: room.liveType)
                let key = Self.favoriteUniqueKey(for: room, identityKey: identity)
                guard let refreshed = replacements[key] else { continue }
                if (room.identityUpdatedAt ?? .distantPast) > (refreshed.identityUpdatedAt ?? .distantPast) {
                    stored[index].liveState = refreshed.liveState
                } else {
                    stored[index] = refreshed
                }
            }
            return true
        }
    }

    @MainActor
    public func isPinned(_ room: LiveModel) -> Bool {
        // LiveModel 相等性只比较身份，单条收藏改变置顶时列表顺序也可能不变。
        _ = listVersion
        let key = favoriteKey(for: room)
        return roomList.first { $0.liveType == room.liveType && favoriteKey(for: $0) == key }?.pinnedAt != nil
    }

    @MainActor
    public func setFavoritePinned(_ pinned: Bool, for room: LiveModel) async {
        let key = favoriteKey(for: room)
        guard let index = roomList.firstIndex(where: { $0.liveType == room.liveType && favoriteKey(for: $0) == key }) else { return }
        let original = roomList[index]
        guard (original.pinnedAt != nil) != pinned else { return }
        let now = Date()
        let identity = favoriteIdentityKeysByLiveType[original.liveType.rawValue]
            ?? PlatformHostBehavior.favoriteIdentityKey(for: original.liveType)
        // 使操作前的成员回读失效。置顶不改变成员身份，不能取消正在提交的添加或旧键清理。
        localMembershipRevision &+= 1
        let memberRevision = localMembershipRevisionByKey[key]
        var updated = roomList
        updated[index].pinnedAt = pinned ? now : nil
        updated[index].identityUpdatedAt = now
        applyRoomList(updated, membershipChanged: false)

        let saved = await enqueueLocalEdit { stored in
            guard let index = stored.firstIndex(where: {
                $0.liveType == original.liveType && Self.favoriteUniqueKey(for: $0, identityKey: identity) == key
            }), (stored[index].identityUpdatedAt ?? .distantPast) <= now else { return false }
            stored[index].pinnedAt = pinned ? now : nil
            stored[index].identityUpdatedAt = now
            return true
        }
        guard localMembershipRevisionByKey[key] == memberRevision,
              let currentIndex = roomList.firstIndex(where: { favoriteKey(for: $0) == key && $0.identityUpdatedAt == now })
        else { return }
        guard saved else {
            var reverted = roomList
            reverted[currentIndex].pinnedAt = original.pinnedAt
            reverted[currentIndex].identityUpdatedAt = original.identityUpdatedAt
            applyRoomList(reverted, membershipChanged: false)
            return
        }
        guard favoriteICloudSyncEnabled else { return }
        let generation = syncEngine.generation
        await startCloudSyncIfNeeded()
        guard favoriteICloudSyncEnabled, syncEngine.generation == generation,
              localMembershipRevisionByKey[key] == memberRevision,
              favoriteRetryCoordinator?.isFavoriteRemovalPending(stableKey: key) != true,
              let current = roomList.first(where: { favoriteKey(for: $0) == key && $0.identityUpdatedAt == now })
        else { return }
        syncEngine.enqueueSave(current)
    }

    @MainActor
    public func addFavorite(room: LiveModel) async throws {
        guard !isFavorited(room: room), !roomList.contains(where: { Self.isSameStreamer($0, room) }) else { return }
        let consoleEntryId = PluginConsoleService.shared.log(tag: "Favorite", method: "addFavorite", status: .loading)
        PluginConsoleService.shared.updateRequest(id: consoleEntryId, body: AppFavoriteModel.consoleRequestBody(for: room))
        let consoleStart = Date()

        do {
            _ = try await insertFavorites([room])
        } catch {
            PluginConsoleService.shared.updateStatus(
                id: consoleEntryId, status: .error, duration: Date().timeIntervalSince(consoleStart),
                errorMessage: "无法写入本地收藏"
            )
            throw error
        }

        PluginConsoleService.shared.updateStatus(
            id: consoleEntryId,
            status: .success,
            duration: Date().timeIntervalSince(consoleStart),
            responseBody: AppFavoriteModel.consoleSuccessSummary(verb: "已收藏", room: room, totalCount: roomList.count)
        )
    }

    /// 等待持久化屏障时主线程仍可接收下一次增删。按用户操作顺序提交，本地完成即放行；
    /// 远端调度留在队列外，由每个成员自己的 revision 拦截过期操作。
    @MainActor
    private func serializeMembershipEdit<T: Sendable>(_ edit: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = membershipEdit
        let operation = Task { @MainActor in
            await previous?.value
            return try await edit()
        }
        membershipEdit = Task { _ = await operation.result }
        return try await operation.value
    }

    @MainActor
    func classifyFavorites(_ candidates: [LiveModel]) -> (added: [LiveModel], skipped: [LiveModel], keys: [String]) {
        let identities = Self.identityKeys(for: candidates, startingWith: membershipIdentities)
        var keys = favoriteKeys
        var index = FavoriteIdentityIndex(roomList)
        var added: [LiveModel] = []
        var addedKeys: [String] = []
        var skipped: [LiveModel] = []
        for room in candidates {
            let key = Self.favoriteUniqueKey(for: room, identityKey: identities[room.liveType.rawValue] ?? .roomId)
            guard !index.contains(room), keys.insert(key).inserted else {
                skipped.append(room)
                continue
            }
            var stamped = room
            if stamped.contentCategory == nil {
                stamped.contentCategory = installedContentCategoryResolver(room.liveType)
            }
            index.insert(stamped)
            added.append(stamped)
            addedKeys.append(key)
        }
        return (added, skipped, addedKeys)
    }

    @MainActor
    func insertFavorites(_ candidates: [LiveModel]) async throws -> (added: [LiveModel], skipped: [LiveModel]) {
        let (added, skipped, revisions) = try await serializeMembershipEdit { [self] in
            let (added, skipped, keys) = classifyFavorites(candidates)
            guard !added.isEmpty else { return (added, skipped, [String: UInt64]()) }

            // 先持久撤销旧删除意图，再发布本次新增。关闭同步时也不能让待重试的旧删除复活。
            try await favoriteRetryCoordinator?.recordFavoriteAdditions(added, pendingOnly: !favoriteICloudSyncEnabled)

            localMembershipRevision &+= 1
            var revisions: [String: UInt64] = [:]
            for key in keys {
                revisions[key] = nextLocalMembershipRevision(for: key)
            }
            // 与逐条插入首个非直播位置的顺序一致。仅修改最新本地快照，保留并发云端成员变化。
            let ordered = added.filter { $0.liveState == LiveState.live.rawValue }
                + added.reversed().filter { $0.liveState != LiveState.live.rawValue }
            let saved = await enqueueLocalEdit { stored in
                let existing = FavoriteIdentityIndex(stored)
                let additions = ordered.filter { !existing.contains($0) }
                let position = stored.firstIndex { $0.liveState != LiveState.live.rawValue } ?? stored.endIndex
                stored.insert(contentsOf: additions, at: position)
                return true
            }
            guard saved else { throw CocoaError(.fileWriteUnknown) }
            var updated = roomList
            let existing = FavoriteIdentityIndex(updated)
            let position = updated.firstIndex { $0.liveState != LiveState.live.rawValue } ?? updated.endIndex
            updated.insert(contentsOf: ordered.filter { !existing.contains($0) }, at: position)
            applyRoomList(updated)
            return (added, skipped, revisions)
        }

        if !added.isEmpty, favoriteICloudSyncEnabled {
            let generation = syncEngine.generation
            await startCloudSyncIfNeeded()
            if favoriteICloudSyncEnabled, syncEngine.generation == generation {
                let current = added.filter {
                    let key = favoriteKey(for: $0)
                    return favoriteKeys.contains(key) && localMembershipRevisionByKey[key] == revisions[key]
                }
                syncEngine.enqueueAdditions(current)
                lastSyncError = nil
            }
        }
        return (added, skipped)
    }

    @MainActor
    public func removeFavoriteRoom(room: LiveModel) async throws {
        let consoleEntryId = PluginConsoleService.shared.log(tag: "Favorite", method: "removeFavoriteRoom", status: .loading)
        PluginConsoleService.shared.updateRequest(id: consoleEntryId, body: AppFavoriteModel.consoleRequestBody(for: room))
        let consoleStart = Date()

        let (targetKey, membershipIntent, removalRevision) = try await serializeMembershipEdit { [self] in
            // 删除意图落盘成功后才移除本地成员。
            let removalRevision = favoriteICloudSyncEnabled
                ? try await favoriteRetryCoordinator?.recordFavoriteRemoval(room)
                : nil
            localMembershipRevision &+= 1
            let targetKey = favoriteKey(for: room)
            let membershipIntent = nextLocalMembershipRevision(for: targetKey)
            roomList.removeAll(where: { favoriteKey(for: $0) == targetKey })
            for index in groupedRoomList.indices {
                groupedRoomList[index].roomList.removeAll(where: { favoriteKey(for: $0) == targetKey })
            }
            groupedRoomList.removeAll(where: { $0.roomList.isEmpty })
            listVersion &+= 1
            let identity = favoriteIdentityKeysByLiveType[room.liveType.rawValue]
                ?? PlatformHostBehavior.favoriteIdentityKey(for: room.liveType)
            await enqueueLocalEdit { rooms in
                rooms.removeAll { $0.liveType == room.liveType && Self.favoriteUniqueKey(for: $0, identityKey: identity) == targetKey }
                return true
            }
            return (targetKey, membershipIntent, removalRevision)
        }

        // 云端删除(非阻塞):交给 CKSyncEngine 入队。
        if favoriteICloudSyncEnabled {
            await startCloudSyncIfNeeded()
            let key = AppFavoriteModel.favoriteUniqueKey(for: room)
            if localMembershipRevisionByKey[targetKey] == membershipIntent,
               !roomList.contains(where: { favoriteKey(for: $0) == targetKey }),
               let removalRevision,
               favoriteRetryCoordinator?.favoriteRemovalIsCurrent(
                   stableKey: key,
                   revision: removalRevision
               ) == true {
                syncEngine.enqueueDelete(room, revision: removalRevision)
            }
            lastSyncError = nil
        }

        PluginConsoleService.shared.updateStatus(
            id: consoleEntryId,
            status: .success,
            duration: Date().timeIntervalSince(consoleStart),
            responseBody: AppFavoriteModel.consoleSuccessSummary(verb: "已取消收藏", room: room, totalCount: roomList.count)
        )
    }

    @MainActor
    func nextLocalMembershipRevision(for key: String) -> UInt64 {
        let revision = (localMembershipRevisionByKey[key] ?? 0) &+ 1
        localMembershipRevisionByKey[key] = revision
        return revision
    }
}
