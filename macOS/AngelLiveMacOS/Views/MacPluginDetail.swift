import AppKit
import SharedAssets
import SwiftUI
import AngelLiveCore

struct MacPluginDetail: View {
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginAvailabilityService.self) private var availability
    @ObservedObject private var credentials = PlatformCredentialSyncService.shared
    let item: MacManagedPlugin
    let canOperate: Bool
    let isSuccessful: Bool
    let action: (UUID?) -> Void
    let uninstall: () -> Void
    let login: () -> Void
    @State private var features: [PlatformFeature] = []
    @State private var isUpdatingVersion = false
    @State private var versionErrorMessage: String?

    private var versionInfo: PluginVersionManagementInfo {
        _ = availability.catalogRevision
        _ = manager.latestRemoteItemsByPluginId
        return manager.versionManagementInfo(for: item.id)
    }
    private var version: String { versionInfo.activeVersion ?? manager.installedVersion(for: item.id) ?? item.remote?.item.version ?? "未知" }
    private var phase: PluginManagementRowPhase {
        item.phase(in: manager, isSuccessful: isSuccessful)
    }
    private var needsLogin: Bool { availability.requiresLogin(for: item.id, remote: item.remote) }
    private var verifiedCurrent: Bool {
        guard !versionInfo.isPinned, item.installed, !manager.hasUpdate(for: item.id),
              manager.latestVersion(for: item.id) != nil, let source = item.sourceURL,
              case .healthy = manager.health(for: source) else { return false }
        return true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MacPluginLayout.sectionSpacing) {
                MacPluginDetailHero(
                    item: item, phase: phase, version: version,
                    pinnedVersion: versionInfo.pinnedVersion,
                    remoteUpdateWhilePinned: versionInfo.availableRemoteUpdateWhilePinned,
                    verifiedCurrent: verifiedCurrent, needsLogin: needsLogin,
                    canOperate: canOperate,
                    action: action
                )
                MacPluginDetailInformation(
                    version: version, capabilityCount: features.isEmpty ? nil : features.count,
                    needsLogin: needsLogin, loggedIn: credentials.isLoggedIn(pluginId: item.id),
                    installed: item.installed, canOperate: canOperate, login: login
                )
                if item.installed {
                    MacPluginDetailVersionManagement(
                        info: versionInfo,
                        canOperate: canOperate && !isUpdatingVersion,
                        errorMessage: versionErrorMessage,
                        onPinCurrent: {
                            guard let active = versionInfo.activeVersion else { return }
                            performVersionMutation { try manager.pinPlugin(pluginId: item.id, version: active) }
                        },
                        onUnpin: {
                            performVersionMutation { try manager.unpinPlugin(pluginId: item.id) }
                        },
                        onSwitchVersion: { target in
                            performVersionMutation { _ = try manager.rollbackPlugin(pluginId: item.id, to: target) }
                        }
                    )
                }
                if !features.isEmpty { MacPluginDetailCapabilities(features: features) }
                if item.installed { MacPluginDetailRemoval(canOperate: canOperate, uninstall: uninstall) }
            }
            .padding(MacPluginLayout.pageInset)
            .frame(maxWidth: 680, alignment: .leading).frame(maxWidth: .infinity)
        }
        .task(id: availability.catalogRevision) {
            let declarations = await Self.declaredFeatures(for: item.id)
            guard !Task.isCancelled else { return }
            features = declarations
        }
    }

    private func performVersionMutation(_ mutation: @escaping @MainActor () throws -> Void) {
        guard canOperate, !isUpdatingVersion else { return }
        versionErrorMessage = nil
        isUpdatingVersion = true
        Task {
            defer { isUpdatingVersion = false }
            do {
                try mutation()
                await availability.refresh()
            } catch {
                versionErrorMessage = error.localizedDescription
            }
        }
    }

    @concurrent
    private static func declaredFeatures(for id: String) async -> [PlatformFeature] {
        PlatformCapability.declaredFeatures(forPluginId: id) ?? []
    }
}

