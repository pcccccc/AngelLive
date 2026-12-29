#if canImport(KSPlayer)
import AngelLiveDependencies
import SwiftUI
import UIKit

struct PlayerSeekReadout: View {
    let time: Double
    let duration: Double
    let preview: SeekPreviewState
    let isHorizontalVideo: Bool
    var isShortDrama = false

    var body: some View {
        let size = isHorizontalVideo ? CGSize(width: 128, height: 72) : CGSize(width: 72, height: 128)
        Group {
            if isShortDrama {
                let card = RoundedRectangle(cornerRadius: 10, style: .continuous)
                VStack(spacing: 8) {
                    previewImage
                        .frame(width: size.width)
                        .frame(maxHeight: size.height)
                        .clipShape(card)
                        .overlay { card.strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
                        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)

                    timeLabels
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background {
                            Capsule().fill(.black.opacity(0.58))
                                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                        }
                        .layoutPriority(1)
                }
            } else {
                timeLabels
                    .playerMediaText()
                    .overlay(alignment: .top) {
                        previewImage
                            .frame(width: size.width, height: size.height)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .alignmentGuide(.top) { $0[VerticalAlignment.bottom] + 8 }
                    }
            }
        }
        .padding(.horizontal, PlayerChrome.inset)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var timeLabels: some View {
        HStack(spacing: 0) {
            Text(playerTime(time))
                .foregroundStyle(.white)
            Text(" / \(playerTime(duration))")
                .fontWeight(isShortDrama ? .medium : .semibold)
                .foregroundStyle(.white.opacity(isShortDrama ? 0.72 : 0.68))
        }
        .font(.system(size: 28, weight: .semibold).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private var previewImage: some View {
        ZStack {
            Color.black
            switch preview {
            case .frame(let image, let actualTime):
                Image(uiImage: UIImage(cgImage: image)).resizable().scaledToFit()
                if abs(actualTime - time) > 0.5 {
                    Text("预览约 \(playerTime(actualTime))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(4)
                        .background(.black.opacity(0.7), in: Capsule())
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            case .unavailable:
                Text("暂无法预览").font(.caption).foregroundStyle(.white.opacity(0.8))
            case .idle, .loading:
                ProgressView().tint(.white)
            }
        }
    }
}
#endif
