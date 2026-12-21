//
//  KSPlayerConsoleBridge.swift
//  AngelLive
//
//  仅向已启用的 App 内控制台或诊断会话转发播放器日志。
//

import Foundation
import AngelLiveCore
import AngelLiveDependencies
import KSPlayer
import KSPlayerUI

nonisolated final class KSPlayerConsoleBridge: LogHandler, Sendable {

    private let label: String

    init(label: String = "KSPlayer") {
        self.label = label
    }

    func log(level: KSPlayer.LogLevel, message: CustomStringConvertible, file: String, function: String, line: UInt) {
        guard PluginConsoleService.shared.shouldAcceptExternalPlayerLogs else { return }
        let capturedSessionID = PluginConsoleService.shared.diagnosticSessionID
        let occurredAt = Date()
        let text = message.description
        let status: PluginConsoleEntryStatus
        switch level {
        case .panic, .fatal, .error:
            status = .error
        default:
            status = .success
        }

        let tag = label
        let method = "\(level.description) · \(function)"
        let requestBody = "\(file):\(line)"
        Task { @MainActor in
            PluginConsoleService.shared.recordCompletedLog(
                tag: tag,
                method: method,
                status: status,
                kind: .playerLog,
                timestamp: occurredAt,
                diagnosticSessionID: capturedSessionID,
                captureCurrentDiagnosticSession: false,
                requestBody: requestBody,
                responseBody: text,
                errorMessage: status == .error ? text : nil
            )
        }
    }
}
