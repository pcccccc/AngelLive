import AngelLiveCore
import UIKit

// 离屏 collection view 不继承窗口 traits，直接给布局环境提供测试所需的宽度类型和倍率。
private final class GridView: UICollectionView {
    var traits = UITraitCollection()
    var insets = UIEdgeInsets.zero
    override var traitCollection: UITraitCollection { traits }
    override var safeAreaInsets: UIEdgeInsets { insets }
}

private final class GridSource: NSObject, UICollectionViewDataSource {
    var count = 0
    var density = PlatformGridDensity.standard
    var posters = true
    var playlist = false
    var pad = false
    var footer = false

    func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { count }

    func collectionView(_ view: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        view.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath)
    }

    func collectionView(_ view: UICollectionView, viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        view.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "footer", for: indexPath)
    }

    func metrics(_ width: CGFloat, _ traits: UITraitCollection) -> LiveRoomGridMetrics {
        LiveRoomGridMetrics(containerWidth: width, traitCollection: traits, density: density,
                            isPad: pad, usesPosters: posters, isPlaylist: playlist)
    }
}

@main
private struct RoomGridLayoutTests {
    static func main() {
        let source = GridSource()
        let layout = LiveRoomGridMetrics.listLayout(metrics: source.metrics, showsFooter: { source.footer })
        let view = GridView(frame: .zero, collectionViewLayout: layout)
        view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "cell")
        view.register(UICollectionReusableView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
                      withReuseIdentifier: "footer")
        view.dataSource = source

