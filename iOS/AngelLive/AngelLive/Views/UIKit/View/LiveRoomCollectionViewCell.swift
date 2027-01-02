//
//  LiveRoomCollectionViewCell.swift
//  AngelLive
//
//  Created by pangchong on 10/21/25.
//

import UIKit
import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies

class LiveRoomCollectionViewCell: UICollectionViewCell {
    static let reuseIdentifier = "LiveRoomCollectionViewCell"

    private enum Style: Equatable {
        case live(ObjectIdentifier, ObjectIdentifier?, Namespace.ID?, LiveCheckMode, Bool, String?, CGFloat?)
        case poster(Bool, Namespace.ID?, Bool, OnDemandFavoriteProgressSummary?)
    }

    @Observable fileprivate final class Presentation {
        var content = AnyView(EmptyView())
        var viewport = PlaylistCellViewport()
    }

    private struct CardHost: View {
        let presentation: Presentation

        var body: some View {
            presentation.content.arcLoadingStyle().playlistCellViewport(presentation.viewport)
        }
    }

    private let presentation = Presentation()
    override func prepareForReuse() {
        super.prepareForReuse()
        updatePreview(in: nil)
    }

    func updatePreview(in list: UICollectionView?, moving: Bool = false) {
        guard lastRoom?.playlistChannel != nil else { return }
        let next: PlaylistCellViewport
        if let list, !moving, !list.isDragging, !list.isDecelerating {
            let bounds = list.bounds.inset(by: list.adjustedContentInset)
            let clip = list.window.map { list.convert($0.bounds, from: $0).intersection(bounds) } ?? bounds
            next = PlaylistCellViewport(frame: convert(self.bounds, to: list), viewport: clip)
        } else {
            next = .init()
        }
        if presentation.viewport != next { presentation.viewport = next }
    }

    private var hostingController: UIHostingController<CardHost>?
    private var lastRoom: LiveModel?
    private var lastStyle: Style?
    private var onDelete: (() -> Void)?

    private func needsUpdate(_ room: LiveModel, style: Style) -> Bool {
        let poster: Bool
        if case .poster = style { poster = true } else { poster = false }
        guard lastStyle != style || lastRoom?.matchesCardDisplay(room, poster: poster) != true else { return false }
        onDelete = nil
        if lastRoom?.playlistChannel != room.playlistChannel { presentation.viewport = .init() }
        lastRoom = room
        lastStyle = style
        return true
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        contentView.backgroundColor = .clear
        backgroundColor = .clear
    }

    func configurePoster(_ room: LiveModel, metrics: PosterGridMetrics, namespace: Namespace.ID?,
                         showsSource: Bool = false, progress: OnDemandFavoriteProgressSummary? = nil) {
        guard needsUpdate(room, style: .poster(metrics.compact, namespace, showsSource, progress)) else { return }
        let poster = PosterCardView(room: room, compact: metrics.compact, namespace: namespace,
                                    showsSource: showsSource, progress: progress, loadsProgress: !showsSource)
            .id(room.id)
            .frame(maxHeight: .infinity, alignment: .top)
        applyRootView(AnyView(poster))
    }

    /// 仅复用房间卡片外观，点击统一交给 UICollectionViewDelegate。
    func configureForSelection(
        with room: LiveModel,
        favoriteModel: AppFavoriteModel,
        liveCheckMode: LiveCheckMode = .local,
        showsCoverBadge: Bool = false,
        cardWidth: CGFloat? = nil
    ) {
        guard needsUpdate(room, style: .live(ObjectIdentifier(favoriteModel), nil, nil, liveCheckMode,
                                             showsCoverBadge, nil, cardWidth)) else { return }
        var roomCard = LiveRoomCard(
            room: room,
            referenceWidth: cardWidth,
            liveCheckMode: liveCheckMode,
            showsCoverBadge: showsCoverBadge
        )
        roomCard.disableTapGesture = true
        applyRootView(AnyView(roomCard.environment(favoriteModel)))
    }

    /// 配置 cell（带外部导航状态和命名空间，用于解决 PiP 导航状态丢失问题）
    /// cell-based 场景:SwiftUI 只渲染视觉,tap 由 UICollectionView.didSelectItemAt 接管
    func configure(
        with room: LiveModel,
        favoriteModel: AppFavoriteModel,
        navigationState: LiveRoomNavigationState,
        namespace: Namespace.ID,
        liveCheckMode: LiveCheckMode = .local,
        onDelete: (() -> Void)? = nil,
        showsCoverBadge: Bool = false,
        subtitle: String? = nil,
        cardWidth: CGFloat? = nil
    ) {
        let style = Style.live(ObjectIdentifier(favoriteModel), ObjectIdentifier(navigationState), namespace,
                               liveCheckMode, showsCoverBadge, subtitle, cardWidth)
        let changed = needsUpdate(room, style: style)
        self.onDelete = onDelete
        guard changed else { return }
        var roomCard = LiveRoomCard(
            room: room,
            referenceWidth: cardWidth,
            liveCheckMode: liveCheckMode,
            showsCoverBadge: showsCoverBadge,
            subtitle: subtitle
        )
        roomCard.onDelete = { [weak self] in self?.onDelete?() }
        roomCard.disableTapGesture = true
        let cardView = roomCard
            .environment(favoriteModel)
            .environment(\.liveRoomNavigationState, navigationState)
            .environment(\.roomTransitionNamespace, namespace)
        // UIKit 列表代理同时处理点击和长按菜单，内容层不拦截触摸。
        applyRootView(AnyView(cardView))
    }

    /// 复用已有 UIHostingController，避免滚动时反复创建/销毁的开销
    private func applyRootView(_ content: AnyView) {
        presentation.content = content
        if hostingController == nil {
            let hosting = UIHostingController(rootView: CardHost(presentation: presentation))
            // Collection view 已处理安全区，避免右侧 cell 再次扣除 trailing inset。
            hosting.safeAreaRegions = []
            hosting.view.backgroundColor = .clear
            hosting.view.translatesAutoresizingMaskIntoConstraints = false
            hosting.view.isUserInteractionEnabled = false
            contentView.addSubview(hosting.view)
            NSLayoutConstraint.activate([
                hosting.view.topAnchor.constraint(equalTo: contentView.topAnchor),
                hosting.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                hosting.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                hosting.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
            hostingController = hosting
        }
    }

    /// 把 cell 内部的 UIHostingController 作为子 VC 挂到指定 parent。
    /// 仅首次需要(parent 不变时是 no-op)。
    /// 这是 iOS 上 SwiftUI Button gesture state machine 正常工作的前提:
    /// 没有 parent VC 时,UIHostingController 拿不到完整的 responder chain,iOS 上 tap 会经常被吞,
    /// 但 macOS Catalyst 不依赖这条 chain 做 hit-test,所以表现不出问题。
    func attachHostingController(to parent: UIViewController) {
        guard let hosting = hostingController else { return }
        if hosting.parent === parent { return }
        if hosting.parent != nil {
            hosting.willMove(toParent: nil)
            hosting.removeFromParent()
        }
        parent.addChild(hosting)
        hosting.didMove(toParent: parent)
    }
}

extension UIScrollView {
    func updatePlaylistPreviews(moving: Bool = false) {
        guard let list = self as? UICollectionView else { return }
        for case let cell as LiveRoomCollectionViewCell in list.visibleCells {
            cell.updatePreview(in: list, moving: moving)
        }
    }
}
