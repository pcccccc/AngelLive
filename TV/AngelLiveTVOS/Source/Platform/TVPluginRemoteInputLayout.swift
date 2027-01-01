import SwiftUI
import AngelLiveCore

struct TVPluginRemoteInputLayout<Form: View>: View {
    var showingGuideInput = false
    @ViewBuilder let form: () -> Form

    var body: some View {
        HStack(alignment: .center, spacing: 64) {
            GeometryReader { geometry in
                ScrollView {
                    form()
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollClipDisabled()
            }
            TVPluginRemoteInputPanel()
                .opacity(showingGuideInput ? 0 : 1)
                .accessibilityHidden(showingGuideInput)
        }
        .frame(maxWidth: 1440)
        .padding(.horizontal, TVPluginLayout.pageMargin)
        .padding(.vertical, TVPluginLayout.topMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background { TVCanvasBackground() }
        .preferredColorScheme(.dark)
    }
}

private struct TVPluginRemoteInputPanel: View {
    @Environment(AppState.self) private var appViewModel
    @Environment(\.scenePhase) private var scenePhase
    private let side: CGFloat = 304
    private let inset: CGFloat = 28

    var body: some View {
        let service = appViewModel.remoteInputService
        VStack(alignment: .center, spacing: 16) {
            Text("手机扫码输入")
                .font(TVTypography.panelSection)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            if service.isRunning && !service.localIPAddress.isEmpty {
                let urlString = "http://\(service.localIPAddress):\(service.port)/config"
                TVRenderedQRCode(payload: urlString, side: side)
                    .accessibilityLabel("扫码用手机输入")
                Text(verbatim: urlString)
                    .font(TVTypography.cardMeta)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .tvReadableCopy(maxWidth: side, centered: true)
                    .fixedSize(horizontal: false, vertical: true)
            } else if service.isStarting {
                ProgressView("正在启动远程输入…")
                    .font(TVTypography.cardMeta)
                    .frame(width: side, height: side)
            } else {
                VStack(spacing: TVPluginLayout.actionSpacing) {
                    Text("暂时无法扫码，请检查网络连接。")
                        .font(TVTypography.cardMeta)
                        .foregroundStyle(.secondary)
                        .tvReadableCopy(maxWidth: side, centered: true)
                    Button("重试", action: service.refreshNetworkAddressIfNeeded)
                        .buttonStyle(TVPillButtonStyle(idleFill: TVSurface.cardFill))
                        .focusEffectDisabled()
                }
                .frame(width: side, height: side)
            }
        }
        .padding(inset)
        .frame(width: side + 2 * inset)
        .tvInnerGroupSurface(cornerRadius: 16 + inset)
        .focusSection()
        .onAppear { service.refreshNetworkAddressIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { service.refreshNetworkAddressIfNeeded() }
        }
    }
}
