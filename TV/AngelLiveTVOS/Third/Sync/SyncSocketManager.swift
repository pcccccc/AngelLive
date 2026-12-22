//
//  SyncSocketManager.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/4/1.
//

import Foundation
import AngelLiveCore
import AngelLiveDependencies

nonisolated enum SimpleSyncType: CustomStringConvertible, Sendable {
    
    var description: String {
        switch self {
        case .favorite: return "收藏同步"
        case .history: return "观看历史同步"
        case .danmuBlockWords: return "弹幕屏蔽词同步"
        case .platformCredential: return "平台登录信息同步"
        }
    }
    
    case favorite
    case history
    case danmuBlockWords
    case platformCredential
}

nonisolated let httpPort = 23234
let udpPort = 23235

@MainActor
protocol SyncManagerDelegate: AnyObject {
    func syncManagerDidStart(address: String)
    func syncManagerDidConnectError(error: Error)
    func syncManagerDidReceiveRequest(type: SimpleSyncType, needOverlay: Bool, rooms: [LiveModel]) -> SyncRoomImportResponse
    func syncManagerDidReceiveImport(_ request: ResolvedRoomImport) -> SyncRoomImportResponse
}

nonisolated enum SyncRoomImportResponse: String, Sendable {
    case accepted = "success"
    case invalidPayload = "invalid payload"
    case noRecognizedRooms = "no recognized rooms"
    case busy = "sync busy"
    case unavailable = "sync unavailable"
}

@MainActor
final class SyncManager {
    private static var closingTask: Task<Void, Never>?
    private var service: Task<Void, Never>?
    private weak var delegate: SyncManagerDelegate?

    init(delegate: SyncManagerDelegate) {
        self.delegate = delegate
    }

    func run() async {
        // A rapid dismiss/reopen can overlap the previous port's async close.
        let closing = Self.closingTask
        let task = Task {
            await closing?.value
            guard !Task.isCancelled else { return }
            await serve()
        }
        service = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        delegate = nil
        service = nil
    }

    func closeServer() {
        delegate = nil
        guard let service else { return }
        Self.closingTask = service
        service.cancel()
    }

    @concurrent
    nonisolated private func serve() async {
        let receiveImport: @Sendable (SimpleSyncType, Bool, Data?) async -> SyncRoomImportResponse? = { [weak self] type, needOverlay, data in
            guard let self else { return .unavailable }
            return await self.receiveImport(type: type, needOverlay: needOverlay, data: data)
        }

        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let bootstrap = ServerBootstrap(group: group)
            .childChannelInitializer { @Sendable channel in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.configureHTTPServerPipeline()
                    try pipeline.addHandler(HTTPHandler(receiveImport: receiveImport))
                }
            }
            .childChannelOption(ChannelOptions.maxMessagesPerRead, value: 1)
            .childChannelOption(ChannelOptions.recvAllocator, value: AdaptiveRecvByteBufferAllocator())

