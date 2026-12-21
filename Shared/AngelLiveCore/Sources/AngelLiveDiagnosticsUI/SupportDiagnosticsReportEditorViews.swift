import AngelLiveCore
import Foundation
import SwiftUI

private struct SupportDiagnosticsSummaryView: View {
    let startedAt: Date
    let endedAt: Date
    let actionCount: Int
    let entryCount: Int
    let failureTitle: String?
    let failureMessage: String?
    let isErrorSnapshot: Bool
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label {
                Text("诊断报告已就绪")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }

            #if os(iOS)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 16) {
                    metadata
                }
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 16, alignment: .leading),
                        GridItem(.flexible(), spacing: nil, alignment: .leading)
                    ],
                    alignment: .leading,
                    spacing: 16
                ) {
                    metadata
                }
            }
            #else
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) {
                    metadata
                }
                VStack(alignment: .leading, spacing: 12) {
                    metadata
                }
            }
            #endif

            if isErrorSnapshot, let failureTitle, let failureMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text("当前错误快照")
                        .font(.headline)
                    Text(failureTitle)
                        .font(.body.weight(.semibold))
                    Text(failureMessage)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("这是未启动录制时保存的当前错误摘要；重新记录可以收集复现过程。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }

            if actionCount == 0 && entryCount == 0 {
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

    private var metadata: some View {
        Group {
            SupportDiagnosticsMetadataItem(title: "生成时间") {
                Text(endedAt, format: .dateTime.month().day().hour().minute())
            }
            SupportDiagnosticsMetadataItem(title: "记录时长") {
                Text(verbatim: SupportDiagnosticsDuration.text(endedAt.timeIntervalSince(startedAt)))
                    .monospacedDigit()
            }
            SupportDiagnosticsMetadataItem(title: "操作记录") {
                Text(actionCount, format: .number)
            }
            SupportDiagnosticsMetadataItem(title: "调用记录") {
                Text(entryCount, format: .number)
            }
        }
    }
}

private struct SupportDiagnosticsMetadataItem<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
                .font(.callout.weight(.medium))
                #if os(iOS)
                .fixedSize(horizontal: false, vertical: true)
                #endif
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        .frame(minWidth: 96, alignment: .leading)
        #endif
    }
}

private struct SupportDiagnosticsDescriptionEditor: View {
    @Binding var text: String
    let savedText: String
    let onSave: () -> Void

    private var isDirty: Bool { text != savedText }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("问题描述（选填）")
                .font(.headline)

            #if os(tvOS)
            TextField("补充发生时间、操作路径和实际现象", text: $text)
                .frame(minHeight: 56)
                .padding(.horizontal, 12)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("问题描述")
            #else
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 112, maxHeight: 160)
                    .padding(8)
                    .accessibilityLabel("问题描述")
                    .accessibilityHint("补充发生时间、操作路径和实际现象")

                if text.isEmpty {
                    Text("例如：进入直播后一直加载，重新打开后仍然如此。")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.top, 16)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            #endif

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button(action: onSave) {
                    Label("保存补充", systemImage: "checkmark")
                        #if os(iOS)
                        .font(.subheadline)
                        #endif
                        .frame(minHeight: 44)
                        #if os(iOS)
                        .contentShape(Rectangle())
                        #endif
                }
                #if os(iOS)
                .buttonStyle(.plain)
                #else
                .buttonStyle(.bordered)
                #endif
                .disabled(!isDirty)

                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusText: LocalizedStringKey {
        if isDirty { return "有未保存的补充" }
        return text.isEmpty ? "可选补充" : "已保存"
    }
}

struct SupportDiagnosticsReportPhase: View {
    let startedAt: Date
    let endedAt: Date
    let actionCount: Int
    let entryCount: Int
    let failureTitle: String?
    let failureMessage: String?
    let isErrorSnapshot: Bool
    @Binding var description: String
    let savedDescription: String
    let onSaveDescription: () -> Void
    let onOpenPreview: () -> Void
    let onRestart: () -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SupportDiagnosticsSummaryView(
                startedAt: startedAt,
                endedAt: endedAt,
                actionCount: actionCount,
                entryCount: entryCount,
                failureTitle: failureTitle,
                failureMessage: failureMessage,
                isErrorSnapshot: isErrorSnapshot
            )

            SupportDiagnosticsDescriptionEditor(
                text: $description,
                savedText: savedDescription,
                onSave: onSaveDescription
            )

