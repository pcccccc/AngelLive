import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct TVPlatformAppearanceSyncDetail: View {
    let onBack: () -> Void
    @Environment(\.usesFullUI) private var usesFullUI
    @ObservedObject private var master = PlatformCredentialSyncService.shared
    @AppStorage(PlatformAppearanceSyncService.settingKey) private var enabled = true
    private let status = PlatformAppearanceSyncService.status

    var body: some View {
        TVAccountSyncPanel(
            title: "平台页外观同步",
            subtitle: master.iCloudSyncEnabled
                ? "通过 iCloud 同步平台页的外观设置。"
                : "请先在「数据同步」中开启 iCloud 自动同步。"
        ) {
            Group {
                if usesFullUI {
                    TVSettingToggleRow("iCloud 外观同步", isOn: $enabled)
                } else {
                    Toggle("iCloud 外观同步", isOn: $enabled)
                        .frame(minHeight: TVFullUILayout.defaultControlHeight)
                }
            }
            .disabled(!master.iCloudSyncEnabled)
            .accessibilityIdentifier("platform.appearance.sync.toggle")

            Button {
                Task { await PlatformAppearanceSyncService.shared.sync() }
            } label: {
                TVAppearanceControlLabel("立即同步外观", value:
                    PlatformAppearanceSyncStateLabel(enabled: enabled, masterEnabled: master.iCloudSyncEnabled),
                    hasChevron: false)
            }
            .frame(minHeight: TVFullUILayout.defaultControlHeight)
            .disabled(!master.iCloudSyncEnabled || !enabled || status.isSyncing)
            .accessibilityIdentifier("platform.appearance.sync.now")

            Button("返回", systemImage: "chevron.left", action: onBack)
                .frame(minHeight: TVFullUILayout.defaultControlHeight)
        }
        .onExitCommand(perform: usesFullUI ? nil : onBack)
        .tvFullUIBackCommand(enabled: usesFullUI, perform: onBack)
    }
}
