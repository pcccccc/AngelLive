import Foundation

extension AppFavoriteModel {
    @MainActor
    func schedulePatchFlush(generationID: UUID) {
        guard patchFlushTask == nil else { return }
        let delay: Duration = hasFlushedFirstRoomPatch ? .milliseconds(750) : .milliseconds(150)
        patchFlushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self else { return }
            self.patchFlushTask = nil
            await self.flushRoomPatches(generationID: generationID)
        }
    }

    @MainActor
    func flushRoomPatches(generationID: UUID) async {
        guard generationID == currentFavoriteGenerationID,
              !pendingRoomPatches.isEmpty else { return }
        let patches = pendingRoomPatches
        pendingRoomPatches.removeAll(keepingCapacity: true)
        var updated = roomList
        var identityChanges: [FavoriteIdentityChange] = []
        // 必须固定使用本批补丁应用前的 oldKey 索引。若前一条补丁 re-key 后改写索引，
        // 其 newKey 可能恰好等于后一条的 oldKey，导致补丁写入错误成员槽位。
        let indexByKey = Dictionary(
            updated.indices.map { (favoriteKey(for: updated[$0]), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var identities = FavoriteIdentityIndex(updated)
        var didApplyPatch = false
        var keysChanged = false

        for (oldKey, incoming) in patches {
            guard let index = indexByKey[oldKey] else { continue }
            let old = updated[index]
            let identityKey = favoriteIdentityKeysByLiveType[old.liveType.rawValue]
                ?? .roomId
            identities.remove(old)
            var replacement = AppFavoriteModel.mergingRefreshIdentity(
                old: old,
                incoming: incoming,
                identityKey: identityKey,
                conflicts: identities.contains
            )
            identities.insert(replacement)
            if AppFavoriteModel.favoriteIdentityChanged(
                old: old,
                new: replacement,
                identityKey: identityKey
            ) {
                replacement.identityUpdatedAt = Date()
                identityChanges.append(FavoriteIdentityChange(oldKey: oldKey, newRoom: replacement))
            }
            updated[index] = replacement
            didApplyPatch = true

            let newKey = AppFavoriteModel.favoriteUniqueKey(
                for: replacement,
                identityKey: identityKey
            )
            if newKey != oldKey {
                keysChanged = true
                refreshedRoomKeys?.remove(oldKey)
                refreshedRoomKeys?.insert(newKey)
            }
            let freshness = favoriteStatusFreshness.removeValue(forKey: oldKey)
                ?? .fresh(updatedAt: refreshNow())
            favoriteStatusFreshness[newKey] = freshness
            if let lastConfirmed = favoriteLastConfirmedAt.removeValue(forKey: oldKey) {
                favoriteLastConfirmedAt[newKey] = lastConfirmed
            }
            if let lastRefreshed = favoriteLastRefreshedAt.removeValue(forKey: oldKey) {
                favoriteLastRefreshedAt[newKey] = lastRefreshed
            }
            if let pluginId = activePluginIDsByRoomKey.removeValue(forKey: oldKey) {
                activePluginIDsByRoomKey[newKey] = pluginId
            }
        }

        guard didApplyPatch else { return }
        hasFlushedFirstRoomPatch = true
        // 刷新只更新已有槽位，不拥有成员增删，也不能借身份碰撞折叠收藏。
        applyRoomList(updated, membershipChanged: keysChanged)

        let guardedIdentityChanges = identityChanges.map { change in
            let newKey = favoriteKey(for: change.newRoom)
            let keys = Set([change.oldKey, newKey])
            let revisions = Dictionary(uniqueKeysWithValues: keys.map { key in
                (key, nextLocalMembershipRevision(for: key))
            })
            return (change: change, newKey: newKey, revisions: revisions)
        }
        if !guardedIdentityChanges.isEmpty {
            // Identity re-key is a membership mutation even when cloud sync is off.
            // It must invalidate remote snapshots captured with the old stable key.
            localMembershipRevision &+= 1
        }
        guard !guardedIdentityChanges.isEmpty else {
            schedulePatchPersistence()
            return
        }
        // 身份回写必须先把新 key 落入本地真相；普通直播状态则走下方防抖持久化。
        patchPersistenceTask?.cancel()
        patchPersistenceTask = nil
        await persistRefreshAndWait(roomList, changes: identityChanges)
        guard favoriteICloudSyncEnabled else { return }
        await startCloudSyncIfNeeded()
        let currentByKey = Dictionary(roomList.map { (favoriteKey(for: $0), $0) }, uniquingKeysWith: { first, _ in first })
        for pending in guardedIdentityChanges {
            guard pending.revisions.allSatisfy({ localMembershipRevisionByKey[$0.key] == $0.value }),
                  let current = currentByKey[pending.newKey],
                  Self.hasSameFavoriteIdentity(current, pending.change.newRoom) else {
                continue
            }
            syncEngine.enqueueIdentityMetadataRefresh(
                oldKey: pending.change.oldKey,
                room: current
            )
        }
    }

    @MainActor
    private func schedulePatchPersistence() {
        patchPersistenceTask?.cancel()
        patchPersistenceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
            guard let self else { return }
            let snapshot = self.roomList
            self.patchPersistenceTask = nil
            await self.persistRefreshAndWait(snapshot)
        }
    }

    @MainActor
    func applyScopedRoomUpdates(
        _ updates: [(oldKey: String, identityKey: FavoriteIdentityKey, room: LiveModel)],
        updatedAt: Date
    ) -> [LiveModel] {
        guard !updates.isEmpty else { return [] }
        var updatedList = roomList
        let indexByKey = Dictionary(
            updatedList.indices.map { (favoriteKey(for: updatedList[$0]), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var identities = FavoriteIdentityIndex(updatedList)
        var didModifyList = false
        var keysChanged = false
        var appliedRooms: [LiveModel] = []

        for item in updates {
            favoriteIdentityKeysByLiveType[item.room.liveType.rawValue] = item.identityKey
            if let index = indexByKey[item.oldKey] {
                let old = updatedList[index]
                identities.remove(old)
                let replacement = AppFavoriteModel.mergingRefreshIdentity(
                    old: old,
                    incoming: item.room,
                    identityKey: item.identityKey,
                    conflicts: identities.contains
                )
                identities.insert(replacement)
                updatedList[index] = replacement
                didModifyList = true
                appliedRooms.append(replacement)

                let newKey = AppFavoriteModel.favoriteUniqueKey(
                    for: replacement,
                    identityKey: item.identityKey
                )
                if newKey != item.oldKey {
                    keysChanged = true
                    refreshedRoomKeys?.remove(item.oldKey)
                    refreshedRoomKeys?.insert(newKey)
                }
                favoriteLastConfirmedAt.removeValue(forKey: item.oldKey)
                favoriteLastRefreshedAt.removeValue(forKey: item.oldKey)
                favoriteStatusFreshness.removeValue(forKey: item.oldKey)
                favoriteLastConfirmedAt[newKey] = updatedAt
                favoriteLastRefreshedAt[newKey] = updatedAt
                favoriteStatusFreshness[newKey] = .fresh(updatedAt: updatedAt)
            } else {
                favoriteLastConfirmedAt[item.oldKey] = updatedAt
                favoriteLastRefreshedAt[item.oldKey] = updatedAt
                favoriteStatusFreshness[item.oldKey] = .fresh(updatedAt: updatedAt)
                appliedRooms.append(item.room)
            }
        }

        if didModifyList {
            applyRoomList(updatedList, membershipChanged: keysChanged)
            schedulePatchPersistence()
        }
        return appliedRooms
    }

    private static func hasSameFavoriteIdentity(_ lhs: LiveModel, _ rhs: LiveModel) -> Bool {
        lhs.liveType == rhs.liveType &&
        lhs.roomId == rhs.roomId &&
        lhs.userId == rhs.userId &&
        lhs.userName == rhs.userName &&
        lhs.roomTitle == rhs.roomTitle &&
        lhs.userHeadImg == rhs.userHeadImg &&
        (lhs.identityUpdatedAt ?? .distantPast) >= (rhs.identityUpdatedAt ?? .distantPast)
    }
}
