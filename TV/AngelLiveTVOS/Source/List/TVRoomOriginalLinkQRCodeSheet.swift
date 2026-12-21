import AngelLiveCore
import SharedAssets
import SwiftUI

struct TVRoomOriginalLinkQRCodeSheet: View {
    let room: LiveModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @FocusState private var closeFocused: Bool
    @State private var backSource = UUID()
    @State private var result: (request: Request, phase: Phase)?

    private struct Request: Equatable {
        let room: LiveModel
        let userID: String
        let pixelSize: Int
    }

    private enum Phase {
        case loading
        case ready(URL, UIImage)
        case failed(LocalizedStringKey)
    }

    private var request: Request {
        // LiveModel 的相等性只包含平台和房间，原链接还可能使用用户 ID。
        Request(room: room, userID: room.userId, pixelSize: Int((304 * displayScale).rounded()))
    }

    private var phase: Phase {
        guard let result, result.request == request else { return .loading }
        return result.phase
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
        .background(.thinMaterial)
        .defaultFocus($closeFocused, true)
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(source: backSource) { dismiss() }
        .onAppear {
            let close = dismiss
            TVBackCommandInput.beginModal(backSource) { close() }
        }
        .onDisappear { TVBackCommandInput.endModal(backSource) }
        .task(id: request) { [request] in
            guard result?.request != request else { return }
            let url = await PlatformHostBehavior.resolveOriginalRoomURL(for: request.room)
            guard !Task.isCancelled else { return }
            guard let url else {
                result = (request, .failed("当前资源未提供原链接"))
                return
            }
            let image = await SharedQRCodeRenderer.uiImage(url.absoluteString, pixelSize: request.pixelSize)
            guard !Task.isCancelled else { return }
            result = (request, image.map { .ready(url, $0) } ?? .failed("无法生成原链接二维码"))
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
            if !DirectStreamPlatformIdentity.isDirectStream(room.liveType) {
                Text(room.userName.orDash)
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .tvReadableCopy(centered: true)
            }
        }
    }

    @ViewBuilder
    private var codePanel: some View {
        if case .ready(_, let image) = phase {
            TVRenderedQRCodeImage(image: image)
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
            .frame(width: 304, height: 304)
            .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