        // 同一实例反复切换密度、内容形态、横竖屏和分屏，含边距及列数分档的两侧。
        let devices: [(widths: [CGFloat], pad: Bool, landscape: Bool, regular: Bool, base: Int)] = [
            ([320, 375, 390, 393, 402, 413.5, 414, 428, 430, 440, 440 + 1.0 / 3], false, false, false, 2),
            ([667, 734, 812, 844, 852, 874, 896, 926, 932, 956], false, true, false, 3),
            ([834, 896, 932, 956], false, true, true, 3),
            ([320, 375, 403 + 1.0 / 3, 507], true, false, false, 3),
            ([640, 694, 719.5], true, false, true, 3),
            ([720, 744, 768, 810, 820, 834, 1024, 1099.5], true, false, true, 4),
            ([1100, 1112, 1133, 1180, 1194, 1210, 1366, 1376], true, true, true, 5)
        ]
        var cases = 0
        for device in devices {
            source.pad = device.pad
            view.insets = device.landscape ? UIEdgeInsets(top: 0, left: 19, bottom: 34, right: 43) : .zero
            for width in device.widths {
                for scale: CGFloat in [2, 3] {
                    for accessible in [false, true] {
                        view.traits = UITraitCollection {
                            $0.displayScale = scale
                            $0.horizontalSizeClass = device.regular ? .regular : .compact
                            $0.verticalSizeClass = device.landscape ? .compact : .regular
                            $0.preferredContentSizeCategory = accessible ? .accessibilityLarge : .large
                        }
                        for posters in [true, false] {
                            source.posters = posters
                            for density in PlatformGridDensity.allCases {
                                source.density = density
                                let step = density == .comfortable ? 0 : density == .standard ? 1 : 2
                                let expected: Int
                                if posters {
                                    expected = accessible && device.base == 2 ? 2 : device.base + step
                                } else if !device.regular {
                                    expected = accessible && density == .compact ? 2 : 1 + step
                                } else if width < 720 {
                                    expected = density == .compact ? 3 : 2
                                } else {
                                    expected = density == .compact && width >= 1100 ? 5 : 2 + step
                                }
                                check(view, source, width: width, columns: expected)
                                cases += 1
                            }
                        }
                    }
                }
            }
        }
        source.playlist = true
        source.posters = false
        var playlistCases = 0
        for width: CGFloat in [413, 414, 440, 1099, 1100, 1180] {
            source.pad = width > 1000
            view.insets = .zero
            view.traits = UITraitCollection {
                $0.displayScale = source.pad ? 2 : 3
                $0.horizontalSizeClass = source.pad ? .regular : .compact
                $0.preferredContentSizeCategory = .large
            }
            for density in PlatformGridDensity.allCases {
                source.density = density
                let step = density == .comfortable ? 0 : density == .standard ? 1 : 2
                let base = width >= 1100 ? 3 : source.pad ? 2 : 1
                check(view, source, width: width, columns: base + step)
                playlistCases += 1
            }
        }
        print("Playlist grid passed \(playlistCases) margin and density combinations")
        print("UIKit grid passed \(cases) width, scale, content size, style and density combinations")
    }

    static func check(_ view: GridView, _ source: GridSource, width: CGFloat, columns: Int) {
        let traits = view.traits
        let scale = traits.displayScale
        let grid = source.metrics(width, traits)
        let size = grid.itemSize(compatibleWith: traits)
        let margin: CGFloat = width >= 414 ? 20 : 16
        let spacing: CGFloat = source.posters ? 12 : grid.interitemSpacing
        let label = "\(width)pt @\(scale)x \(source.density) posters=\(source.posters) columns=\(columns)"
        let available = Int(width * scale) - Int((2 * margin + CGFloat(columns - 1) * spacing) * scale)
        let pixels = Int((size.width * scale).rounded())
        precondition(grid.columns == columns && grid.horizontalPadding == margin, label)
        precondition(grid.interitemSpacing == spacing && size.width == grid.itemWidth, label)
        precondition(size.width == CGFloat(pixels) / scale, label)
        precondition(pixels * columns <= available && (pixels + 1) * columns > available, label)
        if columns > 1 {
            let row = CGFloat(columns) * size.width + CGFloat(columns - 1) * grid.gridItemSpacing
            precondition(abs(row + 2 * margin - width) < 0.0001, label)
        }

        source.count = 2 * columns + 1
        let left = view.insets.left
        view.frame = CGRect(x: 0, y: 0, width: width + left + view.insets.right, height: 600)
        precondition(LiveRoomGridMetrics.containerWidth(of: view) == width, label)
        let layout = view.collectionViewLayout
        layout.invalidateLayout()
        view.reloadData()
        view.layoutIfNeeded()
        let frames = (0..<source.count).map { index in
            layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))!.frame
        }
        let top: CGFloat = source.posters ? 12 : 20
        for (index, frame) in frames.enumerated() {
            let row = index / columns
            let column = index % columns
            precondition(frame.minY == top + CGFloat(row) * (size.height + grid.lineSpacing), label)
            precondition(abs(frame.width - size.width) < 0.0001 && frame.height == size.height, label)
            if column == 0 {
                precondition(frame.minX == left + margin, "\(label) frame=\(frame)")
            } else {
                let gap = frame.minX - frames[index - 1].maxX
                precondition(gap >= spacing - 0.0001 && gap <= spacing + 1.0001, "\(label) gap=\(gap)")
            }
            if column == columns - 1 {
                let delta = abs(frame.maxX + margin - left - width)
                let exactPixels = width * scale == (width * scale).rounded()
                precondition(delta < (exactPixels ? 0.0001 : 1 / scale), "\(label) trailing delta=\(delta)")
            }
        }
        let footerPath = IndexPath(item: 0, section: 0)
        let kind = UICollectionView.elementKindSectionFooter
        precondition(layout.collectionViewContentSize.height == frames.last!.maxY + 20, label)
        precondition(layout.layoutAttributesForSupplementaryView(ofKind: kind, at: footerPath) == nil, label)
        source.footer = true
        layout.invalidateLayout()
        view.layoutIfNeeded()
        precondition(layout.layoutAttributesForSupplementaryView(ofKind: kind, at: footerPath)?.size.height == 44, label)
        source.footer = false
        layout.invalidateLayout()
        view.layoutIfNeeded()
        precondition(layout.layoutAttributesForSupplementaryView(ofKind: kind, at: footerPath) == nil, label)
    }
}
