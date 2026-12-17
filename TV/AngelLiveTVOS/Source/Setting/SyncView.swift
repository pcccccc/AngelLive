//
//  SyncView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/4/1.
//

import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct SyncView: View {
    @Environment(AppState.self) private var appViewModel
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @StateObject private var playerCoordinator = KSVideoPlayer.Coordinator()
    @State private var qrCodeStore = QRCodeViewModel()
    private let playerOption = {
        let option = KSOptions()
        option.isLoopPlay = true
        option.registerRemoteControll = false
        return option
    }()

    var body: some View {
        @Bindable var qrCodeVM = qrCodeStore

        ZStack {
            if qrCodeStore.fullScreenLoading {
                syncProgress
            } else {
                QRCodeView()
                    .environment(qrCodeStore)
                    .environment(appViewModel)
                    .simpleToast(isPresented: $qrCodeVM.showToast, options: qrCodeVM.toastOptions) {
                        VStack(alignment: .leading) {
                            Label("提示", systemImage: qrCodeVM.toastTypeIsSuccess ? "checkmark.circle" : "xmark.circle")
                                .font(TVFullUIType.panelSection)
                            Text(qrCodeVM.toastTitle)
                                .font(TVFullUIType.cardMeta)
                                .tvReadableCopy()
                        }
                        .padding()
                        .tvStaticPanelSurface()
                    }
            }
        }
        .tvFullUIBackCommand(enabled: usesFullUI && !qrCodeStore.currentState.0) { dismiss() }
        .task { await qrCodeStore.setupSyncServer() }
        .onDisappear { qrCodeStore.stopSyncServer() }
    }

    private var syncProgress: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
            if !reduceMotion, let url = Bundle.main.url(forResource: "loading", withExtension: "mp4") {
                KSVideoPlayer(coordinator: playerCoordinator, url: url, options: playerOption)
                    .onAppear { playerCoordinator.playerLayer?.play() }
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 16) {
                Text(qrCodeStore.currentTaskState.description)
                    .font(TVFullUIType.panelSection)
                if qrCodeStore.favoriteSyncTaskStart {
                    let info = appViewModel.favoriteViewModel.syncProgressInfo
                    HStack {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("主播：\(info.0)").lineLimit(1)
                            Text("平台：\(info.1)").lineLimit(1)
                        }
                        Spacer()
                        Text(info.2).foregroundStyle(info.2 == "失败" ? Color.red : Color.green)
                    }
                    ProgressView(value: info.4 > 0 ? Double(info.3) / Double(info.4) : nil)
                        .progressViewStyle(.linear)
                } else {
                    Text(qrCodeStore.fullScreenSyncState)
                        .tvReadableCopy()
                    ProgressView(value: qrCodeStore.progress, total: 1)
                        .progressViewStyle(.linear)
                }
            }
            .font(TVFullUIType.cardMeta.monospacedDigit())
            .frame(maxWidth: 450, alignment: .leading)
            .padding(30)
            .tvStaticPanelSurface()
            .padding(.top, TVFullUILayout.verticalSafeArea)
            .padding(.trailing, TVFullUILayout.horizontalSafeArea)
        }
        .ignoresSafeArea(.container)
    }
}

#Preview {
    SyncView()
        .environment(AppState())
}
