import Foundation
import SwiftUI
import SharedAssets

#if !os(tvOS)
struct SupportDiagnosticsCapturePhase: View {
    let startedAt: Date?
    let onStart: () -> Void
    let onReturn: () -> Void
    let onStop: () -> Void

    private var isRecording: Bool {
        startedAt != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SupportDiagnosticsCaptureIntroView(isRecording: isRecording)

            SupportDiagnosticsRecordingPanel(
                startedAt: startedAt,
                onStart: onStart,
                onStop: onStop
            )

            if isRecording {
                SupportDiagnosticsReturnButton(onReturn: onReturn)
            } else {
                SupportDiagnosticsReproductionGuidanceView()
                SupportDiagnosticsWhatIsRecordedView()
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
    }
}

private struct SupportDiagnosticsCaptureIntroView: View {
    let isRecording: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("记录一次问题")
                .font(.title2.weight(.semibold))

            Text(
                isRecording
                    ? "返回出现问题的页面，按平时的方式重现一次，完成后回来结束记录。离开此页不会停止记录。"
                    : "开始后，回到出现问题的页面，按平时的方式重现一次。完成后回来结束记录并检查报告。"
            )
            .font(.body)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#endif

private struct SupportDiagnosticsRecordingPanel: View {
    let startedAt: Date?
    let onStart: () -> Void
    let onStop: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isRecording: Bool {
        startedAt != nil
    }

    private var actionTitle: LocalizedStringKey {
        isRecording ? "结束记录" : "开始记录"
    }

    #if os(tvOS)
    let focusedAction: FocusState<SupportDiagnosticsTVFocus?>.Binding?

    init(
        startedAt: Date?,
        onStart: @escaping () -> Void,
        onStop: @escaping () -> Void,
        focusedAction: FocusState<SupportDiagnosticsTVFocus?>.Binding? = nil
    ) {
        self.startedAt = startedAt
        self.onStart = onStart
        self.onStop = onStop
        self.focusedAction = focusedAction
    }
    #else
    init(
        startedAt: Date?,
        onStart: @escaping () -> Void,
        onStop: @escaping () -> Void
    ) {
        self.startedAt = startedAt
        self.onStart = onStart
        self.onStop = onStop
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(startedAt ?? context.date))
                VStack(alignment: .leading, spacing: 12) {
                    controlLayout {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(
                                isRecording ? "正在记录" : "准备记录",
                                systemImage: isRecording ? "record.circle.fill" : "doc.text.magnifyingglass"
                            )
                            .font(.headline.weight(.semibold))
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
                        }

                        Spacer(minLength: 12)

                        recordingControl
                    }

                    ProgressView(value: min(elapsed, 300), total: 300)
                        .progressViewStyle(.linear)
                        .tint(isRecording ? .red : .accentColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: 4)
                        .accessibilityLabel("五分钟记录上限进度")
                }
            }

