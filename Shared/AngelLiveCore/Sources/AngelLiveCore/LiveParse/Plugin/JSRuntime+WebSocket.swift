import Foundation
@preconcurrency import JavaScriptCore

extension JSRuntime {
    func deliverHostWebSocketEvent(owner: UUID, sessionID: String, json: String, terminal: Bool) {
        enqueueOnRuntimeQueue { [weak self] in
            guard let self,
                  owner == self.hostWebSocketOwner,
                  HostWebSocketRegistry.isActive(owner: owner),
                  let handler = self.hostWebSocketHandlers[sessionID] else { return }
            handler.call(withArguments: [json])
            self.drainHostPromiseJobs()
            if terminal { self.hostWebSocketHandlers.removeValue(forKey: sessionID) }
        }
    }

    var hostWebSocketPluginID: String { pluginId }
    var hostWebSocketCredentialDomains: [String] { credentialDomains }
    var hostWebSocketSessionOverride: LiveParsePlatformSession? { platformSessionOverride }

    func resolveHostWebSocket(_ callback: JSValue) {
        nonisolated(unsafe) let callback = callback
        enqueueOnRuntimeQueue {
            guard HostWebSocketRegistry.isActive(owner: self.hostWebSocketOwner) else { return }
            callback.call(withArguments: [])
            self.drainHostPromiseJobs()
        }
    }

    func rejectHostWebSocket(_ callback: JSValue, message: String) {
        nonisolated(unsafe) let callback = callback
        enqueueOnRuntimeQueue {
            guard HostWebSocketRegistry.isActive(owner: self.hostWebSocketOwner) else { return }
            callback.call(withArguments: [message])
            self.drainHostPromiseJobs()
        }
    }
}
