//
//  QRCodeStore.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/4/2.
//

import SwiftUI
import CloudKit
import AngelLiveDependencies
import AngelLiveCore

enum SimpleLiveSyncTaskState: CustomStringConvertible {
    case cleanOld
    case addICloud
    case syncFavorite
    case idle
    
    var description: String {
        switch self {
            case .cleanOld: return "清理旧数据"
            case .addICloud: return "同步收藏至iCloud"
            case .syncFavorite: return "拉取主播最新信息"
            case .idle: return "空闲"
        }
    }
}

@Observable
class QRCodeViewModel {

    private let actor = QRCodeActor()
    // 是否收到同步请求、 提示文字、 同步类型、 是否需要覆盖、 房间列表
    var currentState: (Bool, String, SimpleSyncType, Bool, [LiveModel]) = (false, "", .favorite, false, [])
    var fullScreenLoading: Bool = false
    var progressTask: Task<Void, Error>?
    var message = ""
    var fullScreenSyncState = ""
    var favoriteSyncTaskStart = false
    var currentTaskState = SimpleLiveSyncTaskState.idle
    var progress = 0.0
    var desc = ""
    var qrCodeKey = ""
    var isPlatformLogin = false
    var qrcodeUrl = "" {
        didSet {
            if isPlatformLogin == false {
                Task {
                    // 创建一个异步任务来处理进度更新
                    progressTask = Task { @MainActor in
                        while !Task.isCancelled {
                            currentState = actor.getCurrentState()
                            message = currentState.1
                            try? await Task.sleep(nanoseconds: 100_000_000)
                        }
                    }
                }
            }
        }
    }

    //Toast
    var showToast: Bool = false
    var toastTitle: String = ""
    var toastTypeIsSuccess: Bool = false
    var toastOptions = SimpleToastOptions(
        alignment: .topLeading, hideAfter: 1.5
    )
    
    @MainActor
    private func generateQRCode() async -> UIImage? {
        if let image = actor.generateQRCode(url: qrcodeUrl) {
            return image
        }
        return nil
    }

    func setupSyncServer() async {
        let resp = actor.setupSyncServer()
        qrcodeUrl = resp
    }

    func startSyncTask(appViewModel: AppState) async {
        if let request = actor.beginFullImport() {
            await applyFullImport(request, appViewModel: appViewModel)
            return
        }
        guard let (syncType, needOverlay, roomList) = actor.legacyImport else { return }
        guard !appViewModel.pluginAvailability.hasAvailablePlugins else {
            showToast(false, title: "插件已变更，请重新发起同步")
            return
        }

        actor.resetMessage()
        currentTaskState = .cleanOld
        fullScreenLoading = true
        if syncType == .favorite {
            appViewModel.favoriteViewModel.groupedRoomList.removeAll()
            let oldFavoriteListCount = appViewModel.favoriteViewModel.roomList.count
            if needOverlay {
                for (index, room) in appViewModel.favoriteViewModel.roomList.enumerated() {
                    do {
                        progress = Double(index) / Double(oldFavoriteListCount)
                        fullScreenSyncState = "正在清除旧收藏：第 \(index + 1) 个房间"
                        try await appViewModel.favoriteViewModel.removeFavoriteRoom(room: room)
                        fullScreenSyncState = "成功"
                    }catch {
                        fullScreenSyncState = "失败:\(SyncError.from(error).displayText)"
                    }
                }
            }
            currentTaskState = .addICloud
            for (index, newRoom) in roomList.enumerated() {
                progress = Double(index) / Double(roomList.count)
                if appViewModel.favoriteViewModel.roomList.contains(where: { $0.roomId == newRoom.roomId }) {
                    fullScreenSyncState = "失败:房间已存在"
                }else {
                    do {
                        fullScreenSyncState = "添加至iCloud: \(index + 1) / \(roomList.count)"
                        try await appViewModel.favoriteViewModel.addFavorite(room: newRoom)
                    }catch {
                        fullScreenSyncState = "失败:\(SyncError.from(error).displayText)"
                    }
                }
            }
            favoriteSyncTaskStart = true
            currentTaskState = .syncFavorite
            await appViewModel.favoriteViewModel.syncWithActor()
            favoriteSyncTaskStart = false
            currentTaskState = .idle
            showToast(true, title: "收藏同步完成")
            TopShelfManager.notifyContentChanged()
        } else if syncType == .history {
            if needOverlay {
                appViewModel.historyViewModel.watchList = roomList
            } else {
                for room in roomList {
                    if appViewModel.historyViewModel.watchList.contains(where: { $0.roomId != room.roomId }) {
                        appViewModel.historyViewModel.watchList.append(room)
                    }
                }
            }
        }
        fullScreenLoading = false
        currentState = (false, "", .favorite, false, [])
    }

