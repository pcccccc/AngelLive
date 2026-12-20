//
//  AppFavoriteModel+Backup.swift
//  AngelLiveCore
//
//  收藏备份导入入口。把 FavoriteBackupService.decode 的结果合并进当前收藏列表:
//  按主键与有效身份去重，合并为一次本地编辑。
//

import Foundation

@MainActor
public extension AppFavoriteModel {

    /// 完全无法识别的文件抛错，单条解码失败及批量写入失败保留在报告中。
    func importBackup(_ data: Data) async throws -> FavoriteImportReport {
        let decoded = try await Task.detached(priority: .userInitiated) {
            try FavoriteBackupService.decode(data)
        }.value
        return await merge(rooms: decoded.rooms, decodeFailures: decoded.itemFailures)
    }

    func addFavoritesBatch(_ rooms: [LiveModel]) async -> FavoriteImportReport {
        await merge(rooms: rooms, decodeFailures: [])
    }

    internal func merge(
        rooms: [LiveModel],
        decodeFailures: [FavoriteImportReport.Failure]
    ) async -> FavoriteImportReport {
        do {
            let result = try await insertFavorites(rooms)
            return FavoriteImportReport(added: result.added, skipped: result.skipped, failed: decodeFailures)
        } catch {
            let (added, skipped, _) = classifyFavorites(rooms)
            var failures = decodeFailures
            for room in added {
                failures.append(.init(
                    userName: room.userName.isEmpty ? "(未知主播)" : room.userName,
                    siteId: room.liveType.rawValue,
                    reason: "添加失败：\(error.localizedDescription)"
                ))
            }
            return FavoriteImportReport(added: [], skipped: skipped, failed: failures)
        }
    }
}
