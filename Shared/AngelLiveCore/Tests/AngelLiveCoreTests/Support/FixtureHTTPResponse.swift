import Foundation
import os

// The immutable payload and URLProtocol endpoint travel together. The protocol
// owns one Delivery per request, shared with its queued or in-flight response.
struct FixtureHTTPResponse: @unchecked Sendable {
    let protocolInstance: URLProtocol
    let client: any URLProtocolClient
    let response: HTTPURLResponse
    let data: Data
    let delivery: Delivery

    func deliver() {
        delivery.perform {
            client.urlProtocol(protocolInstance, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        delivery.perform { client.urlProtocol(protocolInstance, didLoad: data) }
        delivery.perform { client.urlProtocolDidFinishLoading(protocolInstance) }
    }

    final class Delivery: Sendable {
        private let callbackLock = NSRecursiveLock()
        private let stopped = OSAllocatedUnfairLock(initialState: false)

        func stop() {
            // Publish cancellation before waiting so delivery cannot win the next step.
            stopped.withLock { $0 = true }
            // Drain an in-flight callback, allowing stopLoading to reenter on its own thread.
            callbackLock.withLock {}
        }

        func perform(_ callback: () -> Void) {
            callbackLock.withLock {
                guard !stopped.withLock({ $0 }) else { return }
                callback()
            }
        }
    }
}
