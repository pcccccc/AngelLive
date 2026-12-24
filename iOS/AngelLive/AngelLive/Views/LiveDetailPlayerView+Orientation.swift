import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

extension LiveDetailPlayerView {
    private var restingPhoneOrientationMask: UIInterfaceOrientationMask {
        switch streamOrientation {
        case .landscape: .landscape
        case .portrait: .portrait
        case nil: usesVerticalMode ? .portrait : .allButUpsideDown
        }
    }

    func applyEntryOrientation() {
        guard usesPhoneOrientationPolicy else { return }
        orientationRequestID = nil
        let mask = restingPhoneOrientationMask
        KSOptions.supportedInterfaceOrientations = mask
        windowContext?.hostViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if streamOrientation != nil {
            windowContext?.window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            windowContext?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        }
    }

    /// iPhone 回前台后保留横屏全屏:临时锁定横屏发起几何更新,完成后恢复自由旋转,
    /// 这样既保留用户主动横屏,又允许之后旋转/双击切回竖屏。
    func reassertLandscapeOrientation() {
        requestPhoneOrientation(.landscape)
    }

    func requestPhoneOrientation(_ orientation: UIInterfaceOrientationMask) {
        guard usesPhoneOrientationPolicy else { return }
        KSOptions.supportedInterfaceOrientations = orientation
        guard let windowScene = windowContext?.windowScene else { return }
        let requestID = UUID()
        orientationRequestID = requestID
        // 先通知 ViewController 刷新支持的方向
        if let rootVC = windowContext?.hostViewController {
            rootVC.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        // 延迟到下一个 run loop,确保 VC 已刷新支持的方向
        DispatchQueue.main.async {
            guard orientationRequestID == requestID else { return }
            let geometryPreferences = UIWindowScene.GeometryPreferences.iOS(
                interfaceOrientations: orientation
            )
            windowScene.requestGeometryUpdate(geometryPreferences) { @Sendable error in
                Logger.warning("[PlayerFlow] 方向更新失败: \(error.localizedDescription)", category: .player)
            }
            // 旋转完成后恢复该房间应有的方向策略，避免覆盖竖屏锁或已声明方向
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard orientationRequestID == requestID else { return }
                orientationRequestID = nil
                KSOptions.supportedInterfaceOrientations = restingPhoneOrientationMask
                if let rootVC = windowContext?.hostViewController {
                    rootVC.setNeedsUpdateOfSupportedInterfaceOrientations()
                }
            }
        }
    }

    func restorePortraitOrientationOnExit() {
        // iPhone 返回时强制竖屏
        if usesPhoneOrientationPolicy {
            // 设置支持的方向为竖屏
            KSOptions.supportedInterfaceOrientations = .portrait

            guard let windowScene = windowContext?.windowScene else {
                return
            }

            // 先通知 ViewController 刷新支持的方向
            if let rootVC = windowContext?.hostViewController {
                rootVC.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            guard windowScene.interfaceOrientation != .portrait else { return }
            DispatchQueue.main.async {
                let geometryPreferences = UIWindowScene.GeometryPreferences.iOS(
                    interfaceOrientations: .portrait
                )
                // UIKit 可能在后台调用失败回调；日志闭包不继承 MainActor。
                windowScene.requestGeometryUpdate(geometryPreferences) { @Sendable error in
                    Logger.error("[PlayerFlow] 强制竖屏失败: \(error.localizedDescription)", category: .player)
                }
            }
        }
    }
}
