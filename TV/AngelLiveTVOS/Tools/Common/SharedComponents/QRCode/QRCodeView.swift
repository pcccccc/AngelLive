//
//  QRCodeView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/4/2.
//

import AngelLiveCore
import SwiftUI

struct QRCodeView: View {
    @Environment(QRCodeViewModel.self) private var qrCodeViewModel
    @Environment(AppState.self) private var appViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var qrCodeVM = qrCodeViewModel

        VStack(spacing: 28) {
            Text("扫码同步")
                .font(TVFullUIType.panelTitle)
                .accessibilityAddTraits(.isHeader)
            if !qrCodeVM.qrcodeUrl.isEmpty {
                TVRenderedQRCode(payload: qrCodeVM.qrcodeUrl, side: 536)
                    .accessibilityLabel("同步设备二维码")
            } else if qrCodeVM.startupFailed {
                Image(systemName: "exclamationmark.triangle")
                    .font(TVFullUIType.pageTitle)
                    .foregroundStyle(.secondary)
                    .frame(width: 536, height: 536)
                    .accessibilityHidden(true)
            } else {
                ProgressView("正在启动同步服务")
                    .frame(width: 536, height: 536)
            }
            Text(qrCodeVM.isConfirming ? "已收到同步请求，请确认。" : qrCodeVM.message)
                .font(TVFullUIType.body)
                .tvReadableCopy(centered: true)
                .fixedSize(horizontal: false, vertical: true)
            Button("返回") { dismiss() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
        .padding(.vertical, TVFullUILayout.verticalSafeArea)
        .ignoresSafeArea(.container)
        .alert("提示", isPresented: $qrCodeVM.isConfirming) {
            Button("确认", role: .destructive) {
                Task {
                    await qrCodeViewModel.startSyncTask(appViewModel: appViewModel)
                }
            }
            Button("取消", role: .cancel) {
                qrCodeViewModel.resetSyncTaskState()
            }
        } message: {
            Text(qrCodeViewModel.message)
        }
    }
}

#Preview {
    QRCodeView()
        .environment(QRCodeViewModel())
        .environment(AppState())
}
