import UIKit
import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies

private enum FavoriteSectionLayout {
    static let headerHeight = FavoritePosterHeaderMetrics.liveHeaderHeight
    // 标题与卡片之间的留白已计入分组头。
    static let topInset: CGFloat = 0
    static let bottomInset: CGFloat = 24
}

extension FavoriteListViewController {
    // MARK: - Compositional Layout

    func isLiveSection(at index: Int) -> Bool {
        guard content.sections.indices.contains(index) else { return false }
        return content.sections[index] == .status(LiveState.live.rawValue)
    }

    func layoutConfiguration() -> UICollectionViewCompositionalLayoutConfiguration {
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        if hasCategories {
            let header = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                   heightDimension: .estimated(headerLayout.height())),
                elementKind: FavoriteCategorySwitcher.kind, alignment: .top
            )
            header.pinToVisibleBounds = false
            configuration.boundarySupplementaryItems = [header]
        }
        return configuration
    }

    func createCompositionalLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout(sectionProvider: { [weak self] sectionIndex, environment in
            guard let self else { return nil }
            if self.content.rooms.isEmpty {
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(320))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
                return NSCollectionLayoutSection(group: group)
            }
            let usesGrid = self.usesPosters || self.isLiveSection(at: sectionIndex)
            let metrics = LiveRoomGridMetrics(
                containerWidth: environment.container.effectiveContentSize.width,
                traitCollection: environment.traitCollection,
                usesPosters: self.usesPosters
            )
            let section: NSCollectionLayoutSection
            if usesGrid {
                guard let grid = metrics.gridSection(
                    compatibleWith: environment.traitCollection,
                    topInset: self.usesPosters ? self.headerLayout.posterTopInset : FavoriteSectionLayout.topInset,
                    bottomInset: FavoriteSectionLayout.bottomInset
                ) else { return nil }
                section = grid
            } else {
                let size = metrics.itemSize(compatibleWith: environment.traitCollection, horizontalRail: true)
                guard size.width > 0 else { return nil }
                let itemSize = NSCollectionLayoutSize(widthDimension: .absolute(size.width), heightDimension: .absolute(size.height))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: itemSize, subitems: [NSCollectionLayoutItem(layoutSize: itemSize)])
                section = NSCollectionLayoutSection(group: group)
                section.orthogonalScrollingBehavior = .continuous
                section.interGroupSpacing = metrics.interitemSpacing
                section.contentInsets = .init(top: FavoriteSectionLayout.topInset, leading: metrics.horizontalPadding,
                                              bottom: FavoriteSectionLayout.bottomInset, trailing: metrics.horizontalPadding)
            }
            if self.usesPosters { return section }
            let headerSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1),
                heightDimension: .absolute(FavoriteSectionLayout.headerHeight)
            )
            section.boundarySupplementaryItems = [
                NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: headerSize, elementKind: UICollectionView.elementKindSectionHeader, alignment: .top
                )
            ]
            return section
        }, configuration: layoutConfiguration())
    }
}

// MARK: - UICollectionViewDelegate

