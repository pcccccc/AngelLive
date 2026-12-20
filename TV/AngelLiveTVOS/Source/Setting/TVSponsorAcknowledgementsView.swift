import AngelLiveCore
import SharedAssets
import SwiftUI

struct TVSponsorAcknowledgementsView: View {
    let onClose: () -> Void
    @FocusState private var backButtonFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text("赞助商")
                    .font(TVFullUIType.pageTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(SponsorAcknowledgements.introduction)
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

            TVSponsorAcknowledgementsList()
                .frame(maxHeight: .infinity)

            Button("返回", action: onClose)
                .focused($backButtonFocused)
                .padding(.top, 16)
        }
        .frame(maxWidth: 1500, maxHeight: .infinity)
        .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
        .padding(.vertical, TVFullUILayout.verticalSafeArea)
        .ignoresSafeArea(.container)
        .defaultFocus($backButtonFocused, true)
    }
}

private struct TVSponsorAcknowledgementsList: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 60) {
                TVSponsorQRCodeCard(
                    image: TVSponsorQRCodes.packyCode,
                    caption: "扫码注册 PackyCode"
                )
                TVPackyCodeSponsorContent()
            }

            Divider()
                .padding(.vertical, 20)

            HStack(spacing: 60) {
                TVSponsorQRCodeCard(
                    image: TVSponsorQRCodes.ksPlayer,
                    caption: "扫码查看 KSPlayer 项目"
                )
                TVKSPlayerSponsorContent()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TVPackyCodeSponsorContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image.shared(SponsorAcknowledgements.packyCodeBanner)
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .frame(height: 64)
                .foregroundStyle(.primary)
                .accessibilityLabel("PackyCode")
                .accessibilityAddTraits(.isHeader)
            Text(SponsorAcknowledgements.packyCodeThanks)
                .font(TVFullUIType.panelSection)
            Text(SponsorAcknowledgements.packyCodeDescription)
                .font(TVFullUIType.body)
                .foregroundStyle(.secondary)
                .tvReadableCopy(maxWidth: nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TVKSPlayerSponsorContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: "KSPlayer")
                .font(.system(size: 48, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(SponsorAcknowledgements.ksPlayerAcknowledgement)
                .font(TVFullUIType.panelSection)
            Text(SponsorAcknowledgements.ksPlayerThanks)
                .font(TVFullUIType.body)
                .foregroundStyle(.secondary)
                .tvReadableCopy(maxWidth: nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TVSponsorQRCodeCard: View {
    let image: UIImage?
    let caption: LocalizedStringKey

    var body: some View {
        VStack(spacing: 8) {
            if let image {
                Image(uiImage: image)
                    .tvFullUIQRCode()
                    .accessibilityLabel("二维码")
                Text(caption)
                    .font(TVFullUIType.badge)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("暂时无法生成二维码")
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(.secondary)
                    .frame(width: 320, height: 320)
            }
        }
        .frame(width: 320)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
    }
}

private enum TVSponsorQRCodes {
    static let packyCode = TVURLQRCode.makeImage(for: SponsorAcknowledgements.packyCodeURL)
    static let ksPlayer = TVURLQRCode.makeImage(for: SponsorAcknowledgements.ksPlayerURL)
}
