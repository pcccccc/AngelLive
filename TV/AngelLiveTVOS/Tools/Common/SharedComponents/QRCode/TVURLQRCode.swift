import AngelLiveCore
import SwiftUI

/// SharedQRCodeRenderer 已将四模块静区包含在位图内，显示时不再叠加白边。
struct TVRenderedQRCodeImage: View {
    let image: UIImage
    var side: CGFloat = 304

    var body: some View {
        Image(uiImage: image)
            .renderingMode(.original)
            .interpolation(.none)
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
    }
}

struct TVRenderedQRCode: View {
    let payload: String
    var side: CGFloat = 304
    var failureMessage: LocalizedStringKey = "暂时无法生成二维码"

    var body: some View {
        TVQRCodeContent(payload: payload, side: side) { image in
            if let image {
                image
            } else {
                Text(failureMessage)
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(.secondary)
                    .tvReadableCopy(maxWidth: side, centered: true)
                    .accessibilityValue(Text(failureMessage))
            }
        }
        .frame(width: side, height: side)
    }
}

struct TVQRCodeContent<Content: View>: View {
    let payload: String
    var side: CGFloat = 304
    @ViewBuilder let content: (TVRenderedQRCodeImage?) -> Content
    @Environment(\.displayScale) private var displayScale
    @State private var result: (request: Request, image: UIImage?)?

    private struct Request: Equatable {
        let payload: String
        let pixelSize: Int
    }

    var body: some View {
        let request = Request(payload: payload, pixelSize: Int((side * displayScale).rounded()))
        Group {
            if let result, result.request == request {
                content(result.image.map { TVRenderedQRCodeImage(image: $0, side: side) })
            } else {
                ProgressView()
                    .accessibilityLabel("正在生成二维码")
                    .frame(width: side, height: side)
            }
        }
        .task(id: request) {
            guard result?.request != request else { return }
            let image = await SharedQRCodeRenderer.uiImage(request.payload, pixelSize: request.pixelSize)
            guard !Task.isCancelled else { return }
            result = (request, image)
        }
    }
}
