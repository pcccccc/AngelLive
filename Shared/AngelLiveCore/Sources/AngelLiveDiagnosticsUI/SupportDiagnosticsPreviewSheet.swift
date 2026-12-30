import AngelLiveCore
import Foundation
import SwiftUI
import SharedAssets

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#elseif os(tvOS)
import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
#endif

struct SupportDiagnosticsReportPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usesMacSettingsPresentation) private var usesSettingsPresentation

    let service: SupportDiagnosticsService

    @State private var preparedExport: SupportDiagnosticPreparedExport?
    @State private var isPreparing = false
    @State private var notice: SupportDiagnosticsNotice?
    #if os(tvOS)
    @Environment(\.tvBackNavigation) private var usesTVBackNavigation
    @State private var reportSharingService = SupportReportSharingService()
    @State private var showLANShare = false
    @State private var previewSessionID: UUID?
    @FocusState private var focusedAction: SupportDiagnosticsTVFocus?

    init(service: SupportDiagnosticsService) {
        self.service = service
        _previewSessionID = State(initialValue: service.lastReport?.sessionID)
    }
    #else
    @State private var retryTask: Task<Void, Never>?
    #endif

    private var canUseReport: Bool {
        guard !service.isRecording else { return false }
        #if os(tvOS)
        guard let reportSessionID = service.lastReport?.sessionID else { return false }
        return previewSessionID == reportSessionID
        #else
        return service.lastReport != nil
        #endif
    }

    private var previewTaskKey: UInt64? {
        canUseReport && !service.isProcessing ? service.currentReportRevision : nil
    }

    private var currentExport: SupportDiagnosticPreparedExport? {
        guard let preparedExport, preparedExport.reportRevision == previewTaskKey else { return nil }
        return preparedExport
    }

    private var isFileExportSupported: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    private var previewContent: some View {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 0) {
                    reportPreview
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 90)
                        .containerRelativeFrame(
                            .horizontal,
                            count: 2,
                            span: 1,
                            spacing: 0
                        )
                    SupportDiagnosticsTVPreviewActionPanel(
                        reportSharingService: reportSharingService,
                        showLANShare: $showLANShare,
                        canDownload: currentExport != nil && !isPreparing,
                        onStart: startLANShare,
                        onClose: closeLANShare,
                        onReturn: { dismiss() },
                        focusedAction: $focusedAction
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 50)
                    .containerRelativeFrame(
                        .horizontal,
                        count: 2,
                        span: 1,
                        spacing: 0
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 0)
            .padding(.vertical, 60)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        #else
        VStack(alignment: .leading, spacing: 16) {
            Text("报告会保存在本机。请检查脱敏后的报告预览，再选择复制、系统分享或导出文件。")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            reportPreview
        }
        .frame(maxWidth: usesSettingsPresentation ? .infinity : 760, alignment: .leading)
        .padding(.horizontal, usesSettingsPresentation ? 30 : 20)
        .padding(.top, 16)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #endif
    }

    var body: some View {
        previewContent.background {
            SupportDiagnosticsSystemBackground()
                .ignoresSafeArea()
        }
        #if !os(tvOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let preparedExport = currentExport {
                VStack(alignment: .leading, spacing: 8) {
                    if let notice {
                        SupportDiagnosticsNoticeView(notice: notice)
                    }
                    SupportDiagnosticsPreviewActions(
                        preparedExport: preparedExport,
                        isPreparing: isPreparing,
                        onCopy: copyReport,
                        onRetryExport: retryExport
                    )
                    .disabled(isPreparing)
                }
                .frame(maxWidth: usesSettingsPresentation ? .infinity : 760, alignment: .leading)
                .padding(.horizontal, usesSettingsPresentation ? 30 : 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .center)
                .background {
                    SupportDiagnosticsSystemBackground()
                        .overlay(alignment: .top) {
                            if !usesSettingsPresentation { Divider() }
                        }
                }
            }
        }
        #endif
        #if os(tvOS)
        .focusSection()
        .defaultFocus($focusedAction, currentExport == nil ? .previewReturn : .previewDownload)
        .modifier(SupportDiagnosticsTVBackNavigation(enabled: true) {
            if showLANShare {
                closeLANShare()
            } else {
                dismiss()
            }
        })
        #endif
        .onDisappear(perform: resetPreviewActivity)
        .disabled(!canUseReport)
        .navigationTitle("报告预览")
        .macSettingsPage("报告预览", showsBackButton: true)
        #if os(tvOS)
        .toolbar {
            ToolbarItem(placement: .principal) {
                SupportDiagnosticsTVNavigationTitle("报告预览")
            }
        }
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: canUseReport, initial: true) { _, usable in
            if !usable { dismiss() }
        }
        .task(id: previewTaskKey) {
            guard !Task.isCancelled else { return }
            resetPreviewActivity()
            await prepareExport()
        }
    }

    private var reportPreview: some View {
        let preparedExport = currentExport
        let reportTextView = SupportDiagnosticsReportTextView(
            reportText: preparedExport?.previewText,
            isPreviewTruncated: preparedExport?.isPreviewTruncated ?? false
        )
        return VStack(alignment: .leading, spacing: 8) {
            #if os(tvOS)
            reportTextView
            #endif
            if let preparedExport, preparedExport.isPreviewTruncated {
                let formattedByteCount = Int64(preparedExport.totalByteCount).formatted(.byteCount(style: .file))
                #if os(tvOS)
                let message: LocalizedStringKey = "完整报告共 \(formattedByteCount)，预览仅展示前部以保持流畅；手机下载的文件包含完整内容。"
                #else
                let message: LocalizedStringKey = "完整报告共 \(formattedByteCount)，预览仅展示前部以保持流畅；复制、分享与导出文件均包含完整内容。"
                #endif
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #if !os(tvOS)
            reportTextView
            #endif
        }
    }

    #if !os(tvOS)
    private func copyReport() {
        guard !isPreparing, let preparedExport = currentExport else { return }
        #if os(iOS)
        UIPasteboard.general.string = preparedExport.fullText
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(preparedExport.fullText, forType: .string) else {
            notice = .failure("无法复制报告，请重试。")
            return
        }
        #endif
        notice = .success("报告已复制。")
    }

    private func retryExport() {
        guard retryTask == nil, !isPreparing else { return }
        retryTask = Task {
            await prepareExport(forceRetry: true)
            if !Task.isCancelled { retryTask = nil }
        }
    }
    #endif

    private func prepareExport(forceRetry: Bool = false) async {
        guard !Task.isCancelled, let revision = previewTaskKey else { return }
        if forceRetry {
            guard !isPreparing, currentExport?.exportErrorMessage != nil else { return }
        } else {
            guard currentExport == nil else { return }
            preparedExport = nil
            #if os(tvOS)
            focusedAction = .previewReturn
            #endif
        }
        notice = nil
        isPreparing = true
        let result = await service.preparePreviewAndExport(includeFile: isFileExportSupported)
        guard !Task.isCancelled, previewTaskKey == revision else { return }
        isPreparing = false
        guard let result, result.reportRevision == revision else {
            dismiss()
            return
        }
        preparedExport = result
        #if os(tvOS)
        focusedAction = .previewDownload
        #endif
    }

    private func resetPreviewActivity() {
        isPreparing = false
        #if os(tvOS)
        showLANShare = false
        reportSharingService.stop()
        #else
        retryTask?.cancel()
        retryTask = nil
        #endif
    }

    #if os(tvOS)
    private func startLANShare() {
        guard !isPreparing, let preparedExport = currentExport else { return }
        showLANShare = true
        reportSharingService.start(reportText: preparedExport.fullText)
    }

    private func closeLANShare() {
        showLANShare = false
        reportSharingService.stop()
        if usesTVBackNavigation { focusedAction = .previewDownload }
    }
    #endif
}

