import SwiftUI
import AngelLiveCore

@concurrent
func fetchPlaylistIconFile(_ instance: PlaylistInstance) async -> URL? {
    guard let iconURL = instance.iconURL, await PlaylistIconCache.fetch(iconURL: iconURL),
          !Task.isCancelled else { return nil }
    return PlaylistIconCache.cachedFileURL(for: instance)
}

struct PlaylistIconFile: Equatable {
    let url: URL
    let revision: UInt
}

private struct PlaylistIconView: View {
    let name: String
    let file: PlaylistIconFile?
    var size: CGFloat = 28
    @Environment(PluginAvailabilityService.self) private var availability
    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (request: Request, image: CGImage)?

    private struct Request: Equatable {
        let file: PlaylistIconFile?
        let maxPixelSize: Int
        let catalogRevision: UInt
    }

    var body: some View {
        let request = Request(
            file: file,
            maxPixelSize: Int((size * displayScale).rounded(.up)),
            catalogRevision: availability.catalogRevision
        )
        Group {
            if let loaded, loaded.request == request {
                Image(decorative: loaded.image, scale: displayScale)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Text(PlaylistIconCache.monogram(for: name))
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .tertiarySystemFill))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .accessibilityHidden(true)
        .task(id: request) {
            guard !Task.isCancelled else { return }
            guard let file = request.file else {
                loaded = nil
                return
            }
            let image = await LocalArtworkImageLoader.shared.thumbnail(
                for: file.url, maxPixelSize: request.maxPixelSize
            )
            guard !Task.isCancelled, request.catalogRevision == availability.catalogRevision else { return }
            loaded = image.map { (request, $0) }
        }
    }
}

private struct PlaylistListRow: View {
    let instance: PlaylistInstance
    let status: PlaylistRefreshStatus?

    /// 结构与插件订阅源行一致：标题 / 地址 / 状态三行。
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(instance.name)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("m3u 播放列表 · " + pluginSourceHost(instance.sourceURL))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 5) {
                // 图标与颜色沿用插件订阅源的健康状态标签。
                Image(systemName: statusSymbol)
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)
                Text(summary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var statusSymbol: String {
        if status?.lastErrorMessage != nil { return "exclamationmark.triangle" }
        return status?.channelCount == nil ? "questionmark.circle" : "checkmark.circle"
    }

    private var statusColor: Color {
        if status?.lastErrorMessage != nil { return .orange }
        return status?.channelCount == nil ? .secondary : .green
    }

    private var summary: String {
        if let error = status?.lastErrorMessage {
            return status?.fetchedAt == nil ? error : "刷新失败，正在使用上次的数据"
        }
        var parts: [String] = []
        if let count = status?.channelCount { parts.append("\(count) 个频道") }
        if let fetchedAt = status?.fetchedAt {
            parts.append(PlaylistIconCache.updatedText(fetchedAt))
        }
        return parts.isEmpty ? "尚未加载" : parts.joined(separator: " · ")
    }
}

struct PlaylistIconHeader: View {
    let name: String
    let iconFile: PlaylistIconFile?
    let summary: String
    let isLoading: Bool

    var body: some View {
        HStack(spacing: 12) {
            PlaylistIconView(name: name, file: iconFile, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if isLoading {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
