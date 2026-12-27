#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import AppKit
import ImageIO
import Kingfisher
import SharedAssets
import SwiftUI

struct MacVodWorkDetailView: View {
    let room: LiveModel
    let model: VodPlaybackModel
    @Environment(AppFavoriteModel.self) private var favorites
    let isSupported: Bool
    let presentation: MacPlaybackPresentation
    let onClose: @MainActor () -> Void
    let onRetry: () -> Void
    let onPlay: (VodEpisode, String?) -> Void

    @Environment(\.macPlayerAcceptsCommands) private var acceptsCommands
    @State private var window: NSWindow?
    @State private var isFullscreen = false
    @State private var sources: [VodPlaybackSource] = []
    @State private var sourceID: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if !isSupported {
                    AppEmptyStateView(icon: .film, tone: .neutral, surface: .page, title: "点播协议不兼容",
                                         message: "当前插件版本未提供受支持的点播能力。")
                } else if let detail = model.detail {
                    detailContent(detail)
                } else if let message = model.errorMessage {
                    AppEmptyStateView(icon: .film, tone: .neutral, surface: .page,
                                         title: String(localized: "无法加载作品"), message: message) {
                        Button("重试", action: onRetry)
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ProgressView("正在加载作品").arcLoadingStyle()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            toolbar
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .background(MacWindowProbe(window: $window))
        .macPlayerWindowState(window) {
            isFullscreen = window?.styleMask.contains(.fullScreen) == true
        }
        .macPlayerEscapeKey(isEnabled: acceptsCommands) { onClose() }
        .task(id: model.preferredEpisode?.id) {
            sources = []
            sourceID = nil
            guard let episode = model.preferredEpisode else { return }
            let available = try? await model.sources(for: episode)
            guard !Task.isCancelled else { return }
            sources = available ?? []
        }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            Button(action: onClose) {
                Image(systemName: isNavigation ? "chevron.backward" : "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .macPlayerGlass(in: Circle())
            .accessibilityLabel("关闭作品详情")
            .help(isNavigation ? "返回" : "关闭作品详情")
            .padding(.leading, MacPlayerChrome.inset)

            // Keep the AppKit drag view outside the button's hit area.
            if !isFullscreen {
                WindowDragArea()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(height: 32)
        .padding(.top, MacPlayerChrome.inset)
    }

    private var isNavigation: Bool {
        if case .navigation = presentation { return true }
        return false
    }

    private func detailContent(_ detail: VodWorkDetail) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            let wide = size.width >= 720
            let inset: CGFloat = size.width >= 960 ? 40 : wide ? 32 : 24
            let artwork = detail.heroArtwork(portrait: size.height > size.width, preferredEpisode: model.preferredEpisode)
            let height = detail.kind == .series ? min(520, max(360, size.height * 0.57)) : size.height * 0.78
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    MediaHeroStage(title: detail.title, metadata: detail.displayMetadata(formatTime: macPlayerTime),
                                   tags: detail.displayTags(sourceCount: sources.count), synopsis: detail.synopsis,
                                   titleFont: .system(size: 32, weight: .bold), height: height, inset: inset,
                                   topClearance: geometry.safeAreaInsets.top + 32 + MacPlayerChrome.inset * 2,
                                   landscape: size.width >= size.height, fitsPoster: artwork.fitsPoster) {
                        MacVodArtwork.sized(
                            path: artwork.url,
                            contentMode: artwork.fitsPoster ? .fit : .fill,
                            pluginId: detail.pluginID
                        )
                    } actions: {
                        let actions = Group {
                            if let episode = model.preferredEpisode {
                                Button { play(episode) } label: {
                                    actionLabel(detail.playTitle(for: episode, snapshot: model.progressSnapshot, formatTime: macPlayerTime),
                                                symbol: "play.fill")
                                        .font(Self.actionFont)
                                        .foregroundStyle(.black).padding(.horizontal, 16)
                                        .frame(height: Self.actionHeight)
                                        .background(.white, in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            } else {
                                AppEmptyStateView(icon: .film, tone: .neutral, surface: .overlay,
                                                     title: "暂无可播放内容")
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            OnDemandFavoriteButton(room: room, favorites: favorites) { title, symbol in
                                actionLabel(title, symbol: symbol)
                                    .font(Self.actionFont).foregroundStyle(.white)
                                    .padding(.horizontal, 16)
                                    .frame(height: Self.actionHeight)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .macPlayerGlass(in: Capsule())
                            .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75).allowsHitTesting(false) }
                            if sources.count > 1 { sourcePicker }
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { actions }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 10) { actions }
                        }
                    }
                    if let warning = model.progressWarning {
                        Text(verbatim: warning).font(.footnote).padding(.horizontal, inset)
                    }
                    if detail.kind == .series, !detail.episodes.isEmpty {
                        MacVodEpisodeList(detail: detail, snapshot: model.progressSnapshot,
                                          selectedEpisodeID: model.progressSnapshot?.lastEpisodeID,
                                          scrolls: false, gridWidth: wide ? size.width - 2 * inset : nil, onSelect: play)
                            .padding(.horizontal, inset)
                    }
                }
                .padding(.bottom, inset)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
    }

    private var sourcePicker: some View {
        Menu {
            Picker("播放线路", selection: $sourceID) {
                Text("默认").tag(nil as String?)
                ForEach(sources) { source in Text(verbatim: source.title).tag(Optional(source.id)) }
            }
        } label: {
            actionLabel(sources.first { $0.id == sourceID }?.title ?? "选择线路",
                        symbol: "point.3.connected.trianglepath.dotted")
                .font(Self.actionFont)
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: Self.actionHeight)
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .frame(height: Self.actionHeight)
        .macPlayerGlass(in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75).allowsHitTesting(false) }
        .accessibilityLabel("播放线路")
        .accessibilityValue(sources.first { $0.id == sourceID }?.title ?? "默认")
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
            Text(verbatim: title).lineLimit(1)
        }
    }

    private static let actionHeight: CGFloat = 32
    private static let actionFont = Font.system(size: 13, weight: .semibold)

    private func play(_ episode: VodEpisode) {
        onPlay(episode, episode.id == model.preferredEpisode?.id ? sourceID : nil)
    }
}

extension MacVodArtwork {
    @ViewBuilder
    static func sized(
        path: String?,
        contentMode: SwiftUI.ContentMode = .fill,
        pluginId: String? = nil
    ) -> some View {
        if let path, !path.isEmpty, let url = URL(string: path), !url.isFileURL {
            MacVodRemoteArtwork(url: url, contentMode: contentMode, pluginId: pluginId).id(url)
        } else {
            MacVodArtwork(path: path, contentMode: contentMode, pluginId: pluginId)
        }
    }
}

private struct MacVodRemoteArtwork: View {
    let url: URL
    let contentMode: SwiftUI.ContentMode
    var pluginId: String? = nil
    @Environment(\.displayScale) private var displayScale
    @State private var decodeSize: CGSize = .zero
    @State private var displayedImage: NSImage?
    @State private var failed = false

    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                GeometryReader { geometry in
                    let pixels = CGSize(width: geometry.size.width * displayScale,
                                        height: geometry.size.height * displayScale)
                    artwork
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .onChange(of: pixels, initial: true) { _, pixels in updateDecodeSize(for: pixels) }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var artwork: some View {
        if decodeSize != .zero, !failed {
            let requestedSize = decodeSize
            thumbnail
                .placeholder { placeholder }
                .onSuccess { result in
                    if decodeSize == requestedSize { displayedImage = result.image }
                }
                .onFailure { _ in
                    if decodeSize == requestedSize { failed = true }
                }
                .resizable()
                .aspectRatio(contentMode: contentMode)
        } else {
            placeholder
        }
    }

    private var thumbnail: KFImage {
        let image = KFImage.pluginURL(url, cacheKey: "mac.vod.thumbnail." + url.cacheKey, pluginId: pluginId)
        image.options.onlyLoadFirstFrame = true
        return image
            .setProcessor(MacVodArtworkDownsampler(pixels: decodeSize, fillsSlot: contentMode == .fill))
            .scaleFactor(1)
            .serialize(by: FormatIndicatedCacheSerializer.png)
            .cacheOriginalImage()
            .backgroundDecode()
            .loadDiskFileSynchronously(false)
    }

    private func updateDecodeSize(for pixels: CGSize) {
        guard pixels.width > 0, pixels.height > 0 else { return }
        let desired = CGSize(width: ceil(pixels.width * 1.25), height: ceil(pixels.height * 1.25))
        // Reuse the 25% headroom during live window resizing, including movement between displays.
        if pixels.width > decodeSize.width || pixels.height > decodeSize.height ||
            desired.width * 1.25 < decodeSize.width || desired.height * 1.25 < decodeSize.height {
            decodeSize = desired
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if let displayedImage {
            Image(nsImage: displayedImage).resizable().aspectRatio(contentMode: contentMode)
        } else {
            MediaArtworkPlaceholder()
        }
    }
}

private nonisolated struct MacVodArtworkDownsampler: ImageProcessor {
    let pixels: CGSize
    let fillsSlot: Bool
    var identifier: String { "MacVodArtwork(\(pixels),fill:\(fillsSlot))" }

    func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> NSImage? {
        switch item {
        case .data(let data):
            let flags = [kCGImageSourceShouldCache: false] as CFDictionary
            var target = pixels
            if let source = CGImageSourceCreateWithData(data as CFData, flags),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
               let height = properties[kCGImagePropertyPixelHeight] as? CGFloat {
                let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
                let sourceSize = (5...8).contains(orientation)
                    ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
                target = targetSize(for: sourceSize)
            }
            return DownsamplingImageProcessor(size: target).process(item: item, options: options)
        case .image(let image):
            // A cached original is an NSImage already. Resize its first frame without re-encoding it as PNG.
            guard let frame = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let sourceSize = CGSize(width: frame.width, height: frame.height)
            let target = targetSize(for: sourceSize)
            let firstFrame = NSImage(cgImage: frame, size: .zero)
            return target == sourceSize ? firstFrame : firstFrame.kf.resize(to: target)
        }
    }

    private func targetSize(for source: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return pixels }
        let widthScale = pixels.width / source.width
        let heightScale = pixels.height / source.height
        let scale = min(1, fillsSlot ? max(widthScale, heightScale) : min(widthScale, heightScale))
        // ImageIO rounds the short edge from the requested integral long edge.
        let longEdge = max(source.width, source.height)
        let pixelScale = ceil(longEdge * scale) / longEdge
        return CGSize(width: max(1, (source.width * pixelScale).rounded()),
                      height: max(1, (source.height * pixelScale).rounded()))
    }
}
#endif
