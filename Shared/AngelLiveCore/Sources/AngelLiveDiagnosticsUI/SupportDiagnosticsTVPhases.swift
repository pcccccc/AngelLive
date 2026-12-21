#if os(tvOS)
import AngelLiveCore
import Foundation
import SwiftUI

struct SupportDiagnosticsTVCapturePhase: View {
    let startedAt: Date?
    var isProcessing = false
    let onStart: () -> Void
    let onReturn: () -> Void
    let onStop: () -> Void

    @FocusState private var focusedAction: SupportDiagnosticsTVFocus?

    private var showsStop: Bool {
        startedAt != nil || isProcessing
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("记录一次问题")
                        .font(.largeTitle.weight(.semibold))

                    if isProcessing {
                        ProgressView("正在整理诊断报告…")
                            .font(.callout)
                    } else {
                        Text(
                            showsStop
                                ? "返回出现问题的页面，按平时的方式重现一次，完成后回来结束记录。离开此页不会停止记录。"
                                : "开始后，回到出现问题的页面，按平时的方式重现一次。完成后回来结束记录并检查报告。"
                        )
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !isProcessing {
                    SupportDiagnosticsTVRecordingStatus(startedAt: startedAt)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 90)
            .containerRelativeFrame(
                .horizontal,
                count: 2,
                span: 1,
                spacing: 0
            )

            VStack(alignment: .leading, spacing: 15) {
                SupportDiagnosticsTVOperationRow(
                    title: showsStop ? "结束记录" : "开始记录",
                    systemImage: showsStop ? "stop.fill" : "record.circle",
                    action: showsStop ? onStop : onStart,
                    focusedAction: $focusedAction,
                    focusTarget: showsStop ? .stop : .start,
                    accessibilityHint: showsStop ? "结束诊断记录并生成报告" : "开始诊断记录"
                )
                .disabled(isProcessing)

                if showsStop {
                    SupportDiagnosticsTVOperationRow(
                        title: isProcessing ? "返回" : "返回并复现",
                        systemImage: "arrow.uturn.backward",
                        action: onReturn,
                        focusedAction: $focusedAction,
                        focusTarget: .recordReturn,
                        accessibilityHint: isProcessing ? "返回刚才的页面，报告会继续生成" : "返回刚才的页面，诊断记录会继续"
                    )
                }

                if !isProcessing {
                    SupportDiagnosticsTVGuidanceView()
                        .padding(.top, 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 50)
            .containerRelativeFrame(
                .horizontal,
                count: 2,
                span: 1,
                spacing: 0
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .defaultFocus($focusedAction, showsStop ? .recordReturn : .start)
        .onAppear {
            focusedAction = showsStop ? .recordReturn : .start
        }
        .onChange(of: startedAt) { _, _ in
            focusedAction = showsStop ? .recordReturn : .start
        }
    }
}

private struct SupportDiagnosticsTVRecordingStatus: View {
    let startedAt: Date?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRecording: Bool {
        startedAt != nil
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt ?? context.date))

            VStack(alignment: .leading, spacing: 15) {
                Label(
                    isRecording ? "正在记录" : "准备记录",
                    systemImage: isRecording ? "record.circle.fill" : "doc.text.magnifyingglass"
                )
                .font(.headline)
                .foregroundStyle(isRecording ? .red : .primary)
                .accessibilityLabel(isRecording ? "正在记录诊断信息" : "准备记录诊断信息")

                durationText(elapsed)
                    .font(.system(.largeTitle, design: .monospaced).weight(.medium))
                    .monospacedDigit()
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.16),
                        value: SupportDiagnosticsDuration.text(elapsed)
                    )
                    .accessibilityLabel(
                        "已记录时长 \(SupportDiagnosticsDuration.accessibilityText(elapsed))"
                    )

                ProgressView(value: min(elapsed, 300), total: 300)
                    .progressViewStyle(.linear)
                    .tint(isRecording ? .red : .accentColor)
                    .frame(maxWidth: .infinity)
                    .frame(height: 4)
                    .accessibilityLabel("五分钟记录上限进度")

                Text("最长 5 分钟 · 结束后生成报告")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func durationText(_ elapsed: TimeInterval) -> some View {
        let text = Text(verbatim: SupportDiagnosticsDuration.text(elapsed))
        if reduceMotion {
            text
        } else {
            text.contentTransition(.numericText())
        }
    }
}

private struct SupportDiagnosticsTVGuidanceView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("接下来")
                .font(.headline)

            Text("返回出现问题的页面，按平时的方式重现；回来结束并查看报告。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("仅在本机保存")
                    .font(.headline)
                Text("页面操作 · 插件调用\n脱敏后的请求结果")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SupportDiagnosticsTVReportPhase: View {
    @Environment(\.tvFullUIBackNavigation) private var usesFullUIBackNavigation
    let startedAt: Date
    let endedAt: Date
    let sessionID: UUID
    let actionCount: Int
    let entryCount: Int
    let failureTitle: String?
    let failureMessage: String?
    let isErrorSnapshot: Bool
    @Binding var description: String
    let savedDescription: String
    @Binding var isDescriptionEditorPresented: Bool
    let focusedAction: FocusState<SupportDiagnosticsTVFocus?>.Binding
    let onSaveDescription: @MainActor (String) async -> String?
    let onOpenPreview: () -> Void
    let onRestart: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 24) {
                SupportDiagnosticsTVReportSummary(
                    startedAt: startedAt,
                    endedAt: endedAt,
                    actionCount: actionCount,
                    entryCount: entryCount,
                    failureTitle: failureTitle,
                    failureMessage: failureMessage,
                    isErrorSnapshot: isErrorSnapshot
                )

                SupportDiagnosticsTVDescriptionSummary(
                    description: description,
                    savedDescription: savedDescription
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 90)
            .containerRelativeFrame(
                .horizontal,
                count: 2,
                span: 1,
                spacing: 0
            )

            VStack(alignment: .leading, spacing: 15) {
                SupportDiagnosticsTVOperationRow(
                    title: "检查并分享报告",
                    systemImage: "doc.text.magnifyingglass",
                    action: onOpenPreview,
                    focusedAction: focusedAction,
                    focusTarget: .reportPreview,
                    accessibilityHint: "打开诊断报告预览"
                )
                SupportDiagnosticsTVOperationRow(
                    title: description.isEmpty ? "补充问题描述" : "编辑问题描述",
                    systemImage: "pencil",
                    action: { isDescriptionEditorPresented = true },
                    focusedAction: focusedAction,
                    focusTarget: .reportDescription,
                    accessibilityHint: "补充发生时间、操作路径和实际现象"
                )
                SupportDiagnosticsTVOperationRow(
                    title: "重新记录",
                    systemImage: "arrow.clockwise",
                    action: onRestart,
                    focusedAction: focusedAction,
                    focusTarget: .reportRestart,
                    accessibilityHint: "重新开始一次诊断记录"
                )
                SupportDiagnosticsTVOperationRow(
                    title: "清除报告",
                    systemImage: "trash",
                    action: onClear,
                    focusedAction: focusedAction,
                    focusTarget: .reportClear,
                    accessibilityHint: "清除本机保存的诊断报告"
                )

                Text("先检查内容，再自行分享。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 50)
            .containerRelativeFrame(
                .horizontal,
                count: 2,
                span: 1,
                spacing: 0
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .defaultFocus(focusedAction, .reportPreview)
        .onAppear {
            focusedAction.wrappedValue = .reportPreview
        }
        .onChange(of: isDescriptionEditorPresented) { _, isPresented in
            if !usesFullUIBackNavigation && !isPresented {
                focusedAction.wrappedValue = .reportDescription
            }
        }
        .fullScreenCover(isPresented: $isDescriptionEditorPresented, onDismiss: {
            if usesFullUIBackNavigation { focusedAction.wrappedValue = .reportDescription }
        }) {
            SupportDiagnosticsTVDescriptionEditor(
                initialText: description,
                onSave: onSaveDescription
            )
            .id(sessionID)
        }
    }
}

private struct SupportDiagnosticsTVReportSummary: View {
    let startedAt: Date
    let endedAt: Date
    let actionCount: Int
    let entryCount: Int
    let failureTitle: String?
    let failureMessage: String?
    let isErrorSnapshot: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("报告已生成")
                .font(.largeTitle.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 48, verticalSpacing: 16) {
                GridRow {
                    SupportDiagnosticsTVMetadataItem(
                        title: "生成时间",
                        value: endedAt.formatted(.dateTime.month().day().hour().minute())
                    )
                    SupportDiagnosticsTVMetadataItem(
                        title: "记录时长",
                        value: SupportDiagnosticsDuration.text(endedAt.timeIntervalSince(startedAt))
                    )
                }
                GridRow {
                    SupportDiagnosticsTVMetadataItem(
                        title: "操作记录",
                        value: actionCount.formatted(.number)
                    )
                    SupportDiagnosticsTVMetadataItem(
                        title: "调用记录",
                        value: entryCount.formatted(.number)
                    )
                }
            }

            if isErrorSnapshot, let failureTitle, let failureMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text("当前错误快照")
                        .font(.headline)
                    Text(failureTitle)
                        .font(.body.weight(.semibold))
                    Text(failureMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                    Text("这是未启动录制时保存的当前错误摘要；重新记录可以收集复现过程。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if actionCount == 0 && entryCount == 0 {
                Text("未记录到复现过程。你可以重新记录，回到出现问题的页面操作一次。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if actionCount == 0 {
                Text("未记录到业务操作。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if entryCount == 0 {
                Text("未记录到插件调用或 HTTP 请求。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SupportDiagnosticsTVMetadataItem: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.body)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SupportDiagnosticsTVDescriptionSummary: View {
    let description: String
    let savedDescription: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("问题描述")
                .font(.headline)
            Text(description.isEmpty ? "尚未补充" : description)
                .font(.body)
                .foregroundStyle(description.isEmpty ? .secondary : .primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if description != savedDescription {
                Text("有未保存的补充")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SupportDiagnosticsTVReportPreview: View {
    @State private var description = "进入直播间后一直加载，重新打开后仍然如此。"
    @State private var isDescriptionEditorPresented = false
    @FocusState private var focusedAction: SupportDiagnosticsTVFocus?

    var body: some View {
        NavigationStack {
            ScrollView {
                SupportDiagnosticsTVReportPhase(
                    startedAt: Date(timeIntervalSince1970: 1_758_200_000),
                    endedAt: Date(timeIntervalSince1970: 1_758_200_201),
                    sessionID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                    actionCount: 3,
                    entryCount: 5,
                    failureTitle: nil,
                    failureMessage: nil,
                    isErrorSnapshot: false,
                    description: $description,
                    savedDescription: description,
                    isDescriptionEditorPresented: $isDescriptionEditorPresented,
                    focusedAction: $focusedAction,
                    onSaveDescription: { _ in nil },
                    onOpenPreview: {},
                    onRestart: {},
                    onClear: {}
                )
                .padding(.vertical, 60)
            }
            .background {
                SupportDiagnosticsSystemBackground()
                    .ignoresSafeArea()
            }
            .navigationTitle("问题诊断与反馈")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    SupportDiagnosticsTVNavigationTitle()
                }
            }
        }
        .preferredColorScheme(.dark)
        .frame(width: 1_920, height: 1_080)
    }
}

#Preview("诊断报告") {
    SupportDiagnosticsTVReportPreview()
}
#endif
