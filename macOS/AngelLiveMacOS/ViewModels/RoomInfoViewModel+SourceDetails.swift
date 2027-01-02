import Foundation
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies

extension LiveModel {
    var directStreamBookmark: StreamBookmark? {
        guard DirectStreamPlatformIdentity.isDirectStream(liveType) else { return nil }
        return StreamBookmarkService.shared.bookmarks.first { $0.id == roomId }
    }

    /// 直链名称来自用户输入。诊断仅记录来源类型和操作，不附带房间或清晰度详情。
    func macPlaybackDiagnosticContext(
        additional: [String: String] = [:],
        details: (LiveModel, [String: String]) -> [String: String] = SupportDiagnosticActionContext.room
    ) -> [String: String] {
        if DirectStreamPlatformIdentity.isDirectStream(liveType) {
            return SupportDiagnosticActionContext.platform(DirectStreamPlatformIdentity.platform, additional: additional)
        }
        return details(self, additional)
    }
}

extension RoomInfoViewModel {
    struct DLNASource {
        let resource: DLNAMediaResource
        let streamFormat: LivePlaybackStreamFormat
    }

    var dlnaCastResource: DLNAMediaResource? {
        guard let source = dlnaSource, currentPlayURL == source.resource.url else { return nil }
        return source.resource
    }

    // Compatibility also depends on time. Recheck expiring URLs at menu/picker entry.
    func revalidateDLNACastResource() {
        guard let source = dlnaSource else { return }
        if CastCompatibilityEvaluator.evaluate(
            url: source.resource.url, streamFormat: source.streamFormat, allowsHeaderDependentSource: true
        ) == .expiredURL {
            dlnaSource = nil
        }
    }

    func makeDLNASource(url: URL, quality: LiveQualityDetail) -> DLNASource? {
        #if APPSTORE
        // The sandboxed target lacks incoming network permission for SSDP responses.
        return nil
        #else
        guard quality.decryption == nil,
              quality.playbackHints?.mediaTransform == nil,
              quality.playbackHints?.requiresCustomSegmentLoader != true else { return nil }
        let plan = RoomPlaybackResolver.resolvePlan(selectedQuality: quality)
        guard plan.audioURL == nil else { return nil }
        guard let resource = try? CastCompatibilityEvaluator.resource(
            url: url,
            title: currentRoom.roomTitle,
            streamFormat: plan.streamFormat,
            isLive: plan.isLive,
            headers: quality.headers,
            userAgent: quality.userAgent,
            allowsHeaderDependentSource: true
        ).get() else { return nil }
        return DLNASource(resource: resource, streamFormat: plan.streamFormat)
        #endif
    }

    func recordAssignedSource(_ quality: LiveQualityDetail, enteringRoom: Bool) {
        guard let args = currentRoomPlayArgs, args.indices.contains(currentCdnIndex) else { return }
        let room = currentRoom
        let cdn = args[currentCdnIndex]
        previewSession.assigned(room, line: cdn, quality: quality)
        playbackDiagnostics.sourceAssigned(
            pluginID: SandboxPluginCatalog.platform(for: room.liveType)?.pluginId ?? room.liveType.rawValue,
            lineID: cdn.cdn, line: currentCdnIndex, quality: currentQualityIndex
        )
        if playbackDiagnosticsSuspended { playbackDiagnostics.interruptStartup() }
        if enteringRoom, SupportDiagnosticContext.operationID != nil {
            SupportDiagnosticsService.shared.recordAction(
                .playbackConfigured,
                context: selectionDiagnosticContext(cdn: cdn, quality: quality, cdnIndex: currentCdnIndex,
                                                    qualityIndex: currentQualityIndex, origin: .automatic)
            )
        }
        BugsnagBootstrap.setLiveContext(platform: room.liveType.rawValue, roomID: room.isHostProvided ? nil : room.roomId)
        BugsnagBootstrap.setPlayerKernel(diagnosticPlayerKernel)
    }

    func selectionDiagnosticContext(
        cdn: LiveQualityModel, quality: LiveQualityDetail,
        cdnIndex: Int, qualityIndex: Int, origin: PlaybackSelectionOrigin
    ) -> [String: String] {
        currentRoom.macPlaybackDiagnosticContext(additional: ["selection": origin.rawValue]) { room, additional in
            SupportDiagnosticActionContext.selection(
                room: room,
                lineIndex: cdnIndex,
                lineName: cdn.displayName ?? cdn.cdn,
                qualityIndex: qualityIndex,
                qualityName: quality.title,
                playerKernel: diagnosticPlayerKernel,
                additional: additional
            )
        }
    }

    private var diagnosticPlayerKernel: String? {
        playerOption?.playerTypes.first.map { String(describing: $0) }
    }

}