    private func applyFullImport(_ request: FullRoomImport, appViewModel: AppState) async {
        let availability = appViewModel.pluginAvailability
        guard !Task.isCancelled, actor.isApplyingFullImport(request.id) else { return }
        guard availability.hasAvailablePlugins,
              request.platforms == FullRoomImport.availablePlatforms(installedPluginIDs: availability.installedPluginIds) else {
            showToast(false, title: "插件已变更，请重新发起同步")
            return
        }
        guard request.rooms.canApply(overlay: request.needOverlay) else {
            showToast(false, title: "没有可识别的房间，无法覆盖。请安装对应插件后重试")
            return
        }

        switch request.type {
        case .favorite:
            await applyFavoriteImport(request, appViewModel: appViewModel)
        case .history:
            let history = appViewModel.historyViewModel
            if request.needOverlay {
                history.replaceHistories(request.rooms.resolvedRooms)
            } else if !request.rooms.resolvedRooms.isEmpty {
                history.mergeHistories(request.rooms.resolvedRooms)
            }
        case .danmuBlockWords, .platformCredential:
            break
        }
    }

    private func applyFavoriteImport(_ request: FullRoomImport, appViewModel: AppState) async {
        let favorite = appViewModel.favoriteViewModel
        let catalogRevision = appViewModel.pluginAvailability.catalogRevision
        let incoming = request.rooms.resolvedRooms
        let changes = FavoriteSyncImportChanges(
            current: favorite.roomList,
            incoming: incoming,
            availableLiveTypes: request.liveTypes,
            overlay: request.needOverlay
        )
        let operations = changes.additions.map { (room: $0, remove: false) }
            + changes.removals.map { (room: $0, remove: true) }
        var added = 0
        var removed = 0
        var failed = 0
        var stopped = false
        progress = 0
        fullScreenSyncState = ""
        fullScreenLoading = true
        defer {
            fullScreenLoading = false
            favoriteSyncTaskStart = false
            currentTaskState = .idle
        }

        func canContinue() -> Bool {
            !Task.isCancelled && actor.isApplyingFullImport(request.id)
                && appViewModel.pluginAvailability.hasAvailablePlugins
                && appViewModel.pluginAvailability.catalogRevision == catalogRevision
        }

        for (index, operation) in operations.enumerated() {
            guard canContinue() else {
                stopped = true
                break
            }
            progress = Double(index) / Double(operations.count)
            let currentRoom = favorite.roomList.first { FavoriteSyncImportChanges.matches($0, operation.room) }
            do {
                if operation.remove {
                    guard let currentRoom,
                          !incoming.contains(where: { FavoriteSyncImportChanges.matches($0, currentRoom) }) else { continue }
                    currentTaskState = .cleanOld
                    fullScreenSyncState = "正在清除旧收藏 \(index + 1) / \(operations.count)"
                    try await favorite.removeFavoriteRoom(room: currentRoom)
                    removed += 1
                } else {
                    guard currentRoom == nil else { continue }
                    currentTaskState = .addICloud
                    fullScreenSyncState = "正在添加收藏 \(index + 1) / \(operations.count)"
                    try await favorite.addFavorite(room: operation.room)
                    added += 1
                }
            } catch {
                failed += 1
                fullScreenSyncState = SyncError.from(error).displayText
            }
        }

        if added + removed > 0 {
            TopShelfManager.notifyContentChanged()
        }
        if canContinue(), !favorite.roomList.isEmpty, !incoming.isEmpty || removed > 0 {
            currentTaskState = .syncFavorite
            fullScreenSyncState = "正在拉取主播最新信息"
            progress = 1
            await favorite.syncWithActor()
        }
        guard actor.isApplyingFullImport(request.id), !Task.isCancelled else { return }
        let result = "添加 \(added) 条，移除 \(removed) 条，失败 \(failed) 条"
        showToast(
            !stopped && failed == 0,
            title: stopped ? "同步已停止，\(result)。请重新发起同步" : "收藏同步完成，\(result)"
        )
    }
    