            Button(action: onOpenPreview) {
                Label("检查并分享报告", systemImage: "doc.text.magnifyingglass")
                    #if os(iOS)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity)
                    #else
                    .frame(maxWidth: .infinity, minHeight: 44)
                    #endif
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            HStack(spacing: 12) {
                #if os(iOS)
                Button(action: onRestart) {
                    Text("重新记录")
                        .font(.subheadline)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(role: .destructive, action: onClear) {
                    Text("清除报告")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #else
                Button("重新记录", action: onRestart)
                    .frame(minHeight: 44)
                    .buttonStyle(.bordered)

                Button("清除报告", role: .destructive, action: onClear)
                    .frame(minHeight: 44)
                    .buttonStyle(.bordered)
                #endif
            }
        }
        .frame(maxWidth: 680, alignment: .leading)
    }
}

#if os(tvOS)
struct SupportDiagnosticsTVDescriptionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.tvFullUIBackNavigation) private var usesFullUIBackNavigation

    let onSave: @MainActor (String) async -> String?
    @State private var draft: String
    @State private var errorMessage: String?
    @State private var isSaving = false
    @FocusState private var focusedAction: SupportDiagnosticsTVFocus?

    init(initialText: String, onSave: @escaping @MainActor (String) async -> String?) {
        self.onSave = onSave
        _draft = State(initialValue: initialText)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("问题描述")
                            .font(.largeTitle.weight(.semibold))
                        Text("补充发生时间、操作路径和实际现象，帮助定位这次问题。")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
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
                        TextField("补充发生时间、操作路径和实际现象", text: $draft)
                            .font(.body)
                            .frame(maxWidth: .infinity)
                            .focused($focusedAction, equals: .descriptionInput)
                            .accessibilityLabel("问题描述")
                            .disabled(isSaving)

                        if isSaving {
                            ProgressView("正在保存补充…")
                                .font(.callout)
                        } else if let errorMessage, !errorMessage.isEmpty {
                            Label {
                                Text(errorMessage)
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                            }
                            .foregroundStyle(.red)
                        }

                        SupportDiagnosticsTVOperationRow(
                            title: "保存并返回",
                            systemImage: "checkmark",
                            action: saveDraft,
                            focusedAction: $focusedAction,
                            focusTarget: .descriptionSave,
                            accessibilityHint: "保存问题描述并返回报告"
                        )
                        .disabled(isSaving)
                        SupportDiagnosticsTVOperationRow(
                            title: isSaving ? "返回报告" : "取消",
                            systemImage: isSaving ? "arrow.uturn.backward" : "xmark",
                            action: closeEditor,
                            focusedAction: $focusedAction,
                            focusTarget: .descriptionCancel,
                            accessibilityHint: isSaving ? "返回报告，保存会继续" : "放弃未保存的修改并返回报告"
                        )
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
                .padding(.vertical, 60)
            }
            .background {
                SupportDiagnosticsSystemBackground()
                    .ignoresSafeArea()
            }
            .navigationTitle("问题描述")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    SupportDiagnosticsTVNavigationTitle("问题描述")
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(usesFullUIBackNavigation)
        .tvFullUIBackCommand(enabled: usesFullUIBackNavigation, perform: closeEditor)
        .focusSection()
        .defaultFocus($focusedAction, .descriptionInput)
        .onAppear {
            focusedAction = .descriptionInput
        }
        .onDisappear { isSaving = false }
    }

    private func closeEditor() {
        isSaving = false
        dismiss()
    }

    private func saveDraft() {
        guard !isSaving else { return }
        isSaving = true
        focusedAction = .descriptionCancel
        Task { [draft] in
            let error = await onSave(draft)
            guard isSaving else { return }
            isSaving = false
            if let error, !error.isEmpty {
                errorMessage = error
                focusedAction = .descriptionSave
            } else {
                dismiss()
            }
        }
    }
}

private struct SupportDiagnosticsTVDescriptionPreview: View {
    var body: some View {
        SupportDiagnosticsTVDescriptionEditor(
            initialText: "进入直播间后一直加载，重新打开后仍然如此。",
            onSave: { _ in nil }
        )
        .frame(width: 1_920, height: 1_080)
    }
}

#Preview("问题描述编辑") {
    SupportDiagnosticsTVDescriptionPreview()
}
#endif
