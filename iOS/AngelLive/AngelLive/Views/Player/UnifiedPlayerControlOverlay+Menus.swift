import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import UIKit
#if canImport(KSPlayer)
import KSPlayer
#endif

extension UnifiedPlayerControlOverlay {
    // MARK: - Quality Menu

    var qualityMenu: some View {
        Button {
            qualityPanelBinding.wrappedValue = true
        } label: {
            let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            let width = ("清晰度清晰度" as NSString).size(withAttributes: [.font: font]).width
            PlayerName(viewModel.currentPlayQualityString, font: font, maximumWidth: width)
                .foregroundStyle(.white)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, isFullscreen ? 12 : 10)
                .frame(minWidth: PlayerChrome.controlSize, minHeight: PlayerChrome.controlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("线路与清晰度")
        .accessibilityValue(viewModel.currentPlayQualityString)
    }

    // MARK: - Scale Mode Menu

    var scaleModeMenu: some View {
        Menu {
            ForEach(VideoScaleMode.allCases, id: \.rawValue) { mode in
                Button {
                    scaleModeBinding.wrappedValue = mode
                    PlayerSettingModel().videoScaleMode = mode
                    bridge.applyScaleMode?(mode)
                } label: {
                    Label {
                        Text(mode.title)
                    } icon: {
                        Image(systemName: scaleModeBinding.wrappedValue == mode ? "checkmark" : mode.iconName)
                    }
                }
            }
        } label: {
            chromeSymbol(KubaiLineIcon(.ratio, progress: 0, size: 21, strokeWidth: 2.1, color: .white))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("画面比例")
        .tint(.primary)
    }
}