    func resetSyncTaskState() async {
        actor.resetCurrentState()
        favoriteSyncTaskStart = false
        fullScreenLoading = false
        currentState = (false, "", .favorite, false, [])
    }

    func stopSyncServer() {
        progressTask?.cancel()
        actor.closeServer()
        Logger.debug("停止", category: .ui)
    }
    
    func showToast(_ success: Bool, title: String, hideAfter: TimeInterval? = 1.5) {
        self.showToast = true
        self.toastTitle = title
        self.toastTypeIsSuccess = success
        self.toastOptions = SimpleToastOptions(
            alignment: .topLeading, hideAfter: hideAfter
        )
    }
}

fileprivate struct FullRoomImport {
    let id = UUID()
    let type: SimpleSyncType
    let needOverlay: Bool
    let rooms: LANRoomImport.Resolved
    let platforms: [LiveParseJSPlatform]
    let liveTypes: Set<LiveType>

    init(type: SimpleSyncType, needOverlay: Bool, payload: LANRoomImport) {
        let platforms = Self.availablePlatforms()
        let liveTypes = Set(platforms.flatMap(\.liveTypes))
        self.type = type
        self.needOverlay = needOverlay
        self.platforms = platforms
        self.liveTypes = liveTypes
        rooms = payload.resolve { siteID in
            if let platform = platforms.first(where: { $0.pluginId == siteID }) {
                return platform.liveType
            }
            if let liveType = LiveType(rawValue: siteID), liveTypes.contains(liveType) {
                return liveType
            }
            return platforms.first { $0.sessionMigration?.legacyPluginIds?.contains(siteID) == true }?.liveType
        }
    }

    static func availablePlatforms(installedPluginIDs: [String]? = nil) -> [LiveParseJSPlatform] {
        let pluginState = LiveParsePlugins.shared.storage.loadState()
        return SandboxPluginCatalog.availablePlatforms(installedPluginIds: installedPluginIDs).filter {
            !PlaylistPlatformIdentity.isPlaylist($0.liveType) && pluginState.plugins[$0.pluginId]?.enabled != false
        }
    }

    var confirmationMessage: String {
        let summary = "共 \(rooms.totalCount) 条，可识别 \(rooms.resolvedRooms.count) 条，因缺少插件跳过 \(rooms.skippedCount) 条。"
        let action: String
        if !rooms.canApply(overlay: needOverlay) {
            action = "请安装对应插件后再覆盖现有数据。"
        } else if needOverlay && type == .favorite {
            action = "覆盖将移除已安装插件中不在导入列表里的收藏。"
        } else if needOverlay {
            action = "同步将覆盖现有观看历史。"
        } else {
            action = "同步将保留现有数据。"
        }
        return "收到\(type.description)请求。\(summary)\n\(action)"
    }
}

/// 在主 actor 上管理同步服务生命周期和界面状态。
@MainActor
final class QRCodeActor: SyncManagerDelegate {
    
    private var qrcode_url = ""
    private var message = ""
    private var qrcode_key = ""
    private var qrCodeImage: UIImage?
    private var syncManager: SyncManager?
    private var udpManager: UDPListener?
    private var syncType: SimpleSyncType?
    private var needOverlay: Bool?
    private var roomList: [LiveModel]?
    private var startSyncTask: Bool = false
    private var pendingFullImport: FullRoomImport?
    private var activeFullImportID: UUID?

