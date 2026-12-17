import SwiftUI
import AngelLiveDependencies

struct TVPlayerStatisticsPanel: View {
    @ObservedObject var playerCoordinator: KSVideoPlayer.Coordinator
    let qualityTitle: String?
    let streamURL: URL?
    let onClose: () -> Void

    @Environment(\.usesFullUI) private var usesFullUI
    #if DEBUG
    @Environment(\.tvUIAuditStatistics) private var usesSampleMetrics
    #endif
    @FocusState private var isCloseButtonFocused: Bool

    init(
        playerCoordinator: KSVideoPlayer.Coordinator,
        qualityTitle: String? = nil,
        streamURL: URL? = nil,
        onClose: @escaping () -> Void
    ) {
        self.playerCoordinator = playerCoordinator
        self.qualityTitle = qualityTitle
        self.streamURL = streamURL
        self.onClose = onClose
    }

    var body: some View {
        Group {
            if usesFullUI {
                VStack(alignment: .leading, spacing: 20) {
                    TVPlayerPanelHeader(title: Text("视频信息统计"), subtitle: Text("实时查看当前解码、码率和播放性能。")) {
                        TVPlayerPanelCloseButton(isFocused: isCloseButtonFocused, isBack: true, action: onClose)
                            .focused($isCloseButtonFocused)
                    }
                    ScrollView(showsIndicators: false) {
                        information.padding(.horizontal, 12).padding(.top, 6)
                    }
                    .contentMargins(.bottom, 32, for: .scrollContent)
                    .focusSection()
                    .padding(.horizontal, -12)
                }
                .monospacedDigit()
                .tvPlayerPanelSurface()
            } else {
                legacyPanel
            }
        }
        .onAppear { isCloseButtonFocused = true }
    }

