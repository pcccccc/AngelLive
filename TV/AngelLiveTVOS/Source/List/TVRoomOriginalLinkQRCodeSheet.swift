import AngelLiveCore
import SharedAssets
import SwiftUI

struct TVRoomOriginalLinkQRCodeSheet: View {
    let room: LiveModel

    @Environment(\.dismiss) private var dismiss
    @FocusState private var closeFocused: Bool
    @State private var backSource = UUID()
    @State private var phase: Phase

    private enum Phase {
        case loading
        case ready(URL, UIImage)
        case failed(LocalizedStringKey)

        static func resolved(_ url: URL?) -> Self {
            guard let url else { return .failed("当前资源未提供原链接") }
            guard let image = TVURLQRCode.makeImage(for: url) else { return .failed("无法生成原链接二维码") }
            return .ready(url, image)
        }
    }

    init(room: LiveModel) {
        self.room = room
        if !PlaylistPlatformIdentity.isPlaylist(room.liveType),
           let url = PlatformHostBehavior.externalRoomURL(for: room.liveType, roomId: room.roomId, userId: room.userId) {
            _phase = State(initialValue: .resolved(url))
        } else {
            _phase = State(initialValue: .loading)
        }
    }

    var body: some View {
        VStack(spacing: 28) {
            roomInfo
            codePanel
            instructions
            Button {
                TVBackCommandInput.markModalClosing(backSource)
                dismiss()
            } label: {
                Text("关闭")
                    .font(TVFullUIType.cardTitle)
                    .tvReadableCopy(maxWidth: nil, centered: true)
            }
            .focused($closeFocused)
            .accessibilityIdentifier("originalLink.close")
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: 1120)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .defaultFocus($closeFocused, true)
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(source: backSource) { dismiss() }
        .onAppear {
            let close = dismiss
            TVBackCommandInput.beginModal(backSource) { close() }
        }
        .onDisappear { TVBackCommandInput.endModal(backSource) }
        .task(id: room.id) {
            guard case .loading = phase else { return }
            let url = await PlatformHostBehavior.resolveOriginalRoomURL(for: room)
            guard !Task.isCancelled else { return }
            phase = .resolved(url)
        }
    }

    private var roomInfo: some View {
        VStack(spacing: 12) {
            Text(LiveParseTools.getLivePlatformName(room.liveType))
                .font(TVFullUIType.badge)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .tvReadableCopy(centered: true)
            Text(room.roomTitle.orDash)
                .font(TVFullUIType.sectionTitle)
                .lineLimit(2)
                .tvReadableCopy(centered: true)
                .accessibilityAddTraits(.isHeader)
            Text(room.userName.orDash)
                .font(TVFullUIType.cardMeta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .tvReadableCopy(centered: true)
        }
    }

    @ViewBuilder
    private var codePanel: some View {
        if case .ready(_, let image) = phase {
            Image(uiImage: image)
                .tvFullUIQRCode()
                .accessibilityLabel("原链接二维码")
        } else {
            Group {
                if case .loading = phase {
                    ProgressView()
                        .tint(.black)
                        .accessibilityLabel("正在获取原链接")
                } else {
                    KubaiLineIcon(.triangleAlert, progress: 0, size: 48, strokeWidth: 2.1, color: .black)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 320, height: 320)
            .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    private var instructions: some View {
        VStack(spacing: 12) {
            if case .failed(let message) = phase {
                Text(message)
                    .tvReadableCopy(centered: true)
            } else {
                Text("使用手机相机或浏览器扫码打开原链接")
                    .foregroundStyle(.secondary)
                    .tvReadableCopy(centered: true)
            }
            Text(verbatim: linkText)
                .font(TVFullUIType.cardMeta.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1, reservesSpace: true)
                .truncationMode(.middle)
                .tvReadableCopy(centered: true)
                .accessibilityHidden(linkText.isEmpty)
        }
        .font(TVFullUIType.body)
    }

    private var linkText: String {
        guard case .ready(let url, _) = phase else { return "" }
        return url.absoluteString
    }
}
