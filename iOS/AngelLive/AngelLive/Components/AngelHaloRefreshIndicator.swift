import AngelLiveCore
import SharedAssets
import SwiftUI
import UIKit

/// 外观 2.0 主题色解析：默认主题返回 nil（使用「圣金珊瑚」色板），自定义背景预设/纯色联动生成光环色板。
@MainActor
enum AngelHaloThemeAccent {
    static func current() -> AngelHaloColorRGBA? {
        switch PlatformAppearanceStore.shared.snapshot.globalBackground {
        case .preset(let preset):
            let primary = preset.colors.0
            return AngelHaloColorRGBA(r: primary.red, g: primary.green, b: primary.blue, a: 1.0)
        case .customColor(let hex):
            return AngelHaloColorRGBA(hexString: hex)
        case .defaultAsset, .dominantIconAura, .systemSurface, .customImage:
            return nil
        }
    }
}

/// 非观察式直连桥接器：在 SwiftUI `List`（如 `.large` 大标题 + `.searchable`）中驱动 `AngelHaloRefreshControlDecoration`，
/// 避免 `.refreshable` 结束瞬间修改 `@State` 触发整页 `List` 重建并与 `UIRefreshControl.endRefreshing()` 动画冲突。
@MainActor
final class AngelHaloRefreshBridge {
    private(set) var isRefreshing: Bool = false
    private(set) var isCompleting: Bool = false
    fileprivate weak var probe: AngelHaloRefreshProbeView?

    func beginRefreshing() {
        isRefreshing = true
        isCompleting = false
        probe?.syncFromBridge(self)
    }

    func willComplete() {
        isCompleting = true
        probe?.syncFromBridge(self)
    }

    func endRefreshing() {
        isCompleting = false
        isRefreshing = false
        probe?.syncFromBridge(self)
    }
}

/// 放在 SwiftUI `ScrollView` / `List` 内容内部的零尺寸探针：
/// - 将纯 UIKit 120Hz `AngelHaloRefreshControlDecoration` 挂载到系统原生 `UIRefreshControl` 槽位；
/// - 100% 保留系统 `.refreshable`、`.large` 大标题折叠与 `.searchable` 行为，不重写页面结构。
struct AngelHaloRefreshIndicator: UIViewRepresentable {
    let isRefreshing: Bool
    var isCompleting: Bool = false
    var bridge: AngelHaloRefreshBridge? = nil
    var overBrightContent: Bool = false
    var verticalOffset: CGFloat = 0
    var hasNewlyLiveProvider: (() -> Bool)? = nil

    func makeUIView(context: Context) -> AngelHaloRefreshProbeView {
        AngelHaloRefreshProbeView()
    }

    func updateUIView(_ view: AngelHaloRefreshProbeView, context: Context) {
        view.bridge = bridge
        if let bridge {
            bridge.probe = view
            view.isRefreshing = bridge.isRefreshing
            view.isCompleting = bridge.isCompleting
        } else {
            view.isRefreshing = isRefreshing
            view.isCompleting = isCompleting
        }
        view.overBrightContent = overBrightContent
        view.verticalOffset = verticalOffset
        view.hasNewlyLiveProvider = hasNewlyLiveProvider
        view.reconcile()
    }

    static func dismantleUIView(_ view: AngelHaloRefreshProbeView, coordinator: ()) {
        view.detach()
    }
}

@MainActor
final class AngelHaloRefreshProbeView: UIView {
    weak var bridge: AngelHaloRefreshBridge?
    var isRefreshing: Bool?
    var isCompleting: Bool = false

    func syncFromBridge(_ bridge: AngelHaloRefreshBridge) {
        isRefreshing = bridge.isRefreshing
        isCompleting = bridge.isCompleting
        reconcile()
    }
    var overBrightContent: Bool = false {
        didSet { decoration.overBrightContent = overBrightContent }
    }
    var verticalOffset: CGFloat = 0 {
        didSet { decoration.verticalOffset = verticalOffset }
    }
    var hasNewlyLiveProvider: (() -> Bool)? {
        didSet { decoration.hasNewlyLiveProvider = hasNewlyLiveProvider }
    }

    private let decoration = AngelHaloRefreshControlDecoration()
    private var lastCompleting = false
    private weak var observedScrollView: UIScrollView?
    private var refreshControlObservation: NSKeyValueObservation?
    private var attachmentTask: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        decoration.themeAccentProvider = { AngelHaloThemeAccent.current() }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppearanceChange),
            name: .platformAppearanceDidChange,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        detach()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            detach()
            return
        }
        reconcile()
        // SwiftUI 可能在视图挂载后的下一个 layout 事务才挂上 UIRefreshControl。
        attachmentTask?.cancel()
        attachmentTask = Task { @MainActor [weak self] in
            for delay in [0, 50, 150] {
                if delay > 0 {
                    try? await Task.sleep(for: .milliseconds(delay))
                }
                guard !Task.isCancelled else { return }
                self?.reconcile()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reconcile()
    }

    @objc private func handleAppearanceChange() {
        decoration.haloView.setNeedsDisplay()
    }

    func reconcile() {
        guard let isRefreshing, window != nil else {
            detach()
            return
        }
        guard let scrollView = enclosingScrollView() else { return }
        if observedScrollView !== scrollView {
            refreshControlObservation = nil
            decoration.detach()
            observedScrollView = scrollView
            refreshControlObservation = scrollView.observe(\.refreshControl, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.reconcile() }
            }
        }
        decoration.overBrightContent = overBrightContent
        decoration.verticalOffset = verticalOffset
        decoration.hasNewlyLiveProvider = hasNewlyLiveProvider
        if let control = scrollView.refreshControl {
            decoration.attach(to: control, in: scrollView, isRefreshing: isRefreshing && !isCompleting)
            if isCompleting && !lastCompleting {
                let newlyLive = hasNewlyLiveProvider?() ?? false
                decoration.notifyRefreshFinished(hasNewlyLiveRooms: newlyLive)
            }
            lastCompleting = isCompleting
        } else {
            lastCompleting = false
            decoration.detach()
        }
    }

    func detach() {
        attachmentTask?.cancel()
        attachmentTask = nil
        refreshControlObservation = nil
        observedScrollView = nil
        if bridge?.probe === self {
            bridge?.probe = nil
        }
        decoration.detach()
    }

    private func enclosingScrollView() -> UIScrollView? {
        var candidate = superview
        while let view = candidate {
            if let scrollView = view as? UIScrollView {
                return scrollView
            }
            candidate = view.superview
        }
        return nil
    }
}
