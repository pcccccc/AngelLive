import AngelLiveCore
import UIKit

extension LiveRoomGridMetrics {
    // 与组合布局默认的 .safeArea 一致，滚动视图的自动调整可能只包含纵向安全区。
    static func containerWidth(of collectionView: UICollectionView) -> CGFloat {
        let insets = collectionView.safeAreaInsets
        return max(0, collectionView.bounds.width - insets.left - insets.right)
    }

    static func listLayout(
        metrics: @escaping (CGFloat, UITraitCollection) -> LiveRoomGridMetrics,
        showsFooter: @escaping () -> Bool = { false }
    ) -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let traits = environment.traitCollection
            let grid = metrics(environment.container.effectiveContentSize.width, traits)
            return grid.gridSection(compatibleWith: traits, showsFooter: showsFooter())
        }
    }

    /// 在同一次布局中确定列数、卡宽、间距和外边距，避免逐项累加小数宽度后重新判定折行。
    func gridSection(
        compatibleWith traits: UITraitCollection,
        topInset: CGFloat? = nil,
        bottomInset: CGFloat = CategoryBarMetrics.gridBottomInset,
        showsFooter: Bool = false
    ) -> NSCollectionLayoutSection? {
        let size = itemSize(compatibleWith: traits)
        guard size.width > 0 else { return nil }
        let item = NSCollectionLayoutItem(layoutSize: .init(
            widthDimension: .absolute(size.width), heightDimension: .fractionalHeight(1)
        ))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(size.height)),
            repeatingSubitem: item, count: columns
        )
        // 每列向下取整后整行余量小于列数个像素，只把这些余像素分给列间距，保留两侧外轨。
        group.interItemSpacing = .flexible(interitemSpacing)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = lineSpacing
        section.contentInsets = .init(
            top: topInset ?? (poster == nil ? 20 : CategoryBarMetrics.gridTopInset),
            leading: horizontalPadding, bottom: bottomInset, trailing: horizontalPadding
        )
        if showsFooter {
            section.boundarySupplementaryItems = [
                NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44)),
                    elementKind: UICollectionView.elementKindSectionFooter, alignment: .bottom
                )
            ]
        }
        return section
    }

    func itemSize(compatibleWith traits: UITraitCollection, horizontalRail: Bool = false) -> CGSize {
        let width = horizontalRail ? horizontalRailItemWidth : itemWidth
        guard width > 0 else { return .zero }
        if let poster {
            let captions = PosterGridMetrics.metadataHeight(compact: poster.compact, traits: traits)
            let height = width / PosterCardMetrics.aspectRatio + PosterCardMetrics.standard.infoSpacing + captions
            return CGSize(width: width, height: ceil(height))
        }
        return CGSize(width: width, height: AppConstants.AspectRatio.cardHeight(width: width, traitCollection: traits))
    }
}

extension PosterGridMetrics {
    static func metadataHeight(compact: Bool, traits: UITraitCollection) -> CGFloat {
        let title = UIFont.preferredFont(forTextStyle: compact ? .caption1 : .subheadline, compatibleWith: traits)
        let subtitle = UIFont.preferredFont(forTextStyle: compact ? .caption2 : .caption1, compatibleWith: traits)
        return PosterCardMetrics.standard.metadataHeight(titleLineHeight: title.lineHeight, subtitleLineHeight: subtitle.lineHeight)
    }
}