        do {
            let host = Common.getWiFiIPAddress(includeLANFallback: false)
            let channel = try await bootstrap.bind(host: host ?? "localhost", port: httpPort).get()
            // EventLoopFuture.get() does not observe cancellation. Installing the
            // handler after bind also closes a channel created after dismissal.
            try await withTaskCancellationHandler {
                if !Task.isCancelled {
                    await didStart(address: "\(host ?? ""):\(httpPort)")
                }
                try await channel.closeFuture.get()
            } onCancel: {
                channel.close(promise: nil)
            }
        } catch {
            if !Task.isCancelled { await didFail(error) }
        }
        do {
            try await group.shutdownGracefully()
        } catch {
            Logger.warning("Sync event loop shutdown failed.", category: .sync)
        }
    }

    private func didStart(address: String) {
        guard !Task.isCancelled else { return }
        delegate?.syncManagerDidStart(address: address)
    }

    private func didFail(_ error: Error) {
        delegate?.syncManagerDidConnectError(error: error)
        Logger.warning("Sync server startup failed.", category: .sync)
    }

    private func receiveImport(type: SimpleSyncType, needOverlay: Bool, data: Data?) async -> SyncRoomImportResponse? {
        if LANRoomImport.hasAvailableSources {
            guard let data, let request = await Self.decodeImport(data, type: type, needOverlay: needOverlay) else {
                return .invalidPayload
            }
            guard LANRoomImport.hasAvailableSources, let delegate else { return .unavailable }
            return delegate.syncManagerDidReceiveImport(request)
        }

        guard let data, let rooms = await Self.decodeLegacyImport(data) else { return nil }
        guard !LANRoomImport.hasAvailableSources, let delegate else { return .unavailable }
        return delegate.syncManagerDidReceiveRequest(type: type, needOverlay: needOverlay, rooms: rooms)
    }

    @concurrent
    nonisolated private static func decodeImport(_ data: Data, type: SimpleSyncType, needOverlay: Bool) async -> ResolvedRoomImport? {
        guard let payload = try? LANRoomImport.decode(data, requiresRoomID: type == .history) else { return nil }
        return await ResolvedRoomImport(type: type, needOverlay: needOverlay, payload: payload)
    }

    @concurrent
    nonisolated private static func decodeLegacyImport(_ data: Data) async -> [LiveModel]? {
        guard let bodyString = String(data: data, encoding: .utf8) else { return nil }
        return HTTPHandler.formatDatas(bodyString: bodyString)
    }
}


class UDPListener: NSObject, GCDAsyncUdpSocketDelegate {
    
    var udpSocket: GCDAsyncUdpSocket?
    
    override init() {
        super.init()
        udpSocket = GCDAsyncUdpSocket(delegate: self, delegateQueue: DispatchQueue.main)
        do {
            try udpSocket?.bind(toPort: UInt16(udpPort)) // 绑定到任意可用端口
            try udpSocket?.beginReceiving() // 开始接收数据
        } catch {
            Logger.warning("Failed to start UDP server: \(error)", category: .sync)
        }
    }
    
    func closeServer() {
        udpSocket?.close()
    }
    
    // GCDAsyncUdpSocketDelegate 方法
    func udpSocket(_ sock: GCDAsyncUdpSocket, didReceive data: Data, fromAddress address: Data, withFilterContext filterContext: Any?) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["type"] as? String == "hello" else { return }
        let response = ["id": UUID().uuidString, "type": "tv", "name": Common.hostName() ?? "Apple TV"]
        if let responseData = try? JSONSerialization.data(withJSONObject: response) {
            udpSocket?.send(responseData, toAddress: address, withTimeout: 10, tag: 0)
        }
    }
}


