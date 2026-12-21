import AngelLiveCore
import Foundation
import SwiftUI

#if os(tvOS)
import UIKit
#endif

enum SupportDiagnosticsNotice {
    case success(String)
    case failure(String)

    var message: String {
        switch self {
        case .success(let message), .failure(let message): message
        }
    }

    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

struct SupportDiagnosticsProgressView: View {
    let phase: SupportDiagnosticsPhase

    var body: some View {
        HStack(spacing: 8) {
            SupportDiagnosticsStepView(number: "1", title: "开始", state: state(for: 1))
            SupportDiagnosticsStepConnector()
            SupportDiagnosticsStepView(number: "2", title: "复现", state: state(for: 2))
            SupportDiagnosticsStepConnector()
            SupportDiagnosticsStepView(number: "3", title: "分享", state: state(for: 3))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("问题诊断步骤")
        .accessibilityValue("第 \(phase.currentStep) 步，共 3 步")
    }

    private func state(for step: Int) -> SupportDiagnosticsStepState {
        if step < phase.currentStep { return .complete }
        if step == phase.currentStep { return .current }
        return .upcoming
    }
}

private enum SupportDiagnosticsStepState {
    case complete
    case current
    case upcoming
}

private struct SupportDiagnosticsStepView: View {
    @ScaledMetric(relativeTo: .caption) private var markerSize = 24
    let number: String
    let title: LocalizedStringKey
    let state: SupportDiagnosticsStepState

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(fillColor)
                    .frame(width: markerSize, height: markerSize)
                if case .complete = state {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                } else {
                    Text(verbatim: number)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(numberColor)
                }
            }
            Text(title)
                .font(.subheadline.weight(state == .current ? .semibold : .regular))
                .foregroundStyle(textColor)
        }
    }

    private var fillColor: Color {
        switch state {
        case .complete: .green
        case .current: Color.accentColor
        case .upcoming: Color.secondary.opacity(0.2)
        }
    }

    private var numberColor: Color {
        switch state {
        case .current, .complete: .white
        case .upcoming: .secondary
        }
    }

    private var textColor: Color {
        switch state {
        case .upcoming: .secondary
        case .current, .complete: .primary
        }
    }
}

private struct SupportDiagnosticsStepConnector: View {
    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .frame(height: 1)
            .frame(maxWidth: 56)
            .accessibilityHidden(true)
    }
}

struct SupportDiagnosticsNoticeView: View {
    let notice: SupportDiagnosticsNotice

    var body: some View {
        Label {
            Text(notice.message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: notice.isFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        }
        .font(.callout)
        .foregroundStyle(notice.isFailure ? .red : .green)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .accessibilityLabel(notice.isFailure ? "诊断操作失败：\(notice.message)" : "诊断操作成功：\(notice.message)")
    }
}

struct SupportDiagnosticsSystemBackground: View {
    var body: some View {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #elseif os(tvOS)
        Rectangle().fill(.background)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

struct SupportDiagnosticsDuration {
    static func text(_ interval: TimeInterval) -> String {
        let totalSeconds = max(0, Int(interval.rounded(.down)))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        let secondsText = seconds < 10 ? "0\(seconds)" : String(seconds)
        return "\(minutes):\(secondsText)"
    }

    static func accessibilityText(_ interval: TimeInterval) -> String {
        let totalSeconds = max(0, Int(interval.rounded(.down)))
        return "\(totalSeconds / 60) 分 \(totalSeconds % 60) 秒"
    }
}

struct SupportDiagnosticsReportTextView: View {
    let reportText: String?
    let isPreviewTruncated: Bool

    private var reportLabel: String {
        isPreviewTruncated ? "诊断报告预览，仅显示前部内容" : "完整诊断报告文本"
    }

    var body: some View {
        Group {
            if let reportText {
                #if os(tvOS)
                SupportDiagnosticsTVReportTextView(reportText: reportText, reportLabel: reportLabel)
                    .accessibilityLabel(reportLabel)
                #else
                ScrollView(.vertical) {
                    Text(verbatim: reportText)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .accessibilityLabel(reportLabel)
                #endif
            } else {
                ProgressView("正在生成诊断报告…")
                    #if os(tvOS)
                    .frame(maxWidth: .infinity)
                    #else
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    #endif
            }
        }
        #if os(tvOS)
        .frame(maxWidth: .infinity)
        .frame(height: 520, alignment: .leading)
        #else
        .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity, alignment: .topLeading)
        #endif
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

#if os(tvOS)
private struct SupportDiagnosticsTVReportTextView: UIViewRepresentable {
    let reportText: String
    let reportLabel: String

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isSelectable = true
        textView.isUserInteractionEnabled = true
        textView.isScrollEnabled = true
        textView.panGestureRecognizer.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.indirect.rawValue)
        ]
        textView.backgroundColor = .clear
        textView.textColor = .label

        let baseFootnotePointSize = UIFont.preferredFont(
            forTextStyle: .footnote,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
        let footnoteFont = UIFont.monospacedSystemFont(
            ofSize: baseFootnotePointSize,
            weight: .regular
        )
        textView.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: footnoteFont)
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        textView.textContainer.lineFragmentPadding = 0
        textView.text = reportText
        textView.accessibilityLabel = reportLabel
        textView.accessibilityHint = "使用上下方向浏览文本，使用左右方向切换焦点"
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        uiView.accessibilityLabel = reportLabel
        guard uiView.text != reportText else { return }
        uiView.text = reportText
        uiView.setContentOffset(.zero, animated: false)
    }
}
#endif

#if os(tvOS)
struct SupportDiagnosticsTVBackNavigation: ViewModifier {
    @Environment(\.tvFullUIBackNavigation) private var usesFullUIBackNavigation
    let enabled: Bool
    let perform: () -> Void

    func body(content: Content) -> some View {
        if usesFullUIBackNavigation {
            content.tvFullUIBackCommand(enabled: enabled, perform: perform)
        } else {
            content.onExitCommand(perform: perform)
        }
    }
}

enum SupportDiagnosticsTVFocus: Hashable {
    case start
    case recordReturn
    case stop
    case reportPreview
    case reportSaving
    case reportDescription
    case reportRestart
    case reportClear
    case descriptionInput
    case descriptionSave
    case descriptionCancel
    case previewDownload
    case previewReturn
    case previewRetry
}

struct SupportDiagnosticsTVOperationRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void
    let focusedAction: FocusState<SupportDiagnosticsTVFocus?>.Binding
    let focusTarget: SupportDiagnosticsTVFocus
    let accessibilityHint: LocalizedStringKey

    var body: some View {
        Button(action: action) {
            HStack(spacing: 15) {
                Text(title)
                    .font(.body)
                Spacer(minLength: 44)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
            }
        }
        .focused(focusedAction, equals: focusTarget)
        .accessibilityLabel(title)
        .accessibilityHint(accessibilityHint)
    }
}

struct SupportDiagnosticsTVNavigationTitle: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey = "问题诊断与反馈") {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(Color.primary)
            .environment(\.colorScheme, .dark)
            .accessibilityAddTraits(.isHeader)
    }
}
#endif
