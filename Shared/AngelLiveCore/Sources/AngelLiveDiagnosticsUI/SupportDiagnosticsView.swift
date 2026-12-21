//
//  SupportDiagnosticsView.swift
//  AngelLiveDiagnosticsUI
//
//  用户可控的问题诊断与反馈界面。诊断报告只在用户停止录制后生成，
//  分享前始终先显示本地预览。
//

import AngelLiveCore
import Foundation
import SwiftUI

private struct SupportDiagnosticsEnabledKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    /// Hosts opt into showing support diagnostics entry points in their FullUI surface.
    var supportDiagnosticsEnabled: Bool {
        get { self[SupportDiagnosticsEnabledKey.self] }
        set { self[SupportDiagnosticsEnabledKey.self] = newValue }
    }
}

public extension View {
    /// Enables the user-facing support diagnostics entry points for this view tree.
    func supportDiagnosticsEnabled(_ enabled: Bool = true) -> some View {
        environment(\.supportDiagnosticsEnabled, enabled)
    }

    /// Records scene transitions while diagnostics are enabled and stops recording when disabled.
    func supportDiagnosticsHost(enabled: Bool) -> some View {
        modifier(SupportDiagnosticsHostModifier(enabled: enabled))
    }
}

private struct SupportDiagnosticsHostModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .supportDiagnosticsEnabled(enabled)
            .onChange(of: enabled) { _, enabled in
                if !enabled { SupportDiagnosticsService.shared.stopRecordingIfNeeded() }
            }
            .onChange(of: scenePhase) { previous, current in
                guard enabled else { return }
                if current == .background {
                    SupportDiagnosticsService.shared.recordAction(.enteredBackground)
                } else if current == .active, previous != .active {
                    SupportDiagnosticsService.shared.recordAction(.returnedForeground)
                }
            }
    }
}

enum SupportDiagnosticsPhase {
    case start
    case recording
    case processing
    case report

    var currentStep: Int {
        switch self {
        case .start: 1
        case .recording, .processing: 2
        case .report: 3
        }
    }
}