private struct SupportDiagnosticsPreviewActions: View {
    let preparedExport: SupportDiagnosticPreparedExport
    let isPreparing: Bool
    let onCopy: () -> Void
    let onRetryExport: () -> Void

    var body: some View {
        #if os(iOS)
        VStack(spacing: 12) {
            shareButton
            AppCTAGroup { otherActions }
            exportError
        }
        #elseif os(macOS)
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    actions
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 12) {
                    actions
                }
            }

            exportError
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        EmptyView()
        #endif
    }

    #if os(iOS) || os(macOS)
    @ViewBuilder
    private var actions: some View {
        shareButton
        otherActions
    }

    private var shareButton: some View {
        Group {
            if preparedExport.totalByteCount > 64 * 1_024, let exportedFileURL = preparedExport.fileURL {
                ShareLink(item: exportedFileURL) {
                    shareLabel
                }
            } else {
                ShareLink(item: preparedExport.fullText) {
                    shareLabel
                }
            }
        }
        #if os(iOS)
        .buttonStyle(AppCTAButtonStyle(.sheetConfirm, hasIcon: true))
        #else
        .buttonStyle(.borderedProminent)
        #endif
    }

    @ViewBuilder
    private var otherActions: some View {
        copyButton
        if let exportedFileURL = preparedExport.fileURL {
            shareFileButton(exportedFileURL)
        }
    }

    private var shareLabel: some View {
        Label("分享报告", systemImage: "square.and.arrow.up")
            #if os(macOS)
            .frame(minHeight: 44)
            #endif
    }

    private var copyButton: some View {
        Button(action: onCopy) {
            Label("复制", systemImage: "doc.on.doc")
                #if os(macOS)
                .frame(minHeight: 44)
                #endif
        }
        #if os(iOS)
        .buttonStyle(AppCTAButtonStyle(.secondaryNeutral, hasIcon: true))
        #else
        .buttonStyle(.bordered)
        #endif
    }

    private func shareFileButton(_ url: URL) -> some View {
        ShareLink(item: url) {
            Label("分享文件", systemImage: "doc.fill")
                #if os(macOS)
                .frame(minHeight: 44)
                #endif
        }
        #if os(iOS)
        .buttonStyle(AppCTAButtonStyle(.secondaryNeutral, hasIcon: true))
        #else
        .buttonStyle(.bordered)
        #endif
    }

    @ViewBuilder
    private var exportError: some View {
        if isPreparing {
            ProgressView("正在生成诊断报告…")
        } else if let exportErrorMessage = preparedExport.exportErrorMessage, !exportErrorMessage.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label(exportErrorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                Button("重试导出", action: onRetryExport)
                    #if os(iOS)
                    .buttonStyle(AppCTAButtonStyle(.secondaryTinted, size: .compact))
                    #else
                    .frame(minHeight: 44)
                    .buttonStyle(.bordered)
                    #endif
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
    #endif
}

#if os(tvOS)
private struct SupportDiagnosticsTVPreviewActionPanel: View {
    let reportSharingService: SupportReportSharingService
    @Binding var showLANShare: Bool
    let canDownload: Bool
    let onStart: () -> Void
    let onClose: () -> Void
    let onReturn: () -> Void
    let focusedAction: FocusState<SupportDiagnosticsTVFocus?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if showLANShare {
                SupportDiagnosticsTVOperationRow(
                    title: "关闭手机下载",
                    systemImage: "xmark",
                    action: onClose,
                    focusedAction: focusedAction,
                    focusTarget: .previewDownload,
                    accessibilityHint: "关闭局域网手机下载"
                )
            } else {
                SupportDiagnosticsTVOperationRow(
                    title: "用手机下载报告",
                    systemImage: "qrcode",
                    action: onStart,
                    focusedAction: focusedAction,
                    focusTarget: .previewDownload,
                    accessibilityHint: "在同一局域网内扫码下载，链接五分钟后失效"
                )
                .disabled(!canDownload)
            }

            SupportDiagnosticsTVOperationRow(
                title: "返回报告",
                systemImage: "arrow.uturn.backward",
                action: onReturn,
                focusedAction: focusedAction,
                focusTarget: .previewReturn,
                accessibilityHint: "返回诊断报告"
            )

            if showLANShare {
                SupportDiagnosticsTVLANShareDetail(reportSharingService: reportSharingService)
            }

            if showLANShare,
               let errorMessage = reportSharingService.errorMessage,
               !errorMessage.isEmpty,
               reportSharingService.downloadURL == nil {
                SupportDiagnosticsTVOperationRow(
                    title: "重试开启下载",
                    systemImage: "arrow.clockwise",
                    action: onStart,
                    focusedAction: focusedAction,
                    focusTarget: .previewRetry,
                    accessibilityHint: "重新开启局域网手机下载"
                )
                .disabled(!canDownload)
            }
        }
    }
}

private struct SupportDiagnosticsTVLANShareDetail: View {
    let reportSharingService: SupportReportSharingService
    @Environment(\.tvBackNavigation) private var usesTVBackNavigation

    var body: some View {
        Group {
            if let downloadURL = reportSharingService.downloadURL {
                if let image = qrImage(for: downloadURL) {
                    Group {
                        if usesTVBackNavigation {
                            Image(uiImage: image).tvQRCode()
                        } else {
                            Image(uiImage: image)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 280, height: 280)
                                .padding(20)
                                .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }
                    .accessibilityLabel("诊断报告下载二维码")
                }

                Text("手机与电视连接同一局域网，扫码下载；链接 5 分钟后失效。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let errorMessage = reportSharingService.errorMessage, !errorMessage.isEmpty {
                Label {
                    Text(errorMessage)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(.red)
            } else {
                ProgressView("正在准备局域网下载…")
                    .font(.callout)
                    .accessibilityLabel("正在准备局域网下载")
            }
        }
    }

    private func qrImage(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let outputImage = filter.outputImage else { return nil }
        let scaledImage = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return UIImage(ciImage: scaledImage)
    }
}
#endif
