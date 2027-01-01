import SwiftUI
import AngelLiveCore
import AngelLiveDiagnosticsUI
import AngelLiveDependencies
import Kingfisher
import SharedAssets

// MARK: - Settings Navigation

struct MacSettingsAppearanceLinks: View {
    let appearanceDisabled: Bool
    let showAppearance: () -> Void
    let showTranslation: () -> Void

    var body: some View {
        platformAppearanceRow.disabled(appearanceDisabled)
        translationSettingRow
    }

    var translationSettingRow: some View {
        Button {
            showTranslation()
        } label: {
            PanelNavigationRow(
                title: "翻译与字幕",
                subtitle: "翻译标题、弹幕和实时字幕"
            ) {
                MacSettingsRowIcon(icon: .languages, palette: .indigo)
            }
        }
        .buttonStyle(.plain)
    }

    var platformAppearanceRow: some View {
        Button {
            showAppearance()
        } label: {
            PanelNavigationRow(title: "配置页外观", subtitle: "调整平台卡片、背景与顺序") {
                MacSettingsRowIcon(icon: .sparkles, palette: .brandCoral)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.platformAppearance")
    }
}

struct MacSettingsSyncLink: View {
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            PanelNavigationRow(
                title: "同步管理",
                subtitle: "iCloud 自动同步、手动上传/下载"
            ) {
                MacSettingsRowIcon(icon: .cloudSync, palette: .skyCyan)
            }
        }
        .buttonStyle(.plain)
    }
}
