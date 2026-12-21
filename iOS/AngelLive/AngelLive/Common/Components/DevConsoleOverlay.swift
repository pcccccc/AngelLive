//
//  DevConsoleOverlay.swift
//  AngelLive
//
//  Created by pangchong on 2026/4/2.
//
//  iOS 负责独立 UIWindow、可拖拽浮动球和开发者控制台的底部面板。
//

import SwiftUI
import AngelLiveCore
import AngelLiveDiagnosticsUI
import SharedAssets

// MARK: - 管理器：直接添加到 keyWindow 上
// 注:整段代码常驻所有构建,运行时是否真的弹窗由 GeneralSettingModel.globalDeveloperMode 控制,
// 用户不开"开发者模式"就不会创建 overlayWindow,App Store 构建也只是多了未激活的代码。

@MainActor
final class DevConsoleWindowManager {

    static let shared = DevConsoleWindowManager()

    private var overlayWindow: DevConsolePassthroughWindow?
    private var developerModeEnabled = false
    private weak var fullUIWindowContext: FullUIWindowContext?

    private init() {
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.shared,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.developerModeEnabled != UserDefaults.shared.bool(forKey: GeneralSettingModel.globalDeveloperMode) else { return }
                self.syncVisibility()
            }
        }
    }

    func setup(windowContext: FullUIWindowContext?) {
        let sceneChanged = overlayWindow != nil && overlayWindow?.windowScene !== windowContext?.windowScene
        fullUIWindowContext = windowContext
        if sceneChanged {
            hide()
        }
        syncVisibility()
    }

    private func syncVisibility() {
        developerModeEnabled = UserDefaults.shared.bool(forKey: GeneralSettingModel.globalDeveloperMode)
        if developerModeEnabled {
            show()
        } else {
            hide()
        }
    }

    private func show() {
        guard overlayWindow == nil, let scene = fullUIWindowContext?.windowScene else { return }
        let window = DevConsolePassthroughWindow(windowScene: scene)
        window.windowLevel = .alert + 100
        window.backgroundColor = .clear
        window.isHidden = false

        let container = DevConsoleContainerView(frame: window.bounds)
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        let rootVC = DevConsolePassthroughViewController()
        rootVC.view.addSubview(container)
        window.rootViewController = rootVC

        overlayWindow = window
    }

    private func hide() {
        guard let window = overlayWindow else { return }
        if let container = window.rootViewController?.view.subviews.first as? DevConsoleContainerView {
            container.dismissPanel()
        }
        window.isHidden = true
        window.rootViewController = nil
        overlayWindow = nil
    }
}

// MARK: - 透传触摸的 Window 和 ViewController

/// 独立窗口：不在触摸区域内的事件透传到下层窗口
private class DevConsolePassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        // 如果命中的是 rootVC 的 view 本身，说明没有子视图响应，透传
        return hit === rootViewController?.view ? nil : hit
    }
}

/// 根控制器：透明背景，不影响状态栏
private class DevConsolePassthroughViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    // 不影响下层的状态栏样式
    override var prefersStatusBarHidden: Bool { false }
    override var preferredStatusBarStyle: UIStatusBarStyle { .default }
}

// MARK: - 容器视图（透传触摸 + 管理按钮和面板）

private class DevConsoleContainerView: UIView {

    private let floatingButton = UIButton(type: .custom)
    private var buttonCenter: CGPoint = .zero
    private var isPanelOpen = false
    private var lastFullUILayoutFrame: CGRect?
    private var isButtonOnTrailingEdge = false