struct MacPluginDetailHero: View {
    let item: MacManagedPlugin
    let phase: PluginManagementRowPhase
    let version: String
    let pinnedVersion: String?
    let remoteUpdateWhilePinned: String?
    let verifiedCurrent: Bool
    let needsLogin: Bool
    let canOperate: Bool
    let action: (UUID?) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.title2.bold()).lineLimit(1).truncationMode(.tail)
                Text(item.sourceURL == nil ? "本地插件" : "来自 \(item.host)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 10) {
                    if phase == .idle {
                        if let pinnedVersion {
                            Label("已锁定版本 \(pinnedVersion)", systemImage: "lock.fill")
                                .foregroundStyle(.orange)
                                .monospacedDigit()
                        } else if verifiedCurrent {
                            Label("已是最新版本", systemImage: "checkmark.circle")
                                .foregroundStyle(.secondary)
                        } else { Text("当前版本 \(version)").foregroundStyle(.secondary) }
                    } else {
                        MacPluginActionButton(
                            item: item, phase: phase, large: true, isSelected: false,
                            canOperate: canOperate, action: action
                        )
                    }
                    if !item.installed && needsLogin {
                        Text("安装后需要登录").foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .font(.callout).padding(.top, 9)
                if let remoteUpdateWhilePinned {
                    Text("远端有新版本 \(remoteUpdateWhilePinned)，解除锁定后可更新")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        .padding(.top, 2)
                }
                if case .failed(let reason) = phase {
                    MacPluginInstallationFailure(reason: reason)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MacPluginIcon(pluginID: item.id, displayName: item.name, remoteIcon: item.remote?.item.icon, size: MacPluginLayout.detailIcon)
        }
        .padding(.leading, MacPluginLayout.cardInset)
    }
}

struct MacPluginDetailVersionManagement: View {
    let info: PluginVersionManagementInfo
    let canOperate: Bool
    let errorMessage: String?
    let onPinCurrent: () -> Void
    let onUnpin: () -> Void
    let onSwitchVersion: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MacPluginDetailGroup(title: "版本管理") {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            Text("当前生效")
                            if info.isPinned {
                                Label("已锁定", systemImage: "lock.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.14), in: Capsule())
                            }
                        }
                        Spacer(minLength: 8)
                        Text(info.activeVersion ?? "未知")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if info.isPinned {
                            Button("解除锁定", action: onUnpin)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(!canOperate)
                        } else if info.canPinActiveVersion {
                            Button("锁定当前版本", action: onPinCurrent)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(!canOperate)
                        }
                    }
                    .padding(.horizontal, MacPluginLayout.cardInset)
                    .frame(minHeight: 36)

                    if let candidate = info.rollbackCandidateVersion {
                        Divider().padding(.horizontal, MacPluginLayout.cardInset)
                        HStack(spacing: 12) {
                            Text(candidate == info.lastGoodVersion ? "上一可用版本" : "已缓存旧版本")
                            Spacer(minLength: 8)
                            Text(candidate)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("回滚") { onSwitchVersion(candidate) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(!canOperate)
                        }
                        .padding(.horizontal, MacPluginLayout.cardInset)
                        .frame(minHeight: 36)
                    }

                    if info.cachedVersions.count > 1 {
                        Divider().padding(.horizontal, MacPluginLayout.cardInset)
                        HStack(spacing: 12) {
                            Text("已缓存版本")
                            Spacer(minLength: 8)
                            Menu {
                                ForEach(info.cachedVersions, id: \.self) { candidate in
                                    Button {
                                        onSwitchVersion(candidate)
                                    } label: {
                                        let tags = versionTags(for: candidate)
                                        let suffix = tags.isEmpty ? "" : "（\(tags.joined(separator: "、"))）"
                                        Text("\(candidate)\(suffix)")
                                    }
                                    .disabled(candidate == info.activeVersion && info.pinnedVersion == candidate)
                                }
                            } label: {
                                Text("切换到已缓存版本（\(info.cachedVersions.count)）")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .disabled(!canOperate)
                        }
                        .padding(.horizontal, MacPluginLayout.cardInset)
                        .frame(minHeight: 36)
                    }
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.leading, MacPluginLayout.cardInset)
            } else if info.isPinned {
                Text("已锁定版本，自动更新与全部更新将跳过此插件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, MacPluginLayout.cardInset)
            }
        }
    }

    private func versionTags(for candidate: String) -> [String] {
        var tags: [String] = []
        if candidate == info.activeVersion { tags.append("当前") }
        if candidate == info.pinnedVersion { tags.append("已锁定") }
        if candidate == info.lastGoodVersion { tags.append("上一可用") }
        return tags
    }
}

