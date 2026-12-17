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
    @State private var image: Image?

    var body: some View {
        @Bindable var qrCodeVM = qrCodeViewModel

        VStack(spacing: 28) {
            Text("扫码同步")
                .font(TVFullUIType.panelTitle)
                .accessibilityAddTraits(.isHeader)
            if let image {
                image.tvFullUIQRCode(size: 500)
                    .accessibilityLabel("同步设备二维码")
            } else {
                ProgressView("正在启动同步服务")
                    .frame(width: 540, height: 540)
            }
            Text(qrCodeVM.currentState.0 ? "已收到同步请求，请确认。" : qrCodeVM.message)
                .font(TVFullUIType.body)
                .tvReadableCopy(centered: true)
                .fixedSize(horizontal: false, vertical: true)
            Button("返回") { dismiss() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
        .padding(.vertical, TVFullUILayout.verticalSafeArea)
        .ignoresSafeArea(.container)
        .onChange(of: qrCodeVM.qrcodeUrl, initial: true) { _, address in
            image = address.isEmpty ? nil : Image(uiImage: Common.generateQRCode(from: address))
        }
        .alert("提示", isPresented: $qrCodeVM.currentState.0) {
            Button("确认", role: .destructive, action: {
                qrCodeVM.currentState.0.toggle()
                Task {
                    await qrCodeViewModel.startSyncTask(appViewModel: appViewModel)
                    await qrCodeViewModel.resetSyncTaskState()
                }
            })
            Button("取消",role: .cancel) {
                qrCodeVM.currentState.0.toggle()
                Task {
                    await qrCodeViewModel.resetSyncTaskState()
                }
            }
        } message: {
            Text(qrCodeViewModel.currentState.1)
        }
    }
}

#Preview {
    QRCodeView()
        .environment(QRCodeViewModel())
        .environment(AppState())
}
