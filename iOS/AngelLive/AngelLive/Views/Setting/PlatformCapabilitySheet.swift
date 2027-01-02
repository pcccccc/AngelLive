//
//  PlatformCapabilitySheet.swift
//  AngelLive
//
//  Created by Claude on 2026/2/25.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

struct PlatformCapabilitySheet: View {
    let liveType: LiveType
    @Environment(\.dismiss) private var dismiss
    @Environment(PluginSourceManager.self) private var pluginSourceManager
    @State private var hasRefreshedUpdates = false

    var body: some View {
        NavigationStack {
            List {
                pluginInfoSection

                if !latestChangelog.isEmpty {
                    Section("更新信息") {
                        ForEach(latestChangelog, id: \.self) { line in
                            Text("• \(line)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                ForEach(PlatformCapability.features(for: liveType), id: \.0) { feature, status in
                    let auth = PlatformCapability.auth(for: feature, liveType: liveType)
                    let icon = feature.iosKubaiStyle
                    HStack(spacing: IOSSettingRowMetrics.iconToTitleSpacing) {
                        SettingRowIcon(icon.name, palette: icon.palette)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(feature.displayName)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                // manifest capabilities.<feature>.auth：需登录 / 登录增强
                                if let badgeTitle = auth.level.badgeTitle {
                                    RequiresLoginTag(badgeTitle)
                                }
                            }
                            if auth.level != .none, let reason = auth.reason {
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }

                        Spacer()

                        statusBadge(status)
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, 44)
            .playerSheetNavigation(Text(verbatim: LiveParseTools.getLivePlatformName(liveType))) { dismiss() }
            .task {
                guard !hasRefreshedUpdates else { return }
                hasRefreshedUpdates = true
                // 优先读取已缓存索引，避免每次打开功能说明页都重复发网；缓存为空或已过 15m TTL 时才会拉取。
                if latestVersion == nil {
                    await pluginSourceManager.refreshAvailableUpdates(force: false)
                } else {
                    await pluginSourceManager.refreshCatalogFromLoadedSources()
                }
            }
        }
        .tint(AppConstants.Colors.accent)
        .playerSheetSurface()
        .playerSheetDetents(initial: .large)
    }

    @ViewBuilder
    private var pluginInfoSection: some View {
        Section("插件信息") {
            infoRow(title: "当前版本", value: installedVersion ?? "未安装")

            if let latestVersion {
                HStack {
                    Text("最新版本")
                    Spacer()
                    if hasUpdate {
                        (
                            Text(installedVersion ?? "未知").foregroundStyle(.red) +
                            Text(" → ").foregroundStyle(.secondary) +
                            Text(latestVersion).foregroundStyle(.green)
                        )
                        .font(.subheadline)
                    } else {
                        Text(latestVersion)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack {
                Text("更新状态")
                Spacer()
                if pluginSourceManager.isCheckingUpdates {
                    ProgressView()
                        .controlSize(.small)
                } else if hasUpdate {
                    Text("可更新")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                } else if latestVersion != nil {
                    Text("已最新")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                } else {
                    Text("未知")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if !pluginSourceManager.sourceURLs.isEmpty {
                Button {
                    Task {
                        await pluginSourceManager.refreshAvailableUpdates(force: true)
                    }
                } label: {
                    HStack {
                        SettingRowLabel("检查更新", icon: .rotateCw, palette: .skyCyan)
                        Spacer()
                        if pluginSourceManager.isCheckingUpdates {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(pluginSourceManager.isCheckingUpdates)
            }
        }
    }

    private func infoRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var pluginId: String? {
        SandboxPluginCatalog.platform(for: liveType)?.pluginId
    }

    private var installedVersion: String? {
        guard let pluginId else { return nil }
        return pluginSourceManager.installedVersion(for: pluginId)
    }

    private var latestVersion: String? {
        guard let pluginId else { return nil }
        return pluginSourceManager.latestVersion(for: pluginId)
    }

    private var hasUpdate: Bool {
        guard let pluginId else { return false }
        return pluginSourceManager.hasUpdate(for: pluginId)
    }

    private var latestChangelog: [String] {
        guard let pluginId else { return [] }
        return pluginSourceManager.latestRemoteItemsByPluginId[pluginId]?.changelog ?? []
    }

    @ViewBuilder
    private func statusBadge(_ status: FeatureStatus) -> some View {
        switch status {
        case .available:
            HStack(spacing: 4) {
                Circle()
                    .fill(.green)
                    .frame(width: 8, height: 8)
                Text("可用")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            }
        case .partial(let reason):
            HStack(spacing: 4) {
                Circle()
                    .fill(.orange)
                    .frame(width: 8, height: 8)
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
        case .unavailable:
            HStack(spacing: 4) {
                Circle()
                    .fill(.gray)
                    .frame(width: 8, height: 8)
                Text("不可用")
                    .font(.subheadline)
                    .foregroundStyle(.gray)
            }
        }
    }
}

private extension PlatformFeature {
    var iosKubaiStyle: (name: KubaiIconName, palette: AngelLiveSettingIconPalette) {
        switch self {
        case .categories: (.grid, .brandCoral)
        case .rooms: (.listView, .systemBlue)
        case .playback: (.play, .messageGreen)
        case .search: (.search, .skyCyan)
        case .roomDetail: (.contactBook, .violet)
        case .liveState: (.radio, .tangerine)
        case .shareResolve: (.link, .mintTeal)
        case .danmaku: (.messageSquare, .amberOrange)
        case .homeFeed: (.home, .rosePink)
        case .vod: (.clapperboard, .indigo)
        }
    }
}

#Preview {
    PlatformCapabilitySheet(liveType: .placeholder)
}