// Each connection owns a handler whose request state lives on its NIO event loop.
nonisolated private final class HTTPHandler: ChannelInboundHandler {
    
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart
    var response: HTTPServerResponsePart?
    var responseBody: HTTPServerResponsePart?
    private var requestBody: ByteBuffer?
    private var isFinishing = false
    var requestHeaderT: HTTPRequestHead?
    private let receiveImport: @Sendable (SimpleSyncType, Bool, Data?) async -> SyncRoomImportResponse?

    init(receiveImport: @escaping @Sendable (SimpleSyncType, Bool, Data?) async -> SyncRoomImportResponse?) {
        self.receiveImport = receiveImport
    }

    private func jsonString(_ dict: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: dict)).flatMap { String(data: $0, encoding: .utf8) }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !isFinishing else { return }
        let reqPart = self.unwrapInboundIn(data)
        var headers = NIOHTTP1.HTTPHeaders()
        headers.add(name: "Content-Type", value: "application/json")
        switch reqPart {
        case .head(let requestHeader):
            requestBody = nil
            requestHeaderT = requestHeader
            if requestHeader.uri == "/" {
                responseBody = HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(string: "Hello, World!")))
                response = .head(HTTPResponseHead(version: requestHeader.version, status: .ok))
            }else if requestHeader.uri == "/info" {
                let infoDict: [String: Any] = [
                    "id": UUID().uuidString,
                    "type": "tv",
                    "name": Common.hostName() ?? "Apple TV",
                    "version": "1.2.0",
                    "address": Common.getWiFiIPAddress(includeLANFallback: false) ?? "127.0.0.1",
                    "port": httpPort
                ]
                let resp = (try? JSONSerialization.data(withJSONObject: infoDict)).flatMap { String(data: $0, encoding: .utf8) }
                
                responseBody = HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(string: resp ?? "")))
                response = .head(HTTPResponseHead(version: requestHeader.version, status: .ok, headers: headers))
            }
        case .body(var byteBuffer):
            // 处理请求体
            if requestBody == nil {
                requestBody = byteBuffer
            } else {
                requestBody?.writeBuffer(&byteBuffer)
            }
        case .end:
            isFinishing = true
            if let request = requestHeaderT {
                if request.uri.contains("sync/follow") {
                    sendImportResponse(type: .favorite, request: request, headers: headers, context: context)
                    return
                }
                if request.uri.contains("sync/history") {
                    sendImportResponse(type: .history, request: request, headers: headers, context: context)
                    return
                }
                if let body = requestBody, body.getString(at: 0, length: body.readableBytes) != nil,
                   request.uri.contains("blocked_word") || request.uri.contains("account/") {
                    setJSONResponse(status: false, message: "Apple TV 端暂不支持此功能", version: request.version, headers: headers)
                }
            }
            finishResponse(headers: headers, context: context)
        }
    }

    private func sendImportResponse(type: SimpleSyncType, request: HTTPRequestHead, headers: NIOHTTP1.HTTPHeaders, context: ChannelHandlerContext) {
        let overlay = getOverlayFormat(url: request.uri)
        let data = requestBody.map { Data($0.readableBytesView) }
        requestBody = nil
        let version = request.version
        let receiveImport = self.receiveImport
        let loopBound = NIOLoopBound((self, context), eventLoop: context.eventLoop)
        context.eventLoop.makeFutureWithTask {
            await receiveImport(type, overlay, data)
        }.whenSuccess { reply in
            let (handler, context) = loopBound.value
            if let reply {
                handler.setJSONResponse(status: reply == .accepted, message: reply.rawValue, version: version, headers: headers)
            }
            handler.finishResponse(headers: headers, context: context)
        }
    }

    private func setJSONResponse(status: Bool, message: String, version: HTTPVersion, headers: NIOHTTP1.HTTPHeaders) {
        let body = jsonString(["status": status, "message": message]) ?? ""
        responseBody = .body(.byteBuffer(ByteBuffer(string: body)))
        response = .head(HTTPResponseHead(version: version, status: .ok, headers: headers))
    }

    private func finishResponse(headers: NIOHTTP1.HTTPHeaders, context: ChannelHandlerContext) {
        let head = response ?? .head(HTTPResponseHead(version: .init(major: 1, minor: 1), status: .ok, headers: headers))
        let body = responseBody ?? .body(.byteBuffer(ByteBuffer(string: "welcome")))
        context.write(wrapOutboundOut(head), promise: nil)
        context.write(wrapOutboundOut(body), promise: nil)
        requestBody = nil
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        context.close(promise: nil)
    }

    static func formatDatas(bodyString: String) -> [LiveModel] {
        var tempArray:[LiveModel] = []
        if let data = bodyString.data(using: .utf8),
           let respFollowList = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in respFollowList {
                guard let liveType = LiveParseJSPlatformManager.liveType(forSiteId: item["siteId"] as? String) else { continue }
                tempArray.append(LiveModel(userName: item["userName"] as? String ?? "", roomTitle: "", roomCover: "", userHeadImg: item["face"] as? String ?? "", liveType: liveType, liveState: nil, userId: "", roomId: item["roomId"] as? String ?? "", liveWatchedCount: nil))
            }
        }
        return tempArray
    }

    private func getOverlayFormat(url: String) -> Bool {
        do {
            let pattern = "\\?overlay=(\\d+)"
            let regex = try NSRegularExpression(pattern: pattern)
            let nsString = url as NSString
            let results = regex.matches(in: url, options: [], range: NSMakeRange(0, nsString.length))
            var overlay = "0"
            for result in results {
                overlay = nsString.substring(with: result.range(at: 1))
            }
            return Int(overlay) == 1
        } catch {
            return false
        }
    }
}