extension FavoriteListViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        (cell as? LiveRoomCollectionViewCell)?.updatePreview(in: collectionView)
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        (cell as? LiveRoomCollectionViewCell)?.updatePreview(in: nil)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { scrollView.updatePlaylistPreviews(moving: true) }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !scrollView.isDragging && !scrollView.isDecelerating { scrollView.updatePlaylistPreviews() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollView.updatePlaylistPreviews() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { scrollView.updatePlaylistPreviews() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { scrollView.updatePlaylistPreviews() }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        defer { collectionView.deselectItem(at: indexPath, animated: true) }
        guard let room = room(at: indexPath) else { return }
        if usesPosters {
            guard PlatformHostBehavior.isOnDemand(room.liveType) else {
                let menu = RoomOriginalLinkMenu(displayScale: collectionView.traitCollection.displayScale)
                toastPresenter?(menu.toast(.circleAlert, message: "当前来源不可用，请检查来源配置"))
                return
            }
            navigationState.navigate(to: room)
            return
        }
        // mode = .local:用本地 liveState 判断
        // liveState 为 nil 或非 close 视为在播
        let isLive: Bool = {
            guard let raw = room.liveState, let state = LiveState(rawValue: raw) else { return true }
            return state != .close
        }()
        if room.isDirectStreamRoom || isLive || VodRouting.declaresVod(room) || ShortDramaRouting.isShortDrama(room)
            || PlatformHostBehavior.isPlayableRoom(room) {
            navigationState.navigate(to: room)
        } else {
            let alert = UIAlertController(title: "主播已下播", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好的", style: .default))
            present(alert, animated: true)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let menu = RoomOriginalLinkMenu(displayScale: collectionView.traitCollection.displayScale)
        guard let room = room(at: indexPath) else { return nil }
        let viewModel = self.viewModel

        return menu.configuration(for: room, toastPresenter: toastPresenter) { [weak self] in
            let refreshStatus = UIAction(
                title: "刷新直播状态",
                image: menu.actionImage(.rotateCw)
            ) { [weak self] _ in
                let toastPresenter = self?.toastPresenter
                Task { @MainActor in
                    let result = await viewModel.refreshRoom(room)
                    if result.succeeded {
                        let statusText = result.updatedRoom.liveState == LiveState.live.rawValue ? "正在直播" : "暂未开播"
                        toastPresenter?(menu.toast(.circleCheck, message: "状态已更新：\(statusText)"))
                    } else {
                        toastPresenter?(menu.toast(.circleAlert, message: "刷新直播状态失败"))
                    }
                }
            }
            let unfavorite = UIAction(
                title: "取消收藏",
                image: menu.actionImage(.heart),
                attributes: .destructive
            ) { [weak self] _ in
                let toastPresenter = self?.toastPresenter
                Task { @MainActor in
                    do {
                        try await viewModel.removeFavoriteRoom(room: room)
                        toastPresenter?(menu.toast(.heart, message: "已取消收藏"))
                    } catch {
                        let detail = FavoriteService.formatErrorCode(error: error)
                        toastPresenter?(menu.toast(.circleAlert, message: "取消收藏失败:\(detail)"))
                        Logger.warning("取消收藏失败: \(error)", category: .favorite)
                    }
                }
            }
            if self?.usesPosters == true { return [unfavorite] }
            return menu.addingDirectStreamActions(to: [refreshStatus, unfavorite], for: room, presenter: self, toast: self?.toastPresenter)
        }
    }
}

// MARK: - Section Header View

class FavoriteSectionHeaderView: UICollectionReusableView {
    static let reuseIdentifier = "FavoriteSectionHeaderView"
    private typealias Metrics = FavoritePosterHeaderMetrics

    enum TrailingMode {
        case none
        case relativeTime(text: String, isStale: Bool, isRefreshing: Bool, onRefreshAll: () -> Void)
        case platformRefresh(relativeText: String?, isRefreshing: Bool, onRefreshPlatform: () -> Void)
    }

    private let statusDot: UIView = {
        let view = UIView()
        view.layer.cornerRadius = Metrics.liveDotDiameter / 2
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: Metrics.liveTitleSize, weight: .semibold)
        label.textColor = .label
        label.accessibilityTraits.insert(.header)
        return label
    }()

    private let countLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: Metrics.liveCountSize, weight: .medium)
        label.textColor = .secondaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let trailingStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = Metrics.liveSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let relativeTimeLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: Metrics.liveTimeSize, weight: .regular)
        label.textColor = .tertiaryLabel
        label.isHidden = true
        return label
    }()

    private lazy var trailingActionButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .tertiaryLabel
        configuration.contentInsets = .zero
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: Metrics.liveTimeSize, weight: .regular)
            return outgoing
        }
        let button = UIButton(configuration: configuration)
        button.contentHorizontalAlignment = .trailing
        button.isHidden = true
        button.addTarget(self, action: #selector(handleTrailingAction), for: .touchUpInside)
        return button
    }()

    private let trailingSpinner: UIActivityIndicatorView = {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        return spinner
    }()

    private var trailingAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        trailingAction = nil
        relativeTimeLabel.isHidden = true
        trailingActionButton.isHidden = true
        trailingSpinner.stopAnimating()
    }

    private func setupUI() {
        let titleStack = UIStackView(arrangedSubviews: [statusDot, titleLabel])
        titleStack.alignment = .center
        titleStack.spacing = Metrics.liveSpacing
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleStack)
        addSubview(countLabel)
        addSubview(trailingStack)
        trailingStack.addArrangedSubview(relativeTimeLabel)
        trailingStack.addArrangedSubview(trailingActionButton)
        trailingStack.addArrangedSubview(trailingSpinner)

        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        // UIStackView 会给隐藏的子视图添加零宽约束。
        let dotWidth = statusDot.widthAnchor.constraint(equalToConstant: Metrics.liveDotDiameter)
        let buttonWidth = trailingActionButton.widthAnchor.constraint(greaterThanOrEqualToConstant: Metrics.hitHeight)
        dotWidth.priority = .defaultHigh
        buttonWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            dotWidth,
            statusDot.heightAnchor.constraint(equalToConstant: Metrics.liveDotDiameter),
            titleStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleStack.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.liveHeaderTop),
            titleStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.liveHeaderBottom),
            countLabel.leadingAnchor.constraint(equalTo: titleStack.trailingAnchor, constant: Metrics.liveSpacing),
            countLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            buttonWidth,
            trailingActionButton.heightAnchor.constraint(equalToConstant: Metrics.hitHeight),
            trailingStack.leadingAnchor.constraint(greaterThanOrEqualTo: countLabel.trailingAnchor, constant: Metrics.liveSpacing),
            trailingStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            trailingStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @objc private func handleTrailingAction() {
        trailingAction?()
    }

    func configure(title: String, count: Int, trailingMode: TrailingMode = .none) {
        titleLabel.text = title
        countLabel.text = "\(count)"

        statusDot.backgroundColor = title == "正在直播" ? .systemGreen : .tertiaryLabel

        trailingAction = nil
        relativeTimeLabel.isHidden = true
        trailingActionButton.isHidden = true
        trailingSpinner.stopAnimating()

        switch trailingMode {
        case .none:
            statusDot.isHidden = false
        case let .relativeTime(text, isStale, isRefreshing, onRefreshAll):
            statusDot.isHidden = false
            if isRefreshing {
                relativeTimeLabel.text = "刷新中"
                relativeTimeLabel.isHidden = false
            } else if isStale {
                trailingAction = onRefreshAll
                var configuration = trailingActionButton.configuration ?? .plain()
                configuration.title = "\(text) ↻"
                trailingActionButton.configuration = configuration
                trailingActionButton.accessibilityLabel = "上次刷新 \(text)，轻点刷新收藏"
                trailingActionButton.isHidden = false
            } else {
                relativeTimeLabel.text = text
                relativeTimeLabel.isHidden = false
            }
        case let .platformRefresh(relativeText, isRefreshing, onRefreshPlatform):
            statusDot.isHidden = true
            if let relativeText {
                relativeTimeLabel.text = relativeText
                relativeTimeLabel.isHidden = false
            }
            if isRefreshing {
                trailingSpinner.startAnimating()
            } else {
                trailingAction = onRefreshPlatform
                var configuration = trailingActionButton.configuration ?? .plain()
                configuration.title = "刷新本平台"
                trailingActionButton.configuration = configuration
                trailingActionButton.accessibilityLabel = "刷新\(title)"
                trailingActionButton.isHidden = false
            }
        }
    }
}

