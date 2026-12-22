import SwiftUI
import AngelLiveCore
import SharedAssets

struct MacDanmuSettingView: View {
    @State private var danmuModel = DanmuSettingModel()

    private var controlLeadingInset: CGFloat {
        28 + AppConstants.Spacing.md
    }

    var body: some View {
        Form {
            Section {
                previewCard
            }

            Section("弹幕显示") {
                MacSettingsSwitchRow(
                    title: "显示弹幕",
                    subtitle: "在直播画面上显示滚动弹幕",
                    icon: .badge(.messagesSquare, .messageGreen),
                    isOn: $danmuModel.showDanmu
                )

                MacSettingsSwitchRow(
                    title: "彩色弹幕",
                    subtitle: "显示弹幕发送者设置的颜色",
                    icon: .badge(.palette, .violet),
                    isOn: $danmuModel.showColorDanmu
                )
                .disabled(!danmuModel.showDanmu)
            }

            Section("外观") {
                VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
                    DanmakuSettingDescriptor(
                        title: "字体大小",
                        subtitle: "仅影响之后出现的新弹幕",
                        icon: .type,
                        palette: .royalBlue,
                        value: "\(danmuModel.danmuFontSize) pt"
                    )

                    Slider(value: fontSizeBinding, in: 10...100, step: 1)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .tint(AppConstants.Colors.accent)
                        .padding(.leading, controlLeadingInset)
                        .accessibilityLabel("弹幕字体大小")
                        .accessibilityValue("\(danmuModel.danmuFontSize) 点")
                }

                VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
                    DanmakuSettingDescriptor(
                        title: "透明度",
                        subtitle: "降低透明度可以减少对画面的遮挡",
                        icon: .sun,
                        palette: .amberOrange,
                        value: String(format: "%.0f%%", danmuModel.danmuAlpha * 100)
                    )

                    Slider(value: $danmuModel.danmuAlpha, in: 0.1...1.0, step: 0.1)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .tint(AppConstants.Colors.accent)
                        .padding(.leading, controlLeadingInset)
                        .accessibilityLabel("弹幕透明度")
                        .accessibilityValue(String(format: "%.0f%%", danmuModel.danmuAlpha * 100))
                }
            }

            Section("运动与布局") {
                VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
                    DanmakuSettingDescriptor(
                        title: "移动速度",
                        subtitle: "控制弹幕从右向左通过画面的时间",
                        icon: .gauge,
                        palette: .tangerine
                    )

                    Picker("移动速度", selection: $danmuModel.danmuSpeedIndex) {
                        ForEach(DanmuSettingModel.danmuSpeedArray.indices, id: \.self) { index in
                            Text(DanmuSettingModel.danmuSpeedArray[index])
                                .tag(index)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .padding(.leading, controlLeadingInset)
                    .onChange(of: danmuModel.danmuSpeedIndex) { _, newValue in
                        danmuModel.getDanmuSpeed(index: newValue)
                    }
                }

                VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
                    DanmakuSettingDescriptor(
                        title: "显示区域",
                        subtitle: "限制弹幕在视频画面中的覆盖范围",
                        icon: .focus,
                        palette: .indigo
                    )

                    Picker("显示区域", selection: $danmuModel.danmuAreaIndex) {
                        ForEach(DanmuSettingModel.danmuAreaArray.indices, id: \.self) { index in
                            Text(DanmuSettingModel.danmuAreaArray[index])
                                .tag(index)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .padding(.leading, controlLeadingInset)
                }

                VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
                    DanmakuSettingDescriptor(
                        title: "弹幕避让",
                        subtitle: "避开画面中心区域或出镜人物",
                        icon: .scanFace,
                        palette: .systemBlue
                    )

                    Picker("弹幕避让", selection: $danmuModel.avoidanceMode) {
                        ForEach(DanmakuAvoidanceMode.allCases) { mode in
                            Text(mode.title)
                                .tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .padding(.leading, controlLeadingInset)
                }
            }

            Section {
                DanmakuKeywordBlocklistForm(settings: danmuModel)
            } header: {
                Text("关键词屏蔽")
            } footer: {
                Text("包含任一关键词的消息不会出现在聊天列表或滚动弹幕中。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("弹幕设置")
        .macSettingsPage("弹幕设置")
    }

    private var fontSizeBinding: Binding<Double> {
        Binding(
            get: { Double(danmuModel.danmuFontSize) },
            set: { danmuModel.danmuFontSize = Int($0.rounded()) }
        )
    }

    private var previewFontSize: CGFloat {
        min(max(CGFloat(danmuModel.danmuFontSize) * 0.45, 12), 30)
    }

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
            HStack(spacing: AppConstants.Spacing.sm) {
                Label("效果预览", systemImage: "play.rectangle.fill")
                    .font(.headline)

                Spacer()

                PanelStatusBadge(
                    danmuModel.showDanmu ? "实时更新" : "已关闭",
                    tint: danmuModel.showDanmu ? AppConstants.Colors.success : .secondary
                )
            }

            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.10, blue: 0.15),
                        Color(red: 0.16, green: 0.12, blue: 0.22)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 72, weight: .regular))
                    .foregroundStyle(.white.opacity(0.06))

                if danmuModel.showDanmu {
                    VStack(spacing: AppConstants.Spacing.lg) {
                        HStack {
                            previewDanmaku("欢迎来到 AngelLive", color: .white)
                            Spacer(minLength: 48)
                        }

                        HStack {
                            Spacer(minLength: 72)
                            previewDanmaku("这是一条彩色弹幕", color: .cyan)
                            Spacer(minLength: 12)
                        }
                    }
                    .padding(AppConstants.Spacing.lg)
                } else {
                    Label("弹幕已关闭", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
            .frame(height: 128)
            .clipShape(.rect(cornerRadius: AppConstants.CornerRadius.md))
            .overlay {
                RoundedRectangle(cornerRadius: AppConstants.CornerRadius.md, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 1)
            }
        }
    }

    private func previewDanmaku(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: previewFontSize, weight: .semibold))
            .foregroundStyle(danmuModel.showColorDanmu ? color : .white)
            .opacity(danmuModel.danmuAlpha)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .shadow(color: .black.opacity(0.9), radius: 1, x: 1, y: 1)
    }
}

private struct DanmakuSettingDescriptor: View {
    let title: String
    let subtitle: String
    let icon: KubaiIconName
    let palette: AngelLiveSettingIconPalette
    var value: String? = nil

    var body: some View {
        HStack(spacing: AppConstants.Spacing.md) {
            MacSettingsIconSlot {
                MacSettingsRowIcon(icon: icon, palette: palette)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: AppConstants.Spacing.md)

            if let value {
                Text(value)
                    .font(.callout.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.quaternary.opacity(0.55), in: Capsule(style: .continuous))
            }
        }
        .frame(minHeight: 34)
    }
}