            Text("最长 5 分钟 · 结束后生成报告")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(panelPadding)
        .frame(maxWidth: .infinity, minHeight: panelMinHeight, alignment: .leading)
        .background {
            SupportDiagnosticsRecordingPanelBackground()
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var panelPadding: CGFloat {
        #if os(tvOS)
        20
        #elseif os(macOS)
        12
        #else
        16
        #endif
    }

    private var panelMinHeight: CGFloat {
        #if os(tvOS)
        168
        #elseif os(macOS)
        128
        #else
        136
        #endif
    }

    private var controlWidth: CGFloat {
        #if os(tvOS)
        180
        #else
        96
        #endif
    }

    private var controlMinHeight: CGFloat {
        #if os(tvOS)
        72
        #elseif os(macOS)
        56
        #else
        64
        #endif
    }

    private var controlLayout: AnyLayout {
        #if os(iOS)
        if dynamicTypeSize.isAccessibilitySize {
            return AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        }
        #endif
        return AnyLayout(HStackLayout(alignment: .center, spacing: 12))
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

    @ViewBuilder
    private var recordingControl: some View {
        #if os(tvOS)
        if let focusedAction {
            recordingControlButton
                .focused(focusedAction, equals: isRecording ? .stop : .start)
        } else {
            recordingControlButton
        }
        #else
        recordingControlButton
        #endif
    }

    private var recordingControlButton: some View {
        Group {
            #if os(iOS)
            Button(role: isRecording ? .destructive : nil, action: isRecording ? onStop : onStart) {
                Label { Text(actionTitle) } icon: { recordingSymbol }
            }
            .buttonStyle(AppCTAButtonStyle(.compactPrimary, hasIcon: true))
            #else
            recordingControlWithSymbol
            #endif
        }
        .accessibilityLabel(isRecording ? "结束记录" : "开始记录")
        .accessibilityHint(isRecording ? "结束诊断记录并生成报告" : "开始诊断记录")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isRecording)
    }

    #if !os(iOS)
    private var recordingControlWithSymbol: some View {
        Button(action: isRecording ? onStop : onStart) {
            VStack(spacing: 4) {
                recordingSymbol
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.red)

                Text(actionTitle)
                    .font(.subheadline.weight(.semibold))
                    #if !os(tvOS)
                    .foregroundStyle(Color.primary)
                    #endif
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        }
        #if os(tvOS)
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        #else
        .buttonStyle(.bordered)
        #endif
        .frame(width: controlWidth)
        .frame(minHeight: controlMinHeight)
    }
    #endif

    @ViewBuilder
    private var recordingSymbol: some View {
        let image = Image(systemName: isRecording ? "stop.fill" : "record.circle")
        if reduceMotion {
            image
        } else {
            image.contentTransition(.symbolEffect(.replace))
        }
    }
}

private struct SupportDiagnosticsRecordingPanelBackground: View {
    var body: some View {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #elseif os(tvOS)
        Rectangle().fill(.background)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }
}

#if !os(tvOS)
private struct SupportDiagnosticsReturnButton: View {
    let onReturn: () -> Void

    var body: some View {
        Button(action: onReturn) {
            Label("返回并复现", systemImage: "arrow.uturn.backward")
                #if os(macOS)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.black)
                .frame(minHeight: 44)
                #endif
        }
        #if os(iOS)
        .buttonStyle(AppCTAButtonStyle(.sheetConfirm, hasIcon: true))
        #else
        .buttonStyle(.borderedProminent)
        #endif
        .accessibilityHint("返回刚才的页面，诊断记录会继续")
        #if os(macOS)
        .frame(minWidth: 160, alignment: .leading)
        #endif
    }
}

private struct SupportDiagnosticsReproductionGuidanceView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SupportDiagnosticsGuidanceRow(
                icon: "arrow.uturn.backward",
                title: "返回原页面",
                detail: "按平时的方式重现问题。"
            )
            SupportDiagnosticsGuidanceRow(
                icon: "stop.fill",
                title: "回来结束记录",
                detail: "检查报告后，自行选择分享。"
            )
        }
    }
}

private struct SupportDiagnosticsGuidanceRow: View {
    let icon: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SupportDiagnosticsWhatIsRecordedView: View {
    var body: some View {
        DisclosureGroup("会记录哪些信息") {
            Text("会记录页面操作、插件调用和脱敏后的请求结果。报告会标记没有采集到的内容；分享前请检查自由文本中是否包含个人信息。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
        .font(.body)
        .tint(Color.primary)
    }
}
#endif

private struct SupportDiagnosticsCapturePreview: View {
    let startedAt: Date?

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    #if os(tvOS)
                    SupportDiagnosticsTVCapturePhase(
                        startedAt: startedAt,
                        onStart: {}, onReturn: {}, onStop: {}
                    )
                    .padding(.horizontal, 0)
                    .padding(.vertical, 60)
                    #else
                    SupportDiagnosticsCapturePhase(
                        startedAt: startedAt,
                        onStart: {}, onReturn: {}, onStop: {}
                    )
                    #if os(macOS)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    #else
                    .padding(.horizontal, 20)
                    .padding(.vertical, 24)
                    #endif
                    #endif
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background { SupportDiagnosticsSystemBackground() }
            .navigationTitle("问题诊断与反馈")
            #if os(tvOS)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    SupportDiagnosticsTVNavigationTitle()
                }
            }
            #endif
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(tvOS)
        .preferredColorScheme(.dark)
        #endif
        #if os(macOS)
        .frame(width: 640, height: 560)
        #elseif os(tvOS)
        .frame(width: 1_920, height: 1_080)
        #endif
    }
}

#Preview("诊断待开始") {
    SupportDiagnosticsCapturePreview(startedAt: nil)
}

#Preview("诊断记录中") {
    SupportDiagnosticsCapturePreview(startedAt: Date(timeIntervalSinceNow: -37))
}