// MARK: - Skeleton View

struct FavoriteSkeletonView: View {
    let metrics: LiveRoomGridMetrics
    let traits: UITraitCollection
    let groupsByPlatform: Bool
    let posterTopInset: CGFloat

    var body: some View {
        if let poster = metrics.poster {
            poster.skeletonRows().padding(.top, posterTopInset)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在加载")
        } else {
            VStack(spacing: FavoriteSectionLayout.bottomInset) {
                skeletonSection(horizontalRail: groupsByPlatform)
                skeletonSection(horizontalRail: true)
            }
            .safeShimmering()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在加载")
        }
    }

    @ViewBuilder
    private func skeletonSection(horizontalRail: Bool) -> some View {
        let size = metrics.itemSize(compatibleWith: traits, horizontalRail: horizontalRail)
        if size.width > 0 {
            VStack(alignment: .leading, spacing: FavoriteSectionLayout.topInset) {
                HStack(spacing: FavoritePosterHeaderMetrics.liveSpacing) {
                    if !groupsByPlatform {
                        Circle()
                            .fill(Color.gray.opacity(0.3))
                            .frame(width: FavoritePosterHeaderMetrics.liveDotDiameter,
                                   height: FavoritePosterHeaderMetrics.liveDotDiameter)
                    }
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: 60, height: FavoritePosterHeaderMetrics.liveTitleSize)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.gray.opacity(0.2))
                        .frame(width: 10, height: FavoritePosterHeaderMetrics.liveCountSize)
                }
                .padding(.top, FavoritePosterHeaderMetrics.liveHeaderTop)
                .padding(.bottom, FavoritePosterHeaderMetrics.liveHeaderBottom)
                .frame(height: FavoriteSectionLayout.headerHeight)
                .padding(.horizontal, metrics.horizontalPadding)

                if horizontalRail {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: metrics.interitemSpacing) {
                            skeletonCards(count: Int(ceil(metrics.horizontalRailVisibleItems)), size: size)
                        }
                        .padding(.horizontal, metrics.horizontalPadding)
                    }
                } else {
                    let column = GridItem(.fixed(size.width), spacing: metrics.gridItemSpacing)
                    LazyVGrid(columns: Array(repeating: column, count: metrics.columns), spacing: metrics.lineSpacing) {
                        skeletonCards(count: metrics.columns * 2, size: size)
                    }
                    .padding(.horizontal, metrics.horizontalPadding)
                }
            }
        }
    }

    private func skeletonCards(count: Int, size: CGSize) -> some View {
        ForEach(0..<count, id: \.self) { _ in
            LiveRoomCardSkeleton(width: size.width, shimmers: false)
                .frame(width: size.width, height: size.height)
        }
    }
}
