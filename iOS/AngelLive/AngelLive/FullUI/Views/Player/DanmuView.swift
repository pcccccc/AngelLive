//
//  DanmuView.swift
//  AngelLive
//
//  Created by pangchong on 10/23/25.
//

import SwiftUI
import UIKit
import AngelLiveCore
import AngelLiveDependencies

nonisolated enum DanmakuPlayerCoordinateSpace: Hashable, Sendable {
    case surface
}

struct DanmakuPlaybackOverlay: View {
    @Environment(RoomInfoViewModel.self) private var viewModel
    @Environment(\.fullUIPlayerIsFullscreen) private var isFullscreen
    @Environment(\.fullUILandscapePlayerLayout) private var landscapeLayout

    let avoidance: DanmakuSmartAvoidanceController?
    let avoidanceInput: DanmakuAvoidanceInput?
    let playerFrame: CGRect
    let controlsShown: Bool

    var body: some View {
        GeometryReader { geometry in
            let settings = viewModel.danmuSettings
            let bottomClearance = landscapeLayout.flatMap { layout in
                controlsShown && !viewModel.isOnDemand
                    ? max(0, layout.bottomControlBand - layout.safeAreaBottom) : nil
            } ?? 0
            let config = areaConfiguration(
                areaIndex: settings.danmuAreaIndex,
                containerHeight: geometry.size.height
            )
            let limit = max(0, geometry.size.height - bottomClearance)
            let bottomAligned = (3...4).contains(settings.danmuAreaIndex)
            let yOffset = bottomAligned ? min(config.yOffset, max(0, limit - config.height)) : config.yOffset
            let height = bottomClearance > 0 ? min(config.height, max(0, limit - yOffset)) : config.height

            DanmuView(
                coordinator: viewModel.danmuCoordinator,
                fontSize: CGFloat(settings.danmuFontSize),
                alpha: settings.danmuAlpha,
                showColorDanmu: settings.showColorDanmu,
                speed: settings.danmuSpeed,
                areaIndex: settings.danmuAreaIndex,
                protectedZones: protectedZones(in: geometry, yOffset: yOffset, height: height)
            )
            .frame(width: geometry.size.width, height: height)
            .position(x: geometry.size.width / 2, y: yOffset + height / 2)
            .clipped()
        }
        // 横向与全屏视频对齐，纵向保留安全区供控制条避让计算。
        .ignoresSafeArea(isFullscreen ? .container : [], edges: .horizontal)
        .allowsHitTesting(false)
    }

    private func protectedZones(in geometry: GeometryProxy, yOffset: CGFloat, height: CGFloat) -> [DanmakuProtectedZone] {
        guard let avoidance, let avoidanceInput else { return [] }
        let zones = avoidance.zones(for: avoidanceInput)
        guard !zones.isEmpty else { return [] }

        let overlayFrame = geometry.frame(in: .named(DanmakuPlayerCoordinateSpace.surface))
        let danmakuRect = CGRect(
            x: overlayFrame.minX - playerFrame.minX,
            y: overlayFrame.minY - playerFrame.minY + yOffset,
            width: geometry.size.width,
            height: height
        )
        return DanmakuVideoGeometry.convertVideoZones(zones, danmakuRectInPlayer: danmakuRect)
    }

    private func areaConfiguration(areaIndex: Int, containerHeight: CGFloat) -> (height: CGFloat, yOffset: CGFloat) {
        let padding: CGFloat = 5
        switch areaIndex {
        case 0:
            return (containerHeight * 0.25, padding)
        case 1:
            return (containerHeight * 0.5, padding)
        case 3:
            return (containerHeight * 0.5, containerHeight * 0.5)
        case 4:
            return (containerHeight * 0.25, containerHeight * 0.75)
        default:
            return (max(0, containerHeight - padding), padding)
        }
    }
}

/// 弹幕视图（飞过屏幕的弹幕效果）
struct DanmuView: UIViewRepresentable {
    var coordinator: Coordinator

    // 弹幕配置
    var fontSize: CGFloat = 16
    var alpha: CGFloat = 1.0
    var showColorDanmu: Bool = true
    var speed: CGFloat = 0.5
    var areaIndex: Int = 2 // 显示区域索引：0=顶部1/4, 1=顶部1/2, 2=全屏, 3=底部1/2, 4=底部1/4
    var protectedZones: [DanmakuProtectedZone] = []

    func makeUIView(context: Context) -> DanmakuContainerView {
        let container = DanmakuContainerView(frame: .zero)
        let view = container.danmakuView
        view.enableCellReusable = true
        view.playingSpeed = Float(speed)
        view.protectedZones = protectedZones
        view.play()
        coordinator.uiView = view

        // 基础配置
        view.trackHeight = fontSize * 1.35
        return container
    }

    func updateUIView(_ container: DanmakuContainerView, context: Context) {
        let uiView = container.danmakuView
        // 更新配置(trackHeight didSet 仅在字号真变化时重算,且只影响新发弹幕)
        uiView.trackHeight = fontSize * 1.35
        uiView.playingSpeed = Float(speed)
        uiView.protectedZones = protectedZones
    }

    func makeCoordinator() -> Coordinator {
        coordinator
    }

    static func dismantleUIView(_ container: DanmakuContainerView, coordinator: Coordinator) {
        if coordinator.uiView === container.danmakuView {
            coordinator.clear()
            coordinator.uiView = nil
        }
    }

    class Coordinator {
        var uiView: DanmakuView?
        private var generation = UUID()

        func setup(view: DanmakuView) {
            self.uiView = view
        }

        /// 发射弹幕。共享工厂负责图文片段取图、局部降级、布局模型和样式。
        @MainActor
        func shoot(_ message: DanmakuDisplayMessage, showColorDanmu: Bool = true, alpha: CGFloat = 1.0, font: CGFloat = 16) {
            guard let uiView else { return }
            if let model = DanmakuDisplayModelFactory.makeImmediateModelIfAvailable(
                for: message, showColorDanmu: showColorDanmu, alpha: alpha, fontSize: font
            ) {
                uiView.shoot(danmaku: model)
                return
            }

            let token = generation
            Task { @MainActor [weak self, weak uiView] in
                let model = await DanmakuDisplayModelFactory.makeModel(
                    for: message,
                    showColorDanmu: showColorDanmu,
                    alpha: alpha,
                    fontSize: font
                )
                guard let self, self.generation == token, let uiView, self.uiView === uiView else { return }
                uiView.shoot(danmaku: model)
            }
        }

        /// 暂停弹幕
        @MainActor
        func pause() {
            uiView?.pause()
        }

        /// 继续弹幕
        @MainActor
        func play() {
            uiView?.play()
        }

        /// 清空弹幕
        @MainActor
        func clear(resumeAfterClear: Bool = false) {
            generation = UUID()
            uiView?.stop()
            if resumeAfterClear { uiView?.play() }
        }
    }
}

/// SwiftUI owns the outer frame; UIKit updates the inner tracks after layout.
final class DanmakuContainerView: UIView {
    let danmakuView = DanmakuView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(danmakuView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard danmakuView.bounds.size != bounds.size else { return }
        danmakuView.frame = CGRect(origin: .zero, size: bounds.size)
        danmakuView.recalculateTracks()
    }
}
