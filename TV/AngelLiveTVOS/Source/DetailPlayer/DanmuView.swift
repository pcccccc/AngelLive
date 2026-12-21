//
//  DanmuView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/1/5.
//

import SwiftUI
import UIKit
import AngelLiveCore

final class TVDanmakuContainerView: UIView {
    let danmakuView = DanmakuView(frame: .zero)
    private var protectedZonesInPlayer: [DanmakuProtectedZone] = []
    private var danmakuOriginInPlayer = CGPoint.zero

    var bottomControlBand: CGFloat = 0 {
        didSet {
            guard bottomControlBand != oldValue else { return }
            danmakuView.clipsToBounds = bottomControlBand > 0
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(danmakuView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        let innerFrame: CGRect
        if let window {
            var safeAreaFrame = window.safeAreaLayoutGuide.layoutFrame
            if bottomControlBand > 0 {
                safeAreaFrame.size.height = max(0, min(safeAreaFrame.maxY, window.bounds.maxY - bottomControlBand)
                                                - safeAreaFrame.minY)
            }
            let safeAreaFrameInContainer = convert(safeAreaFrame, from: window)
            let intersection = bounds.intersection(safeAreaFrameInContainer)
            if intersection.isNull {
                innerFrame = CGRect(x: 0, y: 0, width: bounds.width, height: 0)
            } else {
                innerFrame = CGRect(
                    x: 0,
                    y: intersection.minY,
                    width: bounds.width,
                    height: max(0, intersection.height)
                )
            }
        } else {
            innerFrame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        }

        if danmakuView.frame != innerFrame {
            danmakuView.frame = innerFrame
            danmakuView.recalculateTracks()
            if !protectedZonesInPlayer.isEmpty { updateLocalProtectedZones() }
        }
    }

    func updateProtectedZones(_ zones: [DanmakuProtectedZone], danmakuOriginInPlayer origin: CGPoint) {
        guard zones != protectedZonesInPlayer || origin != danmakuOriginInPlayer else { return }
        protectedZonesInPlayer = zones
        // 外层移动时，窗口安全区在容器内的范围也可能改变。
        if origin != danmakuOriginInPlayer { setNeedsLayout() }
        danmakuOriginInPlayer = origin
        updateLocalProtectedZones()
    }

    private func updateLocalProtectedZones() {
        let innerFrameInPlayer = danmakuView.frame.offsetBy(
            dx: danmakuOriginInPlayer.x,
            dy: danmakuOriginInPlayer.y
        )
        danmakuView.protectedZones = DanmakuVideoGeometry.convertVideoZones(
            protectedZonesInPlayer,
            danmakuRectInPlayer: innerFrameInPlayer
        )
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hitView = super.hitTest(point, with: event)
        return hitView === self ? nil : hitView
    }
}

struct DanmuView: UIViewRepresentable {
    var coordinator: Coordinator
    var height: CGFloat
    var bottomControlBand: CGFloat = 0
    var protectedZonesInPlayer: [DanmakuProtectedZone] = []
    var danmakuOriginInPlayer: CGPoint = .zero
    @Environment(AppState.self) var appViewModel
    @Environment(\.usesFullUI) private var usesFullUI

    func makeUIView(context: Context) -> TVDanmakuContainerView {
        let container = TVDanmakuContainerView(
            frame: .init(x: 0, y: 0, width: 1920, height: height)
        )
        let view = container.danmakuView
        if usesFullUI { view.enableCellReusable = true }
        // 各端统一采用顶部首个安全轨道;此处显式设置以固定 tvOS 行为。
        view.floatingTrackPolicy = .topPriority
        view.playingSpeed = Float(appViewModel.danmuSettingsViewModel.danmuSpeed)
        view.play()
        coordinator.uiView = view
        return container
    }

    func updateUIView(_ uiView: TVDanmakuContainerView, context: Context) {
        uiView.bottomControlBand = bottomControlBand
        if usesFullUI {
            uiView.updateProtectedZones(protectedZonesInPlayer, danmakuOriginInPlayer: danmakuOriginInPlayer)
        }
        let danmakuView = uiView.danmakuView
        danmakuView.paddingTop = 5
        danmakuView.trackHeight = CGFloat(Double(appViewModel.danmuSettingsViewModel.danmuFontSize) * 1.35)
        danmakuView.playingSpeed = Float(appViewModel.danmuSettingsViewModel.danmuSpeed)
        danmakuView.displayArea = 1
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    class Coordinator {
        var uiView: DanmakuView?
        private var generation: UInt = 0

        func invalidatePendingMessages() {
            generation &+= 1
        }

        func setup(view: DanmakuView) {
            self.uiView = view
        }

        /// 发射弹幕。共享工厂负责图文片段取图、局部降级、布局模型和样式。
        @MainActor
        func shoot(_ message: DanmakuDisplayMessage, showColorDanmu: Bool, alpha: CGFloat, font: CGFloat,
                   usesFullUI: Bool) {
            if usesFullUI, let model = DanmakuDisplayModelFactory.makeImmediateModelIfAvailable(
                for: message, showColorDanmu: showColorDanmu, alpha: alpha, fontSize: font
            ) {
                uiView?.shoot(danmaku: model)
                return
            }
            let requestGeneration = generation
            Task { @MainActor [weak self, weak view = uiView] in
                let model = await DanmakuDisplayModelFactory.makeModel(
                    for: message,
                    showColorDanmu: showColorDanmu,
                    alpha: alpha,
                    fontSize: font
                )
                guard let self else { return }
                if usesFullUI {
                    guard generation == requestGeneration, uiView === view else { return }
                }
                uiView?.shoot(danmaku: model)
            }
        }

        func pause() {
            DispatchQueue.main.async {
                self.uiView?.pause()
            }
        }

        func play() {
            DispatchQueue.main.async {
                self.uiView?.play()
            }
        }

        func clear() {
            DispatchQueue.main.async {
                self.uiView?.stop()
            }
        }
    }
}