    private var information: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { _ in
            VStack(alignment: .leading, spacing: usesFullUI ? 12 : 20) {
                streamInfoSection

                if let playerLayer = playerCoordinator.playerLayer {
                    videoInfoSection(playerLayer: playerLayer)
                    performanceInfoSection(playerLayer: playerLayer)
                } else {
                    #if DEBUG
                    if usesSampleMetrics {
                        videoSection(type: "SDR", decoder: "硬件解码", size: "1920 x 1080")
                        performanceSection(fps: "60.0 fps", dropped: "0", sync: "0.003 s",
                                           speed: usesFullUI ? "1.5 MiB/s" : "1.5MiB/s",
                                           videoRate: formatBitrate(8_000_000), audioRate: formatBitrate(192_000))
                    } else {
                        loadingState
                    }
                    #else
                    loadingState
                    #endif
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var legacyPanel: some View {
        VStack(alignment: .leading, spacing: 24) {
            header

            information

            Spacer(minLength: 0)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .adaptiveGlassEffectRoundedRect(cornerRadius: 28)
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("视频信息统计")
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(.white)

                Text("实时查看当前解码、码率和播放性能。")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }

            Spacer(minLength: 8)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
            }
            .buttonStyle(TVPanelCloseButtonStyle(isFocused: isCloseButtonFocused))
            .focused($isCloseButtonFocused)
            .accessibilityLabel("关闭统计信息")
        }
    }

    private var currentPlayerType: MediaPlayerProtocol.Type {
        if let player = playerCoordinator.playerLayer?.player {
            return type(of: player)
        }
        return KSOptions.firstPlayerType
    }

    private var streamInfoSection: some View {
        sectionCard(title: "当前流", systemImage: "dot.radiowaves.left.and.right") {
            StatisticsRow(title: "播放方案", value: Self.playerDisplayName(for: currentPlayerType))

            if let qualityTitle, !qualityTitle.isEmpty {
                StatisticsRow(title: "当前清晰度", value: qualityTitle)
            }

            if let streamURL {
                StatisticsRow(title: "流协议", value: Self.streamProtocol(for: streamURL))
                StatisticsRow(title: "流地址", value: Self.formatStreamURL(streamURL))
            }
        }
    }

    @ViewBuilder
    private var loadingState: some View {
        let loading = VStack(alignment: .leading, spacing: 12) {
            ProgressView()
                .tint(.white)
            Text("正在读取播放器统计信息...")
                .font(.system(size: usesFullUI ? 23 : 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        if usesFullUI {
            loading.tvInnerGroupSurface(cornerRadius: 16)
        } else {
            loading.adaptiveGlassEffectRoundedRect(cornerRadius: 22)
        }
    }

    @ViewBuilder
    private func videoInfoSection(playerLayer: KSPlayerLayer) -> some View {
        let videoTrack = playerLayer.player.tracks(mediaType: .video).first { $0.isEnabled }
        let videoType = (videoTrack?.dynamicRange ?? .sdr).description
        let decodeType = playerLayer.options.videoDecodeType.rawValue
        let naturalSize = playerLayer.player.naturalSize
        let sizeText: String? = naturalSize.width > 0 && naturalSize.height > 0
            ? "\(Int(naturalSize.width)) x \(Int(naturalSize.height))"
            : nil

        videoSection(type: videoType, decoder: decodeType, size: sizeText)
    }

    private func videoSection(type: String, decoder: String, size: String?) -> some View {
        sectionCard(title: "视频信息", systemImage: "film") {
            StatisticsRow(title: "视频类型", value: type)
            StatisticsRow(title: "解码方式", value: decoder)
            if let size {
                StatisticsRow(title: "视频尺寸", value: size)
            }
        }
    }

    @ViewBuilder
    private func performanceInfoSection(playerLayer: KSPlayerLayer) -> some View {
        let dynamicInfo = playerLayer.player.dynamicInfo
        let fpsText = String(format: "%.1f fps", dynamicInfo.displayFPS)
        let droppedFrames = dynamicInfo.droppedVideoFrameCount + dynamicInfo.droppedVideoPacketCount
        let syncText = String(format: "%.3f s", dynamicInfo.audioVideoSyncDiff)
        let bytesPerSecond = Int64(dynamicInfo.networkSpeed)
        let networkSpeed = usesFullUI
            ? Self.formatBytes(bytesPerSecond, networkRate: true)
            : Self.formatBytes(bytesPerSecond) + "/s"
        let videoBitrate = formatBitrate(Int64(dynamicInfo.videoBitrate))
        let audioBitrate = formatBitrate(Int64(dynamicInfo.audioBitrate))

        performanceSection(fps: fpsText, dropped: "\(droppedFrames)", sync: syncText, speed: networkSpeed,
                           videoRate: videoBitrate, audioRate: audioBitrate)
    }

    private func performanceSection(fps: String, dropped: String, sync: String, speed: String,
                                    videoRate: String, audioRate: String) -> some View {
        sectionCard(title: "性能信息", systemImage: "speedometer") {
            StatisticsRow(title: "显示帧率", value: fps)
            StatisticsRow(title: "丢帧数", value: dropped)
            StatisticsRow(title: "音视频同步", value: sync)
            StatisticsRow(title: "网络速度", value: speed)
            StatisticsRow(title: "视频码率", value: videoRate)
            StatisticsRow(title: "音频码率", value: audioRate)
        }
    }

    private func sectionCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let card = VStack(alignment: .leading, spacing: usesFullUI ? 16 : 18) {
            Label(title, systemImage: systemImage)
                .font(usesFullUI ? TVFullUIType.groupHeader : .system(size: 24, weight: .semibold))
                .foregroundStyle(usesFullUI ? TVFullUISurface.groupHeader : .white)

            VStack(alignment: .leading, spacing: usesFullUI ? 10 : 12) {
                content()
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, usesFullUI ? 16 : 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        return Group {
            if usesFullUI {
                card.modifier(TVStatisticsCardSurface())
            } else {
                card.adaptiveGlassEffectRoundedRect(cornerRadius: 22)
            }
        }
    }

    private static func playerDisplayName(for playerType: MediaPlayerProtocol.Type) -> String {
        let name = String(describing: playerType)
        return name.replacingOccurrences(of: "AngelLiveDependencies.", with: "")
    }

    private static func streamProtocol(for url: URL) -> String {
        let lowercasedPath = url.path.lowercased()
        if lowercasedPath.contains(".m3u8") {
            return "HLS"
        }
        if lowercasedPath.contains(".flv") {
            return "FLV"
        }
        return url.scheme?.uppercased() ?? "未知"
    }

    private static func formatStreamURL(_ url: URL) -> String {
        let host = url.host() ?? url.host ?? url.absoluteString
        let lastPathComponent = url.lastPathComponent
        guard !lastPathComponent.isEmpty else { return host }

        if lastPathComponent.count <= 36 {
            return "\(host)/\(lastPathComponent)"
        }

        let prefix = lastPathComponent.prefix(16)
        let suffix = lastPathComponent.suffix(12)
        return "\(host)/\(prefix)...\(suffix)"
    }

    private func formatBitrate(_ bitsPerSecond: Int64) -> String {
        guard usesFullUI else { return Self.formatBytes(bitsPerSecond) + "ps" }
        guard bitsPerSecond >= 0 else { return "—" }
        if bitsPerSecond >= 1_000_000 {
            return String(format: "%.1f Mbps", Double(bitsPerSecond) / 1_000_000)
        }
        return String(format: "%.1f Kbps", Double(bitsPerSecond) / 1_000)
    }

    private static func formatBytes(_ bytes: Int64, networkRate: Bool = false) -> String {
        let kb = Double(bytes) / 1024.0
        if kb < 1024 {
            return String(format: networkRate ? "%.1f KiB/s" : "%.1fK", kb)
        }

        let mb = kb / 1024.0
        if mb < 1024 {
            return String(format: networkRate ? "%.1f MiB/s" : "%.1fM", mb)
        }

        let gb = mb / 1024.0
        return String(format: networkRate ? "%.1f GiB/s" : "%.1fG", gb)
    }
}

private struct TVStatisticsCardSurface: ViewModifier {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content
            .background(TVFullUISurface.cardFill, in: shape)
            .overlay {
                shape.strokeBorder(
                    isFocused ? .white.opacity(0.38) : TVFullUISurface.cardBorder,
                    lineWidth: isFocused ? 1.5 : 1 / max(displayScale, 1)
                )
                .allowsHitTesting(false)
            }
            .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
            .accessibilityElement(children: .combine)
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
    }
}

private struct StatisticsRow: View {
    @Environment(\.usesFullUI) private var usesFullUI
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 16) {
            Text(title)
                .font(usesFullUI ? TVFullUIType.cardMeta.monospacedDigit() : .system(size: 20, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .fixedSize(horizontal: usesFullUI, vertical: false)

            Spacer()

            Text(value)
                .font(.system(size: usesFullUI ? 23 : 20, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

#if DEBUG
extension EnvironmentValues {
    @Entry var tvUIAuditStatistics = false
}
#endif
