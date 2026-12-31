import SwiftUI
import AngelLiveCore
import SharedAssets

extension SyncView {
    // MARK: - Cards

    var iCloudStatusCard: some View {
        VStack(spacing: AppConstants.Spacing.md) {
            HStack {
                let style = kubaiSyncStatusStyle
                AngelLiveKubaiBadgeIcon(style.icon, tone: style.tone, size: 44)
                    .frame(width: 50)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: AppConstants.Spacing.xs) {
                    Text("iCloud 状态")
                        .font(.headline)
                        .foregroundStyle(AppConstants.Colors.primaryText)

                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }

                Spacer()
            }
        }
        .padding()
        .background(AppConstants.Colors.materialBackground)
        .cornerRadius(AppConstants.CornerRadius.lg)
    }

    var favoriteSyncToggleCard: some View {
        VStack(spacing: AppConstants.Spacing.md) {
            Toggle(isOn: Binding(
                get: { favoriteModel.favoriteICloudSyncEnabled },
                set: { newValue in
                    favoriteModel.favoriteICloudSyncEnabled = newValue
                    if newValue {
                        Task { await favoriteModel.pullToRefresh() }
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("收藏 iCloud 同步")
                        .font(.headline)
                        .foregroundStyle(AppConstants.Colors.primaryText)
                    Text("关闭后收藏仅保存在本机,不与 iCloud 同步")
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }
            }
            .tint(AppConstants.Colors.accent)

            if favoriteModel.favoriteICloudSyncEnabled, let syncError = favoriteModel.lastSyncError {
                HStack(spacing: 6) {
                    KubaiLineIcon(.cloudLightning, progress: 0, size: 15, strokeWidth: 2.0, color: AppConstants.Colors.error)
                        .accessibilityHidden(true)
                    Text("收藏同步失败：\(syncError.displayText)")
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.error)
                    Spacer()
                }
            }
        }
        .padding()
        .background(AppConstants.Colors.materialBackground)
        .cornerRadius(AppConstants.CornerRadius.lg)
    }

    var syncStatsCard: some View {
        VStack(spacing: AppConstants.Spacing.md) {
            Text("同步数据统计")
                .font(.headline)
                .foregroundStyle(AppConstants.Colors.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: AppConstants.Spacing.md) {
                SyncStatTile(
                    value: "\(favoriteModel.favoriteKeys.count)",
                    title: "收藏主播",
                    color: AppConstants.Colors.link
                )

                if capabilities.supportsPluginAccounts {
                    SyncStatTile(
                        value: "\(loggedInPlatformCount)",
                        title: "已登录平台",
                        color: AppConstants.Colors.warning
                    )
                }

                SyncStatTile(
                    value: "\(cloudPluginSourceCount)",
                    title: "订阅源",
                    color: Color.cyan
                )
            }

            if let lastSync = favoriteModel.lastSyncTime {
                HStack {
                    KubaiLineIcon(.clock, progress: 0, size: 13, strokeWidth: 2.0, color: AppConstants.Colors.secondaryText)
                        .accessibilityHidden(true)
                    Text("上次同步：\(Self.syncDateFormatter.string(from: lastSync))")
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .background(AppConstants.Colors.materialBackground)
        .cornerRadius(AppConstants.CornerRadius.lg)
    }

    @ViewBuilder
    var syncProgressCard: some View {
        if favoriteModel.syncStatus == .syncing {
            VStack(spacing: AppConstants.Spacing.md) {
                HStack {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("正在同步...")
                        .font(.subheadline)
                        .foregroundStyle(AppConstants.Colors.primaryText)
                }

                if !favoriteModel.syncProgressInfo.0.isEmpty {
                    VStack(alignment: .leading, spacing: AppConstants.Spacing.xs) {
                        HStack {
                            Text(favoriteModel.syncProgressInfo.0)
                                .font(.caption)
                                .foregroundStyle(AppConstants.Colors.primaryText)
                                .lineLimit(1)

                            Spacer()

                            Text(favoriteModel.syncProgressInfo.2)
                                .font(.caption)
                                .foregroundStyle(
                                    favoriteModel.syncProgressInfo.2 == "成功" ?
                                    AppConstants.Colors.success :
                                        AppConstants.Colors.error
                                )
                        }

                        Text(favoriteModel.syncProgressInfo.1)
                            .font(.caption2)
                            .foregroundStyle(AppConstants.Colors.secondaryText)

                        ProgressView(
                            value: Double(favoriteModel.syncProgressInfo.3),
                            total: Double(favoriteModel.syncProgressInfo.4)
                        )
                        .tint(AppConstants.Colors.link)
                    }
                }
            }
            .padding()
            .background(AppConstants.Colors.materialBackground)
            .cornerRadius(AppConstants.CornerRadius.lg)
        }
    }

    var loginInfoSyncCard: some View {
        VStack(spacing: AppConstants.Spacing.md) {
            HStack {
                SettingRowKubaiIcon(hasAnyLogin ? .userCheck : .userX,
                                          palette: hasAnyLogin ? .messageGreen : .coralRed, size: 28, frameWidth: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text("登录信息同步")
                        .font(.headline)
                        .foregroundStyle(AppConstants.Colors.primaryText)

                    Text(loggedInPlatformSummary)
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }

                Spacer()
            }
        }
        .padding()
        .background(AppConstants.Colors.materialBackground)
        .cornerRadius(AppConstants.CornerRadius.lg)
    }

    var accountICloudSyncCard: some View {
        VStack(spacing: AppConstants.Spacing.md) {
            HStack {
                SettingRowKubaiIcon(.cloudSync, palette: .skyCyan, size: 28, frameWidth: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text("iCloud 同步")
                        .font(.headline)
                        .foregroundStyle(AppConstants.Colors.primaryText)

                    Text("手动上传或下载登录信息")
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }

                Spacer()
            }

            if let lastSync = syncService.lastICloudSyncTime {
                HStack {
                    KubaiLineIcon(.clock, progress: 0, size: 13, strokeWidth: 2.0, color: AppConstants.Colors.secondaryText)
                        .accessibilityHidden(true)
                    Text("上次同步: \(PlatformCredentialSyncService.formatSyncTime(lastSync))")
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                    Spacer()
                }
            }

            Divider()

            Button {
                Task { await prepareUploadConfirm() }
            } label: {
                ICloudSyncActionRow(
                    title: "同步到 iCloud",
                    subtitle: "上传本地登录信息到云端",
                    isLoading: isFetchingPreview,
                    kubaiIcon: .cloudUp,
                    kubaiPalette: .skyCyan
                )
            }
            .buttonStyle(.plain)
            .disabled(isFetchingPreview)

            Button {
                Task { await prepareDownloadConfirm() }
            } label: {
                ICloudSyncActionRow(
                    title: "从 iCloud 同步",
                    subtitle: "下载云端登录信息到本地",
                    isLoading: isFetchingPreview,
                    kubaiIcon: .cloudDown,
                    kubaiPalette: .royalBlue
                )
            }
            .buttonStyle(.plain)
            .disabled(isFetchingPreview)
        }
        .padding()
        .background(AppConstants.Colors.materialBackground)
        .cornerRadius(AppConstants.CornerRadius.lg)
    }

    func syncResultCard(_ message: String, kubaiIcon: KubaiLineName, color: Color) -> some View {
        HStack {
            KubaiLineIcon(kubaiIcon, progress: 0, size: 18, strokeWidth: 2.1, color: color)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
        }
        .foregroundStyle(color)
        .padding()
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.1))
        .cornerRadius(AppConstants.CornerRadius.md)
    }

    var usageGuideCard: some View {
        VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
            Text("使用说明")
                .font(.headline)
                .foregroundStyle(AppConstants.Colors.primaryText)

            if capabilities.supportsPluginAccounts {
                VStack(alignment: .leading, spacing: AppConstants.Spacing.xs) {
                    Text("Wi-Fi 同步")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppConstants.Colors.primaryText)

                    wifiGuideStep(1, "确保 iPhone/iPad 和 Apple TV 在同一 WiFi 网络")
                    wifiGuideStep(2, "在 tvOS 设置中打开「数据同步 > 局域网同步」")
                    wifiGuideStep(3, "搜索并选择 tvOS 设备，输入电视上显示的配对码")
                }

                Divider()
            }

            VStack(alignment: .leading, spacing: AppConstants.Spacing.xs) {
                Text("iCloud 同步")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppConstants.Colors.primaryText)

                iCloudGuideRow("收藏数据会自动同步到 iCloud")
                iCloudGuideRow("所有登录同一 iCloud 账号的设备共享收藏")
                iCloudGuideRow("下拉收藏页面可快速刷新数据")
                iCloudGuideRow("删除收藏后会自动从 iCloud 移除")
                if capabilities.supportsPluginAccounts {
                    iCloudGuideRow("登录信息需要在此页面手动上传或下载", isInfo: true)
                }
            }
        }
        .padding()
        .background(AppConstants.Colors.materialBackground)
        .cornerRadius(AppConstants.CornerRadius.lg)
    }

    private func wifiGuideStep(_ number: Int, _ title: LocalizedStringKey) -> some View {
        Label {
            Text(title)
        } icon: {
            Text(number, format: .number)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .frame(width: guideIconSize, height: guideIconSize)
                .overlay { Circle().strokeBorder(lineWidth: 1) }
                .accessibilityHidden(true)
        }
        .font(.caption)
        .foregroundStyle(AppConstants.Colors.secondaryText)
    }

    private func iCloudGuideRow(_ title: LocalizedStringKey, isInfo: Bool = false) -> some View {
        Label {
            Text(title)
        } icon: {
            KubaiLineIcon(
                isInfo ? .info : .circleCheck, progress: 0, size: guideIconSize, strokeWidth: 2.0,
                color: isInfo ? AppConstants.Colors.link : AppConstants.Colors.success
            )
            .accessibilityHidden(true)
        }
        .font(.caption)
        .foregroundStyle(isInfo ? AppConstants.Colors.link : AppConstants.Colors.secondaryText)
    }

    // MARK: - Status

    private var kubaiSyncStatusStyle: (icon: KubaiIconName, tone: AngelLiveEmptyIconTone) {
        switch favoriteModel.syncStatus {
        case .success: (.cloudCheck, .accent)
        case .syncing: (.cloudSync, .accent)
        case .error: (.cloudAlert, .warning)
        case .notLoggedIn: (.cloudOff, .neutral)
        }
    }

    private var statusText: String {
        // 三端统一文案,见 AppFavoriteModel.syncStatusDisplayText。
        favoriteModel.syncStatusDisplayText
    }

    private var loggedInPlatformCount: Int {
        let serviceCount = syncService.loggedInByPluginId.values.filter { $0 }.count
        return max(loggedInPlatformNames.count, serviceCount)
    }

    private var hasAnyLogin: Bool {
        loggedInPlatformCount > 0
    }

    private var loggedInPlatformSummary: String {
        if loggedInPlatformNames.isEmpty {
            return "暂无已登录平台"
        }
        return "已登录：\(loggedInPlatformNames.joined(separator: "、"))"
    }
}

private struct SyncStatTile: View {
    let value: String
    let title: String
    let color: Color

    var body: some View {
        VStack(spacing: AppConstants.Spacing.xs) {
            Text(value)
                .font(.title.bold().monospacedDigit())
                .foregroundStyle(color.gradient)

            Text(title)
                .font(.caption)
                .foregroundStyle(AppConstants.Colors.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(AppConstants.Colors.materialBackground.opacity(0.5))
        .cornerRadius(AppConstants.CornerRadius.md)
    }
}

struct ICloudSyncActionRow: View {
    let title: String
    let subtitle: String
    let isLoading: Bool
    let kubaiIcon: KubaiIconName
    var kubaiPalette: AngelLiveSettingIconPalette = .skyCyan

    var body: some View {
        HStack(spacing: 12) {
            if isLoading {
                ProgressView()
                    .scaleEffect(0.75)
                    .frame(width: 28, height: 24)
            } else {
                SettingRowKubaiIcon(kubaiIcon, palette: kubaiPalette, size: 24, frameWidth: 28)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppConstants.Colors.primaryText)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(AppConstants.Colors.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppConstants.Colors.tertiaryText)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