/// Records a user-controlled support session and presents its local report.
///
/// The view deliberately does not own a navigation container. Hosts can put it in
/// a `NavigationStack`, sheet, or full-screen cover while preserving their platform
/// presentation and dismissal behavior.
@MainActor
public struct SupportDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usesMacSettingsPresentation) private var usesSettingsPresentation

    @State private var service = SupportDiagnosticsService.shared
    @State private var description: String
    @State private var savedDescription: String
    @State private var isSavingDescription = false
    @State private var previewAfterSave = false
    @State private var notice: SupportDiagnosticsNotice?
    @State private var isPreviewPresented = false
    @State private var showRestartConfirmation = false
    @State private var showDiscardConfirmation = false

    #if os(tvOS)
    @Environment(\.tvFullUIBackNavigation) private var usesFullUIBackNavigation
    @State private var isDescriptionEditorPresented = false
    @FocusState private var focusedReportAction: SupportDiagnosticsTVFocus?
    #endif

    public init() {
        let initialDescription = SupportDiagnosticsService.shared.lastReport?.userDescription ?? ""
        _description = State(initialValue: initialDescription)
        _savedDescription = State(initialValue: initialDescription)
    }

    private var phase: SupportDiagnosticsPhase {
        if service.isRecording { return .recording }
        // During finalization lastReport can still belong to the previous recording.
        if service.isProcessing && !isSavingDescription { return .processing }
        return service.lastReport == nil ? .start : .report
    }

    private var contentMaxWidth: CGFloat {
        #if os(tvOS)
        return .infinity
        #else
        if usesSettingsPresentation { return .infinity }
        switch phase {
        case .report:
            return 680
        case .start, .recording, .processing:
            return 560
        }
        #endif
    }

    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        return 0
        #elseif os(macOS)
        if usesSettingsPresentation { return 20 }
        if case .report = phase { return 20 }
        return 24
        #else
        20
        #endif
    }

    private var verticalPadding: CGFloat {
        #if os(tvOS)
        return 60
        #elseif os(macOS)
        if case .report = phase { return 24 }
        return 20
        #else
        24
        #endif
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                #if !os(tvOS)
                if case .report = phase {
                    SupportDiagnosticsProgressView(phase: phase)
                }
                #endif

                if isSavingDescription {
                    ProgressView("正在整理诊断报告…")
                        #if os(tvOS)
                        .focusable()
                        .focused($focusedReportAction, equals: .reportSaving)
                        #endif
                } else if let errorMessage = service.errorMessage, !errorMessage.isEmpty {
                    SupportDiagnosticsNoticeView(notice: .failure(errorMessage))
                } else if let notice {
                    SupportDiagnosticsNoticeView(notice: notice)
                }

                switch phase {
                case .start, .recording, .processing:
                    #if os(tvOS)
                    SupportDiagnosticsTVCapturePhase(
                        startedAt: service.startedAt,
                        isProcessing: service.isProcessing,
                        onStart: startRecording,
                        onReturn: { dismiss() },
                        onStop: stopRecording
                    )
                    #else
                    if service.isProcessing {
                        ProgressView("正在整理诊断报告…")
                            .frame(maxWidth: .infinity)
                    } else {
                        SupportDiagnosticsCapturePhase(
                            startedAt: service.startedAt,
                            onStart: startRecording,
                            onReturn: { dismiss() },
                            onStop: stopRecording
                        )
                    }
                    #endif
                case .report:
                    if let report = service.lastReport {
                        #if os(tvOS)
                        SupportDiagnosticsTVReportPhase(
                            startedAt: report.startedAt,
                            endedAt: report.endedAt,
                            sessionID: report.sessionID,
                            actionCount: report.actions.count,
                            entryCount: report.entries.count,
                            failureTitle: report.failure?.title,
                            failureMessage: report.failure?.message,
                            isErrorSnapshot: isErrorSnapshot(report),
                            description: $description,
                            savedDescription: savedDescription,
                            isDescriptionEditorPresented: $isDescriptionEditorPresented,
                            focusedAction: $focusedReportAction,
                            onSaveDescription: { [sessionID = report.sessionID] draft in
                                await saveDescription(draft, for: sessionID)
                            },
                            onOpenPreview: openPreview,
                            onRestart: { showRestartConfirmation = true },
                            onClear: { showDiscardConfirmation = true }
                        )
                        .disabled(isSavingDescription && !isDescriptionEditorPresented)
                        .id(report.sessionID)
                        #else
                        SupportDiagnosticsReportPhase(
                            startedAt: report.startedAt,
                            endedAt: report.endedAt,
                            actionCount: report.actions.count,
                            entryCount: report.entries.count,
                            failureTitle: report.failure?.title,
                            failureMessage: report.failure?.message,
                            isErrorSnapshot: isErrorSnapshot(report),
                            description: $description,
                            savedDescription: savedDescription,
                            onSaveDescription: { saveDescription() },
                            onOpenPreview: openPreview,
                            onRestart: { showRestartConfirmation = true },
                            onClear: { showDiscardConfirmation = true }
                        )
                        .disabled(isSavingDescription)
                        #endif
                    }
                }
            }
            .frame(maxWidth: contentMaxWidth, alignment: .leading)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background {
            SupportDiagnosticsSystemBackground()
                .ignoresSafeArea()
        }
        #if os(tvOS)
        .focusSection()
        .modifier(SupportDiagnosticsTVBackNavigation(
            enabled: !isPreviewPresented && !isDescriptionEditorPresented &&
                !showRestartConfirmation && !showDiscardConfirmation
        ) {
            if isPreviewPresented {
                isPreviewPresented = false
            } else {
                dismiss()
            }
        })
        #endif
        .navigationTitle("问题诊断与反馈")
        .macSettingsPage("问题诊断与反馈")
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
        #if os(tvOS)
        .fullScreenCover(isPresented: $isPreviewPresented, onDismiss: {
            if usesFullUIBackNavigation { focusedReportAction = .reportPreview }
        }) {
            NavigationStack {
                SupportDiagnosticsReportPreviewView(service: service)
            }
            .preferredColorScheme(.dark)
            .interactiveDismissDisabled(usesFullUIBackNavigation)
        }
        #else
        .navigationDestination(isPresented: $isPreviewPresented) {
            SupportDiagnosticsReportPreviewView(service: service)
        }
        #endif
        .onAppear {
            syncDescriptionFromReport()
        }
        .onDisappear {
            previewAfterSave = false
        }
        .onChange(of: service.lastReport?.sessionID) { _, _ in
            // A different report owns a different draft, including when its
            // first disk write failed but the new snapshot is available.
            description = service.lastReport?.userDescription ?? ""
            savedDescription = description
            notice = nil
            #if os(tvOS)
            isDescriptionEditorPresented = false
            #endif
        }
        .onChange(of: service.errorMessage) { _, newErrorMessage in
            guard let newErrorMessage, !newErrorMessage.isEmpty else { return }
            notice = .failure(newErrorMessage)
        }
        .alert("重新记录？", isPresented: $showRestartConfirmation) {
            Button("取消", role: .cancel) {}
            Button("重新记录", role: .destructive) {
                startRecording()
            }
        } message: {
            Text("新的录制会替换最近一份诊断报告。")
        }
        .alert("确认清除报告？", isPresented: $showDiscardConfirmation) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                clearReport()
            }
        } message: {
            Text("清除后，本机保存的诊断报告将被删除。")
        }
        #if os(tvOS)
        .onChange(of: isSavingDescription) { _, saving in
            guard phase == .report, !isDescriptionEditorPresented, !isPreviewPresented else { return }
            focusedReportAction = saving ? .reportSaving : (previewAfterSave ? .reportPreview : .reportDescription)
        }
        .onChange(of: service.isRecording) { _, isRecording in
            if isRecording { isDescriptionEditorPresented = false }
        }
        .onChange(of: showRestartConfirmation) { _, isPresented in
            if usesFullUIBackNavigation && !isPresented && phase == .report {
                focusedReportAction = .reportRestart
            }
        }
        .onChange(of: showDiscardConfirmation) { _, isPresented in
            if usesFullUIBackNavigation && !isPresented && phase == .report {
                focusedReportAction = .reportClear
            }
        }
        #endif
    }

    private func startRecording() {
        guard !service.isProcessing else { return }
        notice = nil
        service.startRecording()
        if let errorMessage = service.errorMessage, !errorMessage.isEmpty {
            notice = .failure(errorMessage)
        }
    }

    private func stopRecording() {
        guard let startedAt = service.startedAt, !service.isProcessing else { return }
        notice = nil
        Task {
            guard service.startedAt == startedAt else { return }
            await service.stopRecordingAsync()
        }
    }

    private func saveDescription(thenPreview: Bool = false) {
        guard !isSavingDescription, !service.isProcessing, !service.isRecording,
              let sessionID = service.lastReport?.sessionID else { return }
        let revision = service.currentReportRevision
        let draft = description
        previewAfterSave = thenPreview
        Task {
            guard revision == service.currentReportRevision, description == draft,
                  await saveDescription(draft, for: sessionID) == nil else { return }
            if thenPreview {
                if previewAfterSave && description == savedDescription {
                    isPreviewPresented = true
                }
            } else {
                notice = .success("补充已保存。")
            }
        }
    }

    private func saveDescription(_ draft: String, for sessionID: UUID) async -> String? {
        guard !isSavingDescription, !service.isProcessing, !service.isRecording,
              service.lastReport?.sessionID == sessionID else {
            return "报告已更新，请返回后重试。"
        }
        let revision = service.currentReportRevision
        isSavingDescription = true
        defer { isSavingDescription = false }
        description = draft
        notice = nil
        await service.updateDescriptionAsync(draft)
        guard !service.isRecording, !service.isProcessing,
              service.currentReportRevision == revision &+ 1,
              let report = service.lastReport, report.sessionID == sessionID else {
            return "报告已更新，请返回后重试。"
        }

        // A failed write still changes the in-memory report. Keep the dirty draft for retry.
        if let errorMessage = service.errorMessage, !errorMessage.isEmpty {
            notice = .failure(errorMessage)
            return errorMessage
        }
        savedDescription = report.userDescription ?? ""
        if description == draft { description = savedDescription }
        return nil
    }

    private func openPreview() {
        guard service.lastReport != nil, !service.isRecording, !service.isProcessing,
              !isSavingDescription, !isPreviewPresented else { return }
        if description != savedDescription {
            saveDescription(thenPreview: true)
        } else {
            isPreviewPresented = true
        }
    }

    private func clearReport() {
        guard !service.isProcessing else { return }
        service.discardReport()
        description = ""
        savedDescription = ""
        if let errorMessage = service.errorMessage, !errorMessage.isEmpty {
            notice = .failure(errorMessage)
        } else {
            notice = .success("诊断报告已清除。")
        }
    }

    private func syncDescriptionFromReport() {
        // A failed updateDescription mutates the in-memory snapshot before the
        // save error is known. Keep the edit visible until the user can retry.
        guard !isSavingDescription, service.errorMessage == nil else { return }
        let reportDescription = service.lastReport?.userDescription ?? ""
        description = reportDescription
        savedDescription = reportDescription
    }

    private func isErrorSnapshot(_ report: SupportDiagnosticReport) -> Bool {
        report.failure != nil
            && report.actions.isEmpty
            && report.entries.isEmpty
            && report.startedAt == report.endedAt
    }

}