    var legacyImport: (SimpleSyncType, Bool, [LiveModel])? {
        guard pendingFullImport == nil, activeFullImportID == nil,
              let syncType, let needOverlay, let roomList else { return nil }
        return (syncType, needOverlay, roomList)
    }

    func isApplyingFullImport(_ id: UUID) -> Bool {
        activeFullImportID == id
    }

    fileprivate func beginFullImport() -> FullRoomImport? {
        guard let request = pendingFullImport, activeFullImportID == nil else { return nil }
        pendingFullImport = nil
        activeFullImportID = request.id
        startSyncTask = false
        return request
    }
    
    func resetMessage() {
        message = ""
    }
    
    func resetCurrentState() {
        startSyncTask = false
        message = "服务启动成功，请使用Simple Live手机版选中\(Common.hostName() ?? "")或扫描屏幕二维码\n或在客户端地址框内输入：\(Common.getWiFiIPAddress(includeLANFallback: false) ?? ""):\(httpPort)"
        syncType = nil
        needOverlay = nil
        roomList = nil
        pendingFullImport = nil
        activeFullImportID = nil
    }
    
    func getCurrentState() -> (Bool, String, SimpleSyncType, Bool, [LiveModel]) {
        if let request = pendingFullImport {
            return (startSyncTask, message, request.type, request.needOverlay, request.rooms.resolvedRooms)
        }
        return (startSyncTask, message, syncType ?? .favorite, needOverlay ?? false, roomList ?? [])
    }
    
    func generateQRCode(url: String) -> UIImage? {
        qrcode_url = url
        qrCodeImage = Common.generateQRCode(from: url)
        return qrCodeImage
    }
    
    func setupSyncServer() -> String {
        qrcode_url = "\(Common.getWiFiIPAddress(includeLANFallback: false) ?? ""):\(httpPort)"
        syncManager = SyncManager()
        syncManager?.delegate = self
        udpManager = UDPListener()
        message = "服务启动成功，请使用Simple Live手机版选中\(Common.hostName() ?? "")或扫描屏幕二维码\n或在客户端地址框内输入：\(Common.getWiFiIPAddress(includeLANFallback: false) ?? ""):\(httpPort)"
        return qrcode_url
    }
    
    func closeServer() {
        syncManager?.closeServer()
        udpManager?.closeServer()
        syncManager = nil
        udpManager = nil
        resetCurrentState()
    }
    
    func syncManagerDidConnectError(error: any Error) {
        updateMessage("服务启动失败，错误原因\(error.localizedDescription)，如果错误原因为端口占用，请关闭App几分钟后再试。")
    }

    func syncManagerDidReceiveRequest(type: SimpleSyncType, needOverlay: Bool, rooms: [LiveModel]) -> SyncRoomImportResponse {
        guard pendingFullImport == nil, activeFullImportID == nil else { return .busy }
        updateSyncState(type: type, needOverlay: needOverlay, rooms: rooms)
        return .accepted
    }

    func syncManagerDidReceiveImport(type: SimpleSyncType, needOverlay: Bool, payload: LANRoomImport) -> SyncRoomImportResponse {
        guard !startSyncTask, activeFullImportID == nil else { return .busy }
        let request = FullRoomImport(type: type, needOverlay: needOverlay, payload: payload)
        message = request.confirmationMessage
        guard request.rooms.canApply(overlay: needOverlay) else { return .noRecognizedRooms }
        pendingFullImport = request
        startSyncTask = true
        return .accepted
    }

    // 新增一个隔离方法来更新消息
    func updateMessage(_ newMessage: String) {
       message = newMessage
    }

    // 新增一个隔离方法来更新同步状态
    func updateSyncState(type: SimpleSyncType, needOverlay: Bool, rooms: [LiveModel]) {
       self.startSyncTask = true
       self.syncType = type
       self.needOverlay = needOverlay
       self.roomList = rooms
       self.message = "收到\(type.description)请求，本次请求\(needOverlay ? "会" : "不会")覆盖你之前的数据。您确认要同步吗？"
    }
}
