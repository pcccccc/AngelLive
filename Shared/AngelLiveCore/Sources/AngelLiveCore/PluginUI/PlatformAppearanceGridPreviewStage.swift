#if !os(tvOS)
import SwiftUI

/// Preserves the source grid's proportions and fits at least one full row in the preview.
public struct PlatformAppearanceGridPreviewStage: View {
    private let platforms: [Platformdescription]
    private let snapshotOverride: PlatformAppearanceSnapshot?
    private let idiom: PlatformDeviceIdiom
    private let defaultBackground: Image
    private let catalogRevision: UInt
    private let referenceGridWidth: CGFloat
    private let gridSpacing: CGFloat
    private let gridPadding: CGFloat
    private let isCollapsed: Bool
    private let onFinishReordering: (() -> Void)?

    @Environment(\.platformAppearanceLibrary) private var library
    @Environment(\.displayScale) private var displayScale
    @State private var stageInnerWidth: CGFloat = 0

    public init(
        platforms: [Platformdescription],
        snapshotOverride: PlatformAppearanceSnapshot? = nil,
        idiom: PlatformDeviceIdiom,
        defaultBackground: Image,
        catalogRevision: UInt,
        referenceGridWidth: CGFloat,
        gridSpacing: CGFloat,
        gridPadding: CGFloat,
        isCollapsed: Bool = false,
        onFinishReordering: (() -> Void)? = nil
    ) {
        self.platforms = platforms
        self.snapshotOverride = snapshotOverride
        self.idiom = idiom
        self.defaultBackground = defaultBackground
        self.catalogRevision = catalogRevision
        self.referenceGridWidth = referenceGridWidth
        self.gridSpacing = gridSpacing
        self.gridPadding = gridPadding
        self.isCollapsed = isCollapsed
        self.onFinishReordering = onFinishReordering
    }

    public var body: some View {
        Group {
            if isCollapsed {
                reorderingBar
            } else {
                preview
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stageInnerWidth = $0 }
    }

    private var refWidth: CGFloat {
        referenceGridWidth > 0 ? referenceGridWidth : idiom.appearancePreviewGridWidth
    }

    private var maxCanvasHeight: CGFloat {
        switch idiom {
        case .phone: 120
        case .mac: 144
        case .pad, .tv: 156
        }
    }

    private func sampleItems(_ snapshot: PlatformAppearanceSnapshot, columns: Int) -> [Platformdescription] {
        if platforms.isEmpty {
            return (1...max(columns, 2)).map { index in
                Platformdescription(
                    title: String(localized: "示例平台 \(index)"),
                    pluginId: "fixture.preview.\(index)",
                    bigPic: "",
                    smallPic: "",
                    descripiton: "",
                    liveType: .placeholder
                )
            }
        }
        let ordered = snapshot.ordered(platforms, id: \.pluginId)
        return Array(ordered.prefix(min(6, max(columns * 2, 4))))
    }

    private var preview: some View {
        let snapshot = snapshotOverride ?? (library?.store ?? .shared).snapshot
        let metrics = snapshot.metrics(for: idiom)
        let sourceLayout = PlatformAppearanceGridLayout(
            idiom: idiom, density: snapshot.gridDensity, aspect: snapshot.cardAspect,
            metrics: metrics, spacing: gridSpacing, horizontalPadding: gridPadding
        )
        let planner = sourceLayout.planner(for: refWidth)
        let unitCardHeight = sourceLayout.cardHeight(unitWidth: planner.unitWidth)
        // Keep the host's column widths, replacing its outside margins with the stage inset.
        let contentRefWidth = max(1, refWidth - 2 * gridPadding)
        let previewLayout = PlatformAppearanceGridLayout(
            idiom: idiom, density: snapshot.gridDensity, aspect: snapshot.cardAspect,
            metrics: metrics, spacing: gridSpacing, horizontalPadding: 0
        )
        let items = sampleItems(snapshot, columns: planner.columnCount)
        let placements = planner.placements(spansTwoColumns: items.map {
            snapshot.appearance(for: $0.pluginId).spansTwoColumns
        })
        let rowCount = placements.last.map { $0.row + 1 } ?? 0
        let totalRowsHeight = CGFloat(rowCount) * unitCardHeight + CGFloat(max(0, rowCount - 1)) * gridSpacing
        let stageShape = RoundedRectangle(cornerRadius: idiom == .mac ? 12 : 20, style: .continuous)
        let stagePadding: CGFloat = 12
        let innerWidth = stageInnerWidth > 0 ? stageInnerWidth : (idiom == .phone ? 310 : 460)
        let stageCanvasWidth = max(1, innerWidth - 2 * stagePadding)
        let scale = min(1, stageCanvasWidth / contentRefWidth, maxCanvasHeight / max(1, unitCardHeight))
        let canvasHeight = min(totalRowsHeight * scale, maxCanvasHeight)
        let metricSummary = metrics.useCustomMetrics
            ? Text("高 \(Int(unitCardHeight))pt") : Text(snapshot.cardAspect.appearanceTitle)
        let cornerRadius = snapshot.cardCornerRadius(for: idiom)
        let details = Text("\(planner.columnCount) 列 · \(metricSummary) · 圆角 \(Int(cornerRadius))pt")
            .monospacedDigit()

        return VStack(spacing: 8) {
            previewLayout {
                ForEach(items, id: \.pluginId) { platform in
                    let appearance = snapshot.appearance(for: platform.pluginId)
                    PlatformAppearanceCard(
                        pluginID: platform.pluginId, title: platform.title, liveType: platform.liveType,
                        appearance: appearance, snapshot: snapshot, idiom: idiom,
                        defaultBackground: defaultBackground, catalogRevision: catalogRevision
                    )
                    .platformAppearanceGridSpan(appearance.spansTwoColumns)
                }
            }
            .frame(width: contentRefWidth, height: totalRowsHeight, alignment: .topLeading)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: contentRefWidth * scale, height: canvasHeight, alignment: .topLeading)
            .clipped()
            .mask {
                if totalRowsHeight * scale > canvasHeight + 1 {
                    let fadeFraction = min(0.35, 18 / max(1, canvasHeight))
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 1 - fadeFraction),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                } else {
                    Color.black
                }
            }
            .allowsHitTesting(false)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text("实时预览")
                    Spacer()
                    details
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("实时预览")
                    details.fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
        .padding(stagePadding)
        .background(barBackground, in: stageShape)
        .overlay { stageShape.strokeBorder(.primary.opacity(0.06), lineWidth: 1 / max(displayScale, 1)) }
    }

    private var reorderingBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                reorderingStatus
                Spacer(minLength: 0)
                finishButton
            }
            VStack(alignment: .leading, spacing: 0) {
                reorderingStatus
                finishButton
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 36)
        .background(barBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var reorderingStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up.arrow.down")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
            Text("正在调整平台顺序")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var finishButton: some View {
        if let onFinishReordering {
            Button(action: onFinishReordering) {
                Text("完成排序")
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 36)
                    .contentShape(Rectangle().inset(by: -4))
            }
        }
    }

    private var barBackground: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }
}
#endif
