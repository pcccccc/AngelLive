//
//  PluginInstallConsentService.swift
//  AngelLiveTVOS
//
//  tvOS 端的插件安装确认实现:基于 SwiftUI alert + CheckedContinuation。
//  请求方调用 requestConsent(reason:) 挂起,UI 层根据 isPresenting / pendingReason 渲染 alert,
//  用户点继续/取消时调用 resolve(_:) 恢复挂起。
//

import Foundation
import Observation
import AngelLiveCore

@MainActor
@Observable
final class PluginInstallConsentService: PluginInstallConsentRequesting {

    var isPresenting: Bool = false
    var pendingReason: PluginInstallConsentReason?

    @ObservationIgnored
    private var continuation: CheckedContinuation<Bool, Never>?

    // Batch child tasks inherit the presentation that started the download.
    @TaskLocal private static var fullUIPresenter: PluginInstallConsentService?
    @ObservationIgnored private var fullUIPresentationEnded = false
    @ObservationIgnored private var fullUIOperations: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingRequestID: UUID?

    nonisolated init() {}

    func startFullUIOperation(_ operation: @escaping @MainActor () async -> Void) {
        guard !fullUIPresentationEnded else { return }
        let id = UUID()
        fullUIOperations[id] = Task {
            defer { fullUIOperations[id] = nil }
            guard !Task.isCancelled else { return }
            await Self.$fullUIPresenter.withValue(self) { await operation() }
        }
    }

    func endFullUIPresentation() {
        guard !fullUIPresentationEnded else { return }
        fullUIPresentationEnded = true
        cancelFullUIOperations()
    }

    func cancelFullUIOperations() {
        for operation in fullUIOperations.values { operation.cancel() }
        if continuation != nil { resolve(false) }
    }

    func requestConsent(reason: PluginInstallConsentReason) async -> Bool {
        guard let presenter = Self.fullUIPresenter else {
            return await present(reason: reason)
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            let approved = await presenter.present(reason: reason, id: id)
            return approved && !Task.isCancelled
        } onCancel: {
            Task { @MainActor in
                if presenter.pendingRequestID == id { presenter.resolve(false) }
            }
        }
    }

    private func present(reason: PluginInstallConsentReason, id: UUID? = nil) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            if id != nil && (fullUIPresentationEnded || Task.isCancelled) {
                cont.resume(returning: false)
                return
            }
            if let existing = continuation {
                existing.resume(returning: false)
            }
            continuation = cont
            pendingRequestID = id
            pendingReason = reason
            isPresenting = true
        }
    }

    func resolve(_ approved: Bool) {
        isPresenting = false
        let cont = continuation
        continuation = nil
        pendingRequestID = nil
        pendingReason = nil
        cont?.resume(returning: approved)
    }

    var alertTitle: String {
        switch pendingReason {
        case .addingSubscriptionSource:
            return "订阅源安装确认"
        case .installingLoginPlugin, .installingLoginPluginsBatch:
            return "插件登录权限确认"
        case .cloudKitAutoInstall:
            return "iCloud 同步插件确认"
        case .none:
            return ""
        }
    }

    var alertMessage: String {
        switch pendingReason {
        case .addingSubscriptionSource(let url):
            return "订阅源「\(url)」可能包含需要登录的插件。登录类插件会处理您的账号密码或 Cookie，存在凭证泄露风险。请确认该订阅源来自可信来源后再继续。"
        case .installingLoginPlugin(_, let displayName):
            return "插件「\(displayName)」需要您登录对应平台。该过程由插件代码处理您的凭证，存在信息泄露风险。请确认插件来自可信来源后再安装。"
        case .installingLoginPluginsBatch(let plugins):
            return LoginPluginEntry.batchMessage(for: plugins)
        case .cloudKitAutoInstall(let urls):
            return "iCloud 检测到您在其他设备保存的 \(urls.count) 个订阅源，其中可能包含需要登录的插件。请确认这些订阅来自可信来源后再继续自动安装。"
        case .none:
            return ""
        }
    }

    var continueButtonTitle: String {
        switch pendingReason {
        case .addingSubscriptionSource:
            return "继续添加"
        case .installingLoginPlugin, .installingLoginPluginsBatch, .cloudKitAutoInstall:
            return "继续安装"
        case .none:
            return "继续"
        }
    }
}
