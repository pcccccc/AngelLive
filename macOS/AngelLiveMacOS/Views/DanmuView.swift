//
//  DanmuView.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/12/25.
//  Supported by AI助手Claude
//

import SwiftUI
import AppKit
import Combine
import AngelLiveCore

/// macOS 平台弹幕承载视图，基于 DanmakuKit 的 NSView 封装
struct DanmuView: NSViewRepresentable {
    var coordinator: Coordinator
    let usesBitmapRendering: Bool
    var size: CGSize
    var fontSize: CGFloat
    var speed: CGFloat
    var paddingTop: CGFloat
    var paddingBottom: CGFloat
    var protectedZones: [DanmakuProtectedZone] = []

    func makeNSView(context: Context) -> DanmakuView {
        let view = DanmakuView(frame: CGRect(origin: .zero, size: size))
        view.usesBitmapRendering = usesBitmapRendering
        view.danmakuBackgroundColor = .clear
        view.playingSpeed = Float(speed)
        // 轨道高度 = 文字实际高度 + padding，约为 fontSize * 1.2 + 12
        view.trackHeight = fontSize * 1.2 + 12
        view.paddingTop = paddingTop
        view.paddingBottom = paddingBottom
        if usesBitmapRendering {
            view.enableCellReusable = true
            context.coordinator.trackSize = size
            view.protectedZones = protectedZones
        }
        view.layer?.masksToBounds = true
        view.play()
        coordinator.attach(view: view)
        return view
    }

    func updateNSView(_ nsView: DanmakuView, context: Context) {
        if nsView.usesBitmapRendering != usesBitmapRendering {
            nsView.usesBitmapRendering = usesBitmapRendering
            nsView.enableCellReusable = usesBitmapRendering
            if !usesBitmapRendering {
                context.coordinator.cancelResize()
                nsView.protectedZones = []
            }
        }
        // §6.1 切字号:仅当 frame 真变化(窗口尺寸变)时才重算轨道;trackHeight/padding 各自 didSet 已在真变化时重算
        let newFrame = CGRect(origin: .zero, size: size)
        if usesBitmapRendering {
            if nsView.frame != newFrame { nsView.frame = newFrame }
        } else if nsView.frame != newFrame {
            nsView.frame = newFrame
            nsView.recalculateTracks()
        }
        nsView.danmakuBackgroundColor = .clear
        nsView.playingSpeed = Float(speed)
        // 轨道高度 = 文字实际高度 + padding，约为 fontSize * 1.2 + 12
        nsView.trackHeight = fontSize * 1.2 + 12
        nsView.paddingTop = paddingTop
        nsView.paddingBottom = paddingBottom
        if usesBitmapRendering {
            context.coordinator.updateTracks(for: nsView, zones: protectedZones)
        }
        nsView.layer?.masksToBounds = true
        if nsView.status != .play {
            nsView.play()
        }
        coordinator.attach(view: nsView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    static func dismantleNSView(_ nsView: DanmakuView, coordinator: Coordinator) {
        if nsView.usesBitmapRendering { coordinator.cancelResize() }
    }

    final class Coordinator {
        private weak var view: DanmakuView?
        @MainActor private var roomGeneration = UUID()

        // Resize observation belongs to this representable, not the room's longer-lived message queue.
        fileprivate var trackSize: CGSize?
        private weak var resizingWindow: NSWindow?
        private var resizeEnd: AnyCancellable?
        private var pendingZones: [DanmakuProtectedZone] = []

        fileprivate func updateTracks(for view: DanmakuView, zones: [DanmakuProtectedZone]) {
            guard let window = view.window, window.inLiveResize else {
                if resizeEnd != nil { cancelResize() }
                applyTracks(to: view, zones: zones)
                return
            }
            // During resize the old zones briefly become empty while video geometry catches up.
            pendingZones = zones
            guard resizingWindow !== window else { return }
            resizingWindow = window
            resizeEnd = NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification, object: window)
                .first()
                .sink { [weak self, weak view, weak window] _ in
                    guard let self else { return }
                    defer { cancelResize() }
                    guard let view, let window, view.window === window, view.usesBitmapRendering else { return }
                    applyTracks(to: view, zones: pendingZones)
                }
        }

        fileprivate func cancelResize() {
            resizeEnd = nil
            resizingWindow = nil
            pendingZones = []
        }

        private func applyTracks(to view: DanmakuView, zones: [DanmakuProtectedZone]) {
            // DanmakuView recalculates on this transition when margins are present.
            let zonesChangeTracks = view.protectedZones.isEmpty != zones.isEmpty
                && (view.paddingTop != 0 || view.paddingBottom != 0)
            view.protectedZones = zones
            guard trackSize != view.bounds.size else { return }
            trackSize = view.bounds.size
            if !zonesChangeTracks { view.recalculateTracks() }
        }

        func attach(view: DanmakuView) {
            self.view = view
        }

        /// 发射弹幕。共享工厂负责图文片段取图、局部降级、布局模型和样式。
        @MainActor
        func shoot(_ message: DanmakuDisplayMessage, showColorDanmu: Bool, alpha: CGFloat, font: CGFloat) {
            if let view, view.usesBitmapRendering,
               let model = DanmakuDisplayModelFactory.makeImmediateModelIfAvailable(
                   for: message, showColorDanmu: showColorDanmu, alpha: alpha, fontSize: font
               ) {
                view.shoot(danmaku: model)
                return
            }
            let generation = roomGeneration
            Task { @MainActor [weak self] in
                let model = await DanmakuDisplayModelFactory.makeModel(
                    for: message,
                    showColorDanmu: showColorDanmu,
                    alpha: alpha,
                    fontSize: font
                )
                guard let self, self.roomGeneration == generation else { return }
                self.view?.shoot(danmaku: model)
            }
        }

        /// 换台时同步清空当前画面，并使仍在准备图文内容的旧房间消息失效。
        @MainActor
        func resetForRoomSwitch(showDanmu: Bool) {
            roomGeneration = UUID()
            view?.stop()
            if showDanmu { view?.play() }
        }

        func play() {
            DispatchQueue.main.async { [weak self] in
                self?.view?.play()
            }
        }

        func pause() {
            DispatchQueue.main.async { [weak self] in
                self?.view?.pause()
            }
        }

        func clear() {
            DispatchQueue.main.async { [weak self] in
                self?.view?.stop()
            }
        }

        /// 更新弹幕视图的配置，避免等待 SwiftUI 重新创建视图
        func applyConfiguration(speed: CGFloat, font: CGFloat, paddingTop: CGFloat, paddingBottom: CGFloat) {
            DispatchQueue.main.async { [weak self] in
                guard let view = self?.view else { return }
                view.playingSpeed = Float(speed)
                // §6.1 切字号:trackHeight/padding didSet 仅在真变化时重算,只影响新弹幕,不扰动在飞
                view.trackHeight = font * 1.2 + 12
                view.paddingTop = paddingTop
                view.paddingBottom = paddingBottom
                if view.status != .play {
                    view.play()
                }
            }
        }
    }
}