struct MacPluginDetailInformation: View {
    let version: String
    let capabilityCount: Int?
    let needsLogin: Bool
    let loggedIn: Bool
    let installed: Bool
    let canOperate: Bool
    let login: () -> Void

    var body: some View {
        MacPluginDetailGroup(title: "信息") {
            VStack(spacing: 0) {
                MacPluginInformationRow(title: "版本", value: version)
                if let capabilityCount {
                    Divider().padding(.horizontal, MacPluginLayout.cardInset)
                    MacPluginInformationRow(title: "能力", value: "\(capabilityCount) 项")
                }
                Divider().padding(.horizontal, MacPluginLayout.cardInset)
                HStack {
                    Text("账号")
                    Spacer()
                    if needsLogin, installed, !loggedIn {
                        Button("登录…", action: login).disabled(!canOperate)
                    } else {
                        Text(needsLogin ? (loggedIn ? "已登录" : "安装后登录") : "不需要登录")
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.horizontal, MacPluginLayout.cardInset).frame(minHeight: 36)
            }
        }
    }
}

struct MacPluginInformationRow: View {
    let title: LocalizedStringKey
    let value: String
    var body: some View {
        HStack(spacing: 16) {
            Text(title)
            Spacer(minLength: 12)
            Text(value).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        .padding(.horizontal, MacPluginLayout.cardInset).frame(minHeight: 36)
    }
}

struct MacPluginDetailGroup<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: MacPluginLayout.titleGap) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.leading, MacPluginLayout.cardInset)
            content
                .modifier(MacPluginCardSurface())
        }
    }
}

private struct MacPluginCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: MacPluginLayout.cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: MacPluginLayout.cornerRadius)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    }
}

struct MacPluginDetailCapabilities: View {
    @Environment(\.layoutDirection) private var layoutDirection
    let features: [PlatformFeature]
    var body: some View {
        MacPluginDetailGroup(title: "支持") {
            MacPluginTagFlowLayout(spacing: MacPluginLayout.tagSpacing, layoutDirection: layoutDirection) {
                ForEach(features, id: \.rawValue) { feature in
                    Text(feature.displayName).font(.caption).lineLimit(1)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }
            .padding(MacPluginLayout.cardInset)
        }
    }
}

private struct MacPluginTagFlowLayout: Layout {
    let spacing: CGFloat
    let layoutDirection: LayoutDirection

    private struct Placement {
        let origins: [CGPoint]
        let size: CGSize
    }

    private func placement(width: CGFloat?, subviews: Subviews) -> Placement {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let naturalWidth = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
        let availableWidth = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? naturalWidth
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var contentWidth: CGFloat = 0
        for size in sizes {
            if x > 0 && x + size.width > availableWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            contentWidth = max(contentWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return Placement(origins: origins, size: CGSize(width: contentWidth, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        placement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placement = placement(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            let origin = placement.origins[index]
            let isRightToLeft = layoutDirection == .rightToLeft
            subview.place(
                at: CGPoint(x: isRightToLeft ? bounds.maxX - origin.x : bounds.minX + origin.x,
                            y: bounds.minY + origin.y),
                anchor: isRightToLeft ? .topTrailing : .topLeading,
                proposal: .unspecified
            )
        }
    }
}

struct MacPluginDetailRemoval: View {
    let canOperate: Bool
    let uninstall: () -> Void
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("卸载插件")
                Text("移除插件和本地数据，5 秒内可以撤销")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive, action: uninstall) {
                Text("卸载").foregroundStyle(.red)
            }
            .buttonStyle(.bordered)
            .disabled(!canOperate)
        }
        .padding(MacPluginLayout.cardInset)
        .modifier(MacPluginCardSurface())
    }
}