    private var dimmingView: UIView?
    private var panelHosting: UIHostingController<AnyView>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        setupFloatingButton()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safeFrame = safeAreaLayoutGuide.layoutFrame
        guard safeFrame.width > 0, safeFrame.height > 0,
              safeFrame != lastFullUILayoutFrame else { return }
        lastFullUILayoutFrame = safeFrame
        if buttonCenter == .zero {
            buttonCenter = CGPoint(x: safeFrame.minX + 28 + 4, y: safeFrame.maxY - 80)
        }
        buttonCenter = snapToEdge(buttonCenter, preservingEdge: true)
        floatingButton.center = buttonCenter
        if isPanelOpen {
            panelHosting?.view.frame = fullUIPanelFrame
        }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    private var fullUIPanelFrame: CGRect {
        let safeFrame = safeAreaLayoutGuide.layoutFrame
        let height = safeFrame.height * 0.5
        return CGRect(
            x: safeFrame.minX + 6,
            y: safeFrame.maxY - height,
            width: max(0, safeFrame.width - 12),
            height: height
        )
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for subview in subviews.reversed() where !subview.isHidden && subview.alpha > 0.01 {
            let converted = subview.convert(point, from: self)
            if let hit = subview.hitTest(converted, with: event) {
                return hit
            }
        }
        return nil
    }

    // MARK: - 浮动按钮

    private func setupFloatingButton() {
        let size: CGFloat = 52
        floatingButton.frame = CGRect(x: 0, y: 0, width: size, height: size)
        floatingButton.clipsToBounds = false
        floatingButton.accessibilityLabel = "开发者控制台"

        if #available(iOS 26.0, *) {
            // iOS 26: 使用系统风格，让 Liquid Glass 自动生效
            floatingButton.configuration = {
                var config = UIButton.Configuration.plain()
                config.image = UIImage(
                    systemName: "ladybug.fill",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
                )
                config.baseForegroundColor = .white
                config.background.backgroundColor = .systemRed
                config.cornerStyle = .capsule
                return config
            }()
            floatingButton.layer.cornerRadius = size / 2
            // 阴影
            floatingButton.layer.shadowColor = UIColor.black.cgColor
            floatingButton.layer.shadowOpacity = 0.25
            floatingButton.layer.shadowOffset = CGSize(width: 0, height: 3)
            floatingButton.layer.shadowRadius = 10
        } else {
            // iOS 17-25: 手动渐变 + 阴影
            floatingButton.layer.cornerRadius = size / 2

            let gradient = CAGradientLayer()
            gradient.frame = CGRect(x: 0, y: 0, width: size, height: size)
            gradient.cornerRadius = size / 2
            gradient.colors = [
                UIColor.systemRed.cgColor,
                UIColor.systemRed.withAlphaComponent(0.8).cgColor
            ]
            gradient.startPoint = CGPoint(x: 0, y: 0)
            gradient.endPoint = CGPoint(x: 1, y: 1)
            floatingButton.layer.insertSublayer(gradient, at: 0)

            let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
            floatingButton.setImage(UIImage(systemName: "ladybug.fill", withConfiguration: config), for: .normal)
            floatingButton.tintColor = .white

            floatingButton.layer.shadowColor = UIColor.black.cgColor
            floatingButton.layer.shadowOpacity = 0.3
            floatingButton.layer.shadowOffset = CGSize(width: 0, height: 4)
            floatingButton.layer.shadowRadius = 8
        }

