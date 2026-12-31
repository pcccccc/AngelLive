import SwiftUI
import AngelLiveCore
import SharedAssets

struct TVSettingsPanelHeader: View {
    let title: String
    let subtitle: String
    @Environment(\.tvSettingsColumn) private var inSettingsColumn
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 46
    @ScaledMetric(relativeTo: .subheadline) private var subtitleSize: CGFloat = 23

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(inSettingsColumn ? .system(size: titleSize, weight: .bold) : TVTypography.panelTitle)
                .foregroundStyle(inSettingsColumn ? Color.white : Color.primary)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(inSettingsColumn ? .system(size: subtitleSize, weight: .regular) : TVTypography.cardMeta)
                .foregroundStyle(inSettingsColumn ? Color.white.opacity(0.58) : Color.secondary)
                .tvReadableCopy()
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TVSettingsMenuPreview<Graphic: View>: View {
    let title: String
    let explanation: String
    let summary: Text
    @ViewBuilder var graphic: Graphic

    var body: some View {
        VStack(spacing: 28) {
            graphic
            Text(title)
                .font(TVTypography.panelTitle)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Text(explanation)
                .font(TVTypography.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .tvReadableCopy(maxWidth: 640, centered: true)
            summary
                .font(TVTypography.cardTitle)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.quaternary, in: Capsule())
        }
        .accessibilityElement(children: .combine)
    }
}

struct TVSettingsColumn<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, TVLayout.verticalSafeArea)
        }
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .contentMargins(.bottom, 80, for: .scrollContent)
        .tvSettingsScrollFade()
        .environment(\.tvSettingsColumn, true)
    }
}

struct TVSettingsGroup<Rows: View>: View {
    let title: String
    @ViewBuilder var rows: Rows

    var body: some View {
        let titleGap: CGFloat = 12
        let rowHeight = TVLayout.settingRowHeight
        VStack(alignment: .leading, spacing: titleGap) {
            Text(title)
                .font(TVTypography.groupHeader)
                .foregroundStyle(TVSurface.groupHeader)
                .accessibilityAddTraits(.isHeader)
                // 首行尚在底缘渐隐区外时，一并隐去标题，避免留下孤立的分组名。
                .visualEffect { effect, geometry in
                    let bottom = geometry.bounds(of: .scrollView)?.maxY ?? .infinity
                    let visible = bottom - geometry.size.height - titleGap
                    return effect.opacity(Double(min(1, max(0, (visible - rowHeight / 2) / (rowHeight / 2)))))
                }
            VStack(alignment: .leading, spacing: 14) { rows }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

extension View {
    func tvSettingsScrollFade() -> some View {
        scrollClipDisabled()
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 64)
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 64)
                }
                // 保留原生按钮聚焦后的横向轮廓和阴影。
                .padding(.horizontal, -TVLayout.horizontalSafeArea)
            }
    }
}

extension AnyTransition {
    static func tvSettingsSubpage(isDetail: Bool, reduceMotion: Bool) -> AnyTransition {
        .asymmetric(
            insertion: .tvSubpagePushTransition(isForward: isDetail, reduceMotion: reduceMotion),
            removal: .tvSubpagePushTransition(isForward: !isDetail, reduceMotion: reduceMotion)
        )
    }
}