        floatingButton.addTarget(self, action: #selector(buttonTapped), for: .touchUpInside)
        floatingButton.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))

        addSubview(floatingButton)
    }

    // MARK: - 按钮交互

    @objc private func buttonTapped() {
        isPanelOpen ? dismissPanel() : showPanel()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)

        switch gesture.state {
        case .began:
            UIView.animate(withDuration: 0.2, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0.5) {
                self.floatingButton.transform = CGAffineTransform(scaleX: 1.1, y: 1.1)
            }
        case .changed:
            floatingButton.center = CGPoint(
                x: buttonCenter.x + translation.x,
                y: buttonCenter.y + translation.y
            )
        case .ended, .cancelled:
            let raw = CGPoint(
                x: buttonCenter.x + translation.x,
                y: buttonCenter.y + translation.y
            )
            let snapped = snapToEdge(raw)
            isButtonOnTrailingEdge = raw.x >= safeAreaLayoutGuide.layoutFrame.midX
            buttonCenter = snapped
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0.8) {
                self.floatingButton.center = snapped
                self.floatingButton.transform = .identity
            }
        default: break
        }
    }

    private func snapToEdge(_ center: CGPoint, preservingEdge: Bool = false) -> CGPoint {
        let half: CGFloat = 28
        let pad: CGFloat = 4
        let frame = safeAreaLayoutGuide.layoutFrame
        let minX = frame.minX + half + pad
        let maxX = max(minX, frame.maxX - half - pad)
        let minY = frame.minY + half + pad
        let maxY = max(minY, frame.maxY - half - pad)
        let trailing = preservingEdge ? isButtonOnTrailingEdge : center.x >= frame.midX
        return CGPoint(x: trailing ? maxX : minX, y: min(max(center.y, minY), maxY))
    }

    // MARK: - 面板

    func showPanel() {
        guard !isPanelOpen else { return }
        isPanelOpen = true

        UIView.animate(withDuration: 0.2) {
            self.floatingButton.alpha = 0
            self.floatingButton.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        }

        // 遮罩
        let dimming = UIView(frame: bounds)
        dimming.backgroundColor = .black.withAlphaComponent(0.35)
        dimming.alpha = 0
        dimming.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimming.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleDismiss)))
        insertSubview(dimming, belowSubview: floatingButton)
        self.dimmingView = dimming

        let panel = ConsolePanel { [weak self] in self?.dismissPanel() }
        let hosting = UIHostingController(rootView: AnyView(panel.fullUIArcLoadingStyle()))
        hosting.view.backgroundColor = .clear

        let parentVC = findViewController()
        parentVC?.addChild(hosting)
        addSubview(hosting.view)
        hosting.didMove(toParent: parentVC)

        var startFrame = fullUIPanelFrame
        startFrame.origin.y = bounds.maxY
        hosting.view.frame = startFrame
        self.panelHosting = hosting

        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.5) {
            dimming.alpha = 1
            hosting.view.frame = self.fullUIPanelFrame
        }
    }

    @objc private func handleDismiss() {
        dismissPanel()
    }

    func dismissPanel() {
        guard isPanelOpen else { return }
        isPanelOpen = false

        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
            self.dimmingView?.alpha = 0
            self.panelHosting?.view.frame.origin.y = self.bounds.height
        } completion: { _ in
            self.dimmingView?.removeFromSuperview()
            self.dimmingView = nil
            self.panelHosting?.willMove(toParent: nil)
            self.panelHosting?.view.removeFromSuperview()
            self.panelHosting?.removeFromParent()
            self.panelHosting = nil
        }

        UIView.animate(withDuration: 0.35, delay: 0.1, usingSpringWithDamping: 0.7, initialSpringVelocity: 0.8) {
            self.floatingButton.alpha = 1
            self.floatingButton.transform = .identity
        }
    }

    private func findViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let vc = next as? UIViewController { return vc }
            responder = next
        }
        return nil
    }
}

// MARK: - 底部 sheet 外观包装

/// iOS 专有的底部 sheet 外观:顶部把手(可下滑关闭) + ultraThinMaterial 玻璃背景。
private struct ConsolePanel: View {
    let onDismiss: () -> Void

    @State private var dragOffset: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            panelHandle
            DeveloperConsoleView(onClose: onDismiss)
        }
        .modifier(PanelBackgroundModifier())
        .offset(y: max(0, dragOffset))
    }

    private var panelHandle: some View {
        RoundedRectangle(cornerRadius: 2.5)
            .fill(.secondary.opacity(0.5))
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { value in
                        dragOffset = value.translation.height
                    }
                    .onEnded { value in
                        if value.translation.height > 100 || value.predictedEndTranslation.height > 200 {
                            onDismiss()
                        }
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            dragOffset = 0
                        }
                    }
            )
    }
}

/// iOS 26 用 glassEffect,低版本用 ultraThinMaterial。
private struct PanelBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .glassEffect(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 24, y: -6)
        } else {
            content
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 20, y: -5)
        }
    }
}

// MARK: - SwiftUI 入口

struct DevConsoleOverlay: View {
    var body: some View {
        DevConsoleVisibilityObserver()
            .fullUIWindowContext()
    }
}

private struct DevConsoleVisibilityObserver: View {
    @Environment(\.fullUIWindowContext) private var windowContext

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear { updateVisibility() }
            .onChange(of: windowContext?.window) { _, _ in updateVisibility() }
    }

    private func updateVisibility() {
        DevConsoleWindowManager.shared.setup(windowContext: windowContext)
    }
}
