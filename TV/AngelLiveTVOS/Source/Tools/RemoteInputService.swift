// RemoteInputService.swift
// AngelLiveTVOS
//
// 轻量 HTTP 服务，监听本地端口，让手机浏览器通过网页表单向 tvOS 发送文本输入。
// 无需第三方依赖，纯 Network.framework 实现。

import Foundation
import Network
import Observation
import AngelLiveDependencies
import AngelLiveCore

/// 只有普通表单进入共享的 lastEvent。翻译配置仅交给生成该二维码的页面。
struct RemoteInputEvent {
    enum Field {
        case text(TextInput)
        case translationAPI(sessionID: UUID, configuration: TranslationAPI)
    }

    struct TextInput: Identifiable {
        enum Field: String {
            case title, url, search, cookie, config
        }

        // 即使两次提交相同内容，SwiftUI 也能以新 id 识别每次提交。
        let id = UUID()
        let field: Field
        let value: String
        var url: String?
        var title: String?
    }

    struct TranslationAPI {
        let baseURL: String?
        let apiKey: String?
        let model: String?
    }

    let field: Field

    init?(form: String) {
        var values: [String: String] = [:]
        for pair in form.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let key = parts[0].removingPercentEncoding,
                  let value = parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                  values.updateValue(value, forKey: key) == nil else { return nil }
        }
        if values["field"] == "translationAPI" {
            guard let token = values["session"], let id = UUID(uuidString: token) else { return nil }
            func nonempty(_ key: String) -> String? {
                guard let value = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty else { return nil }
                return value
            }
            let configuration = TranslationAPI(
                baseURL: nonempty("baseURL"), apiKey: nonempty("apiKey"), model: nonempty("model")
            )
            guard configuration.baseURL != nil || configuration.apiKey != nil || configuration.model != nil else {
                return nil
            }
            field = .translationAPI(sessionID: id, configuration: configuration)
        } else if let url = values["url_value"] {
            // 标题与地址作为一次提交，防止连续两次更新被 SwiftUI 合并。
            let title = values["title_value"].flatMap { $0.isEmpty ? nil : $0 }
            field = .text(TextInput(field: .config, value: url, url: url, title: title))
        } else {
            guard values["title_value"] == nil, let key = values["field"],
                  let name = TextInput.Field(rawValue: key), let value = values["value"] else { return nil }
            field = .text(TextInput(field: name, value: value))
        }
    }
}

@MainActor
@Observable
final class RemoteInputService {

    private(set) var isRunning = false
    private(set) var isStarting = false
    private let usesFullUI: @MainActor () -> Bool
    private var lanAddress = ""
    private var primaryAddress = ""
    // 插件可用性会在同一服务的生命周期内切换，精简版始终取原来的主网口地址。
    var localIPAddress: String { usesFullUI() ? lanAddress : primaryAddress }
    private(set) var port: UInt16 = 8080

    // 最新收到的输入事件，View 通过 onChange 监听
    private(set) var lastEvent: RemoteInputEvent.TextInput?

    private var listener: NWListener?
    private var translationSessionID: UUID?
    @ObservationIgnored private var receiveTranslation: (@MainActor (RemoteInputEvent.TranslationAPI) -> Bool)?

    init(usesFullUI: @escaping @MainActor () -> Bool = { true }) {
        self.usesFullUI = usesFullUI
    }

    func beginTranslationInput(
        id: UUID, receive: @escaping @MainActor (RemoteInputEvent.TranslationAPI) -> Bool
    ) {
        translationSessionID = id
        receiveTranslation = receive
    }

    func endTranslationInput(id: UUID) {
        guard translationSessionID == id else { return }
        translationSessionID = nil
        receiveTranslation = nil
    }

    func translationInputURL(id: UUID) -> URL? {
        guard id == translationSessionID, isRunning, !localIPAddress.isEmpty else { return nil }
        // 片段不会出现在 GET 请求中。表单提交时才随正文回传当前页面的随机标识。
        return URL(string: "http://\(localIPAddress):\(port)/translation#\(id.uuidString)")
    }

    func refreshNetworkAddressIfNeeded() {
        if listener == nil || !isRunning {
            start()
        } else {
            // 再次进入搜索或从后台恢复时，原有的非空地址也可能已经失效。
            refreshAddresses()
        }
    }

    private func refreshAddresses() {
        lanAddress = Common.getWiFiIPAddress() ?? ""
        primaryAddress = Common.getWiFiIPAddress(includeLANFallback: false) ?? ""
    }

    func start() {
        refreshAddresses()
        if let listener {
            // 启动中的监听器等待回调。手动重试时才替换停在 waiting 的监听器。
            guard !isRunning, !isStarting else { return }
            listener.cancel()
            self.listener = nil
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            self.listener = listener
            isStarting = true

            listener.newConnectionHandler = { @Sendable [weak self, weak listener] connection in
                // 回调在 listener 的 utility 队列上,跳回主 actor 处理(NWConnection 是 Sendable)
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else {
                        connection.cancel()
                        return
                    }
                    self.handle(connection: connection)
                }
            }

            listener.stateUpdateHandler = { @Sendable [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        if self.localIPAddress.isEmpty { self.refreshAddresses() }
                        self.isStarting = false
                        self.isRunning = true
                    case .waiting:
                        self.isStarting = false
                        self.isRunning = false
                    case .failed, .cancelled:
                        self.listener = nil
                        self.isStarting = false
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            listener.start(queue: .global(qos: .utility))
        } catch {
            Logger.warning("[RemoteInputService] start error: \(error)", category: .sync)
        }
    }

    func stop() {
        if let translationSessionID { endTranslationInput(id: translationSessionID) }
        listener?.cancel()
        listener = nil
        isStarting = false
        isRunning = false
    }

    // MARK: - Connection Handling

    private func handle(connection: NWConnection) {
        connection.start(queue: .global(qos: .utility))
        receiveRequest(connection: connection)
    }

    // TCP 可以把表头和正文拆成多次回调。按字节等到整份表单到齐，
    // 避免一次提交只回填了地址，或把被截断的密钥送进输入框。
    private func receiveRequest(connection: NWConnection, buffered: Data = Data()) {
        let remaining = 65_536 - buffered.count
        guard remaining > 0 else { connection.cancel(); return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) {
            @Sendable [weak self] data, _, isComplete, error in
            guard let self, error == nil, let data, !data.isEmpty else {
                connection.cancel()
                return
            }
            let bytes = buffered + data
            Task { @MainActor in
                if let request = self.completeRequest(in: bytes) {
                    let response = self.processRequest(firstLine: request.line, body: request.body)
                    self.sendResponse(connection: connection, body: response)
                } else if isComplete {
                    connection.cancel()
                } else {
                    self.receiveRequest(connection: connection, buffered: bytes)
                }
            }
        }
    }

    private func completeRequest(in bytes: Data) -> (line: String, body: String)? {
        guard let separator = bytes.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let header = String(decoding: bytes[..<separator.lowerBound], as: UTF8.self)
        let lines = header.components(separatedBy: "\r\n")
        let line = lines.first ?? ""
        guard line.hasPrefix("POST ") else { return (line, "") }
        let lengths = lines.dropFirst().compactMap { line -> String? in
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2, pair[0].lowercased() == "content-length" else { return nil }
            return pair[1].trimmingCharacters(in: .whitespaces)
        }
        guard lengths.count == 1, let length = Int(lengths[0]), length > 0,
              length <= 65_536 - separator.upperBound else { return (line, "") }
        let body = bytes[separator.upperBound...]
        guard body.count >= length else { return nil }
        return (line, String(data: body.prefix(length), encoding: .utf8) ?? "")
    }

    private func processRequest(firstLine: String, body: String) -> String {
        // POST /input — 接收表单提交，返回 JSON 供前端 JS 消费
        if firstLine.hasPrefix("POST /input ") {
            let result = parseFormBody(body)
            let json = (try? JSONEncoder().encode(result)) ?? Data(#"{"success":false}"#.utf8)
            return "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(json.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n" + String(decoding: json, as: UTF8.self)
        }

        // GET /ping — 心跳,供前端轮询展示"已连到 Apple TV"状态
        if firstLine.hasPrefix("GET /ping") {
            let json = "{\"ok\":true}"
            return "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(json.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n\(json)"
        }

        if firstLine.hasPrefix("GET /translation ") {
            guard translationSessionID != nil else {
                return htmlResponse("翻译配置页已关闭，请在 Apple TV 上重新扫码。")
            }
            return htmlResponse(translationPage())
        }

        if firstLine.hasPrefix("GET /search") {
            return htmlResponse(searchPage())
        }

        if firstLine.hasPrefix("GET /cookie") {
            let queryParams = parseQueryParams(from: firstLine)
            let platformTitle = queryParams["platform"] ?? ""
            let hint = queryParams["hint"] ?? ""
            return htmlResponse(cookiePage(platformTitle: platformTitle, hint: hint))
        }

        let pluginInput = firstLine.hasPrefix("GET /config?") && parseQueryParams(from: firstLine)["mode"] == "plugins"
        return htmlResponse(configPage(pluginInput: pluginInput))
    }

    private struct FormResult: Encodable {
        let success: Bool
        let message: String
    }

    private func parseFormBody(_ body: String) -> FormResult {
        guard let event = RemoteInputEvent(form: body) else {
            return FormResult(success: false, message: "请检查输入内容，至少填写一项。")
        }
        switch event.field {
        case let .translationAPI(sessionID, configuration):
            guard sessionID == translationSessionID, let receiveTranslation else {
                return FormResult(success: false, message: "本次扫码已失效，请在 Apple TV 上重新扫码。")
            }
            guard receiveTranslation(configuration) else {
                return FormResult(success: false, message: "配置暂时无法修改，请稍后重试。")
            }
            return FormResult(success: true, message: "已填入，请在 Apple TV 上核对并保存。")
        case .text(let input):
            guard !input.value.isEmpty else {
                return FormResult(success: false, message: input.field == .config ? "地址不能为空" : "内容不能为空")
            }
            lastEvent = input
            if let url = input.url {
                let message = input.title.map { "已填入:\($0) / \(url)" } ?? "已填入地址:\(url)"
                return FormResult(success: true, message: message)
            }
            return FormResult(success: true, message: input.field == .cookie ? "已发送到 Apple TV" : "已发送：\(input.value)")
        }
    }

    private func sendResponse(connection: NWConnection, body: String) {
        let data = Data(body.utf8)
        connection.send(content: data, completion: .contentProcessed { @Sendable _ in
            connection.cancel()
        })
    }

    // MARK: - HTTP Responses

    private func htmlResponse(_ html: String) -> String {
        let bodyData = Data(html.utf8)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        return header + html
    }

    /// Liquid Glass 风格的页面外壳。dark/light 双模式 + 顶部连接状态 + 粘贴板识别 + 提交动画。
    /// - Parameters:
    ///   - documentTitle: 浏览器 tab 标题。
    ///   - pageTitle: 页面主标题(显示在 H1)。
    ///   - subtitle: 副标题描述。
    ///   - body: 主体 HTML(通常是表单卡片 + footer 提示)。
    ///   - showPasteBanner: 是否在顶部展示"粘贴剪贴板链接"横幅(只在含 URL 输入的页面打开)。
    private func pageHTML(
        brand: String = "AngelLive", documentTitle: String, pageTitle: String,
        subtitle: String, body: String, showPasteBanner: Bool = false
    ) -> String {
        let pasteBanner = showPasteBanner ? """
        <button id="paste-banner" class="paste-banner" type="button" style="display:none">
          <span class="paste-banner-icon">⤓</span>
          <span class="paste-banner-text">
            <span class="paste-banner-title">粘贴剪贴板里的链接</span>
            <span class="paste-banner-preview">点击读取剪贴板</span>
          </span>
          <span class="paste-banner-dismiss" aria-label="关闭">×</span>
        </button>
        """ : ""

        return """
        <!DOCTYPE html>
        <html lang="zh">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="apple-mobile-web-app-capable" content="yes">
        <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
        <meta name="theme-color" content="#0c0a1e" media="(prefers-color-scheme: dark)">
        <meta name="theme-color" content="#fff5f0" media="(prefers-color-scheme: light)">
        <title>\(documentTitle)</title>
        <style>
          :root {
            --bg-1: #1a0d2e;
            --bg-2: #0c0a1e;
            --bg-3: #050516;
            --text-1: #f5f5f7;
            --text-2: #a1a1aa;
            --text-3: #71717a;
            --card-bg: rgba(255,255,255,0.06);
            --card-border: rgba(255,255,255,0.12);
            --card-shadow: 0 10px 40px rgba(0,0,0,0.28);
            --input-bg: rgba(255,255,255,0.08);
            --input-bg-focus: rgba(255,255,255,0.14);
            --accent: #FF815E;
            --accent-2: #ff5a3c;
            --accent-soft: rgba(255,129,94,0.16);
            --success: #30d158;
            --error: #ff453a;
          }
          @media (prefers-color-scheme: light) {
            :root {
              --bg-1: #ffe9dc;
              --bg-2: #fff6ef;
              --bg-3: #f6f6f8;
              --text-1: #1c1c1e;
              --text-2: #5a5a63;
              --text-3: #8e8e93;
              --card-bg: rgba(255,255,255,0.7);
              --card-border: rgba(0,0,0,0.06);
              --card-shadow: 0 10px 30px rgba(140,80,40,0.10);
              --input-bg: rgba(255,255,255,0.78);
              --input-bg-focus: #ffffff;
              --accent-soft: rgba(255,129,94,0.14);
            }
          }
          * { box-sizing: border-box; margin: 0; padding: 0; -webkit-tap-highlight-color: transparent; }
          html, body { min-height: 100vh; }
          body {
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
            background: radial-gradient(circle at 20% 0%, var(--bg-1) 0%, var(--bg-2) 45%, var(--bg-3) 100%);
            background-attachment: fixed;
            color: var(--text-1);
            padding: max(20px, env(safe-area-inset-top)) 20px max(28px, env(safe-area-inset-bottom));
            font-size: 17px;
            line-height: 1.45;
            -webkit-font-smoothing: antialiased;
          }
          .container { max-width: 540px; margin: 0 auto; }
          .app-header {
            display: flex; align-items: center; justify-content: space-between;
            margin-bottom: 28px;
          }
          .brand { display: flex; align-items: center; gap: 10px; }
          .brand-mark {
            width: 32px; height: 32px; border-radius: 9px;
            background: linear-gradient(135deg, var(--accent), var(--accent-2));
            display: grid; place-items: center;
            font-weight: 700; color: white; font-size: 16px;
            box-shadow: 0 4px 14px rgba(255,129,94,0.45);
            font-family: ui-serif, "Times New Roman", serif;
            letter-spacing: -0.02em;
          }
          .brand-name {
            font-size: 15px; font-weight: 600; letter-spacing: -0.01em; color: var(--text-1);
          }
          .status-pill {
            display: inline-flex; align-items: center; gap: 7px;
            padding: 7px 12px; border-radius: 999px;
            background: var(--card-bg); border: 1px solid var(--card-border);
            font-size: 12px; font-weight: 500; color: var(--text-2);
            backdrop-filter: blur(20px); -webkit-backdrop-filter: blur(20px);
          }
          .status-dot {
            width: 7px; height: 7px; border-radius: 50%;
            background: var(--success); box-shadow: 0 0 8px currentColor;
            transition: background 0.2s, color 0.2s;
          }
          .status-pill .status-dot { color: var(--success); }
          .status-pill.offline .status-dot { background: var(--text-3); color: var(--text-3); box-shadow: none; }
          .status-pill.offline { color: var(--text-3); }

          .page-title {
            font-size: 30px; font-weight: 700; letter-spacing: -0.02em;
            margin-bottom: 6px; color: var(--text-1);
          }
          .page-subtitle {
            color: var(--text-2); font-size: 15px; margin-bottom: 24px; line-height: 1.45;
          }

          .card {
            background: var(--card-bg); border: 1px solid var(--card-border);
            backdrop-filter: blur(30px) saturate(140%); -webkit-backdrop-filter: blur(30px) saturate(140%);
            border-radius: 20px; padding: 22px;
            box-shadow: var(--card-shadow);
            margin-bottom: 16px;
          }

          .field { margin-bottom: 16px; }
          .field:last-of-type { margin-bottom: 18px; }
          .field-label {
            display: flex; align-items: center; gap: 8px;
            font-size: 12px; font-weight: 600; color: var(--text-2);
            margin-bottom: 8px;
            text-transform: uppercase; letter-spacing: 0.06em;
          }
          .field-label .optional {
            color: var(--text-3); font-weight: 400; text-transform: none; letter-spacing: 0;
          }

          .input, .textarea {
            width: 100%;
            background: var(--input-bg); border: 1.5px solid transparent;
            border-radius: 12px; color: var(--text-1);
            font-size: 16px; padding: 14px 16px; outline: none;
            font-family: inherit;
            transition: background 0.15s, border-color 0.15s;
            -webkit-appearance: none;
          }
          .input:focus, .textarea:focus {
            background: var(--input-bg-focus); border-color: var(--accent);
          }
          .input::placeholder, .textarea::placeholder { color: var(--text-3); }
          .textarea {
            font-family: ui-monospace, "SF Mono", Menlo, monospace;
            font-size: 14px; min-height: 140px; resize: vertical;
          }

          .btn-primary {
            width: 100%; position: relative; overflow: hidden;
            background: linear-gradient(135deg, var(--accent), var(--accent-2));
            color: white; border: none; border-radius: 14px;
            font-size: 17px; font-weight: 600; padding: 16px;
            letter-spacing: -0.01em;
            box-shadow: 0 6px 18px rgba(255,129,94,0.35);
            transition: transform 0.12s, opacity 0.2s, box-shadow 0.2s;
            -webkit-appearance: none; cursor: pointer;
            font-family: inherit;
          }
          .btn-primary:active:not(:disabled) { transform: scale(0.985); box-shadow: 0 4px 10px rgba(255,129,94,0.30); }
          .btn-primary:disabled { opacity: 0.55; cursor: default; }
          .btn-primary.is-success {
            background: var(--success);
            box-shadow: 0 6px 18px rgba(48,209,88,0.35);
          }
          .btn-label, .btn-check {
            display: inline-flex; align-items: center; justify-content: center; gap: 6px;
            transition: opacity 0.22s ease, transform 0.22s ease;
          }
          .btn-check {
            position: absolute; inset: 0;
            opacity: 0; transform: scale(0.85);
            pointer-events: none;
          }
          .btn-primary.is-success .btn-label { opacity: 0; transform: scale(0.92); }
          .btn-primary.is-success .btn-check { opacity: 1; transform: scale(1); }

          .result {
            font-size: 13px; margin-top: 12px; min-height: 18px;
            word-break: break-all; white-space: pre-wrap;
          }
          .result.ok { color: var(--success); }
          .result.err { color: var(--error); }

          .footer-hint {
            text-align: center; margin-top: 24px;
            font-size: 13px; color: var(--text-3); line-height: 1.55;
          }
          .footer-hint code {
            font-family: ui-monospace, "SF Mono", Menlo, monospace;
            background: var(--card-bg); border: 1px solid var(--card-border);
            border-radius: 5px; padding: 1px 6px; font-size: 12px; color: var(--text-2);
          }

          .paste-banner {
            display: flex; align-items: center; gap: 12px;
            width: 100%; background: var(--accent-soft);
            border: 1px solid transparent; border-radius: 14px;
            padding: 12px 14px; margin-bottom: 16px;
            font-family: inherit; font-size: 14px; text-align: left;
            cursor: pointer; -webkit-appearance: none;
            color: var(--text-1);
            animation: slidein 0.35s ease;
          }
          .paste-banner-icon {
            width: 32px; height: 32px; border-radius: 9px; flex-shrink: 0;
            background: var(--accent); color: white;
            display: grid; place-items: center;
            font-size: 16px; font-weight: 700;
          }
          .paste-banner-text { flex: 1; min-width: 0; display: flex; flex-direction: column; }
          .paste-banner-title { color: var(--accent); font-weight: 600; font-size: 13px; }
          .paste-banner-preview {
            color: var(--text-2); font-size: 12px; margin-top: 2px;
            overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
          }
          .paste-banner-dismiss {
            color: var(--text-3); font-size: 20px; line-height: 1;
            padding: 4px 8px; flex-shrink: 0;
          }
          @keyframes slidein {
            from { opacity: 0; transform: translateY(-6px); }
            to { opacity: 1; transform: translateY(0); }
          }
        </style>
        </head>
        <body>
        <div class="container">
          <div class="app-header">
            <div class="brand">
              <div class="brand-mark">A</div>
              <div class="brand-name">\(brand)</div>
            </div>
            <div class="status-pill" id="status-pill">
              <span class="status-dot"></span>
              <span class="status-text">连接中…</span>
            </div>
          </div>

          <h1 class="page-title">\(pageTitle)</h1>
          <p class="page-subtitle">\(subtitle)</p>

          \(pasteBanner)

          \(body)
        </div>

        <script>
        (function(){
          // 心跳:每 4s 探测 /ping,连续 2 次失败再标记离线,避免网络抖动误报。
          var statusEl = document.getElementById('status-pill');
          var statusText = statusEl ? statusEl.querySelector('.status-text') : null;
          var failCount = 0;
          function setOnline(online){
            if (!statusEl) return;
            if (online) {
              statusEl.classList.remove('offline');
              statusText.textContent = '已连到 Apple TV';
            } else {
              statusEl.classList.add('offline');
              statusText.textContent = '已断开';
            }
          }
          function ping(){
            var ctrl = ('AbortController' in window) ? new AbortController() : null;
            var timer = setTimeout(function(){ if (ctrl) ctrl.abort(); }, 2500);
            fetch('/ping', { method: 'GET', cache: 'no-store', signal: ctrl ? ctrl.signal : undefined })
              .then(function(r){
                clearTimeout(timer);
                if (r.ok) { failCount = 0; setOnline(true); }
                else { failCount++; if (failCount >= 2) setOnline(false); }
              })
              .catch(function(){
                clearTimeout(timer);
                failCount++; if (failCount >= 2) setOnline(false);
              });
          }
          ping();
          setInterval(ping, 4000);

          // 表单提交:成功时按钮变 √,1.4s 后清空输入框并复原,失败时显示红色错误。
          window.submitForm = function(form, resultId){
            var data = new FormData(form);
            var result = document.getElementById(resultId);
            var btn = form.querySelector('.btn-primary');
            result.className = 'result'; result.textContent = '';
            var translation = data.get('field') === 'translationAPI';
            if (translation) {
              if (!location.hash.slice(1)) {
                result.className = 'result err';
                result.textContent = '请重新扫描 Apple TV 上的二维码。';
                return false;
              }
              data.set('session', location.hash.slice(1));
            }
            btn.disabled = true;
            fetch('/input', {
              method: 'POST',
              headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
              body: new URLSearchParams(data).toString()
            })
            .then(function(r){ return r.json(); })
            .then(function(j){
              if (j.success) {
                if (translation) form.reset();
                btn.classList.add('is-success');
                result.className = 'result ok';
                result.textContent = j.message || '已同步到 Apple TV';
                setTimeout(function(){
                  if (!translation) form.querySelectorAll('input[type=text], textarea').forEach(function(el){ el.value = ''; });
                  btn.classList.remove('is-success');
                  btn.disabled = false;
                }, 1400);
              } else {
                result.className = 'result err';
                result.textContent = j.message || '发送失败';
                btn.disabled = false;
              }
            })
            .catch(function(){
              result.className = 'result err';
              result.textContent = '发送失败,请重试';
              btn.disabled = false;
            });
            return false;
          };

          // 粘贴板识别:点击 banner 才会读剪贴板(iOS Safari 需用户手势)。
          // 读到 http(s) 链接才填入并隐藏,否则把 banner 转成"剪贴板没有链接"短暂提示。
          var paste = document.getElementById('paste-banner');
          if (paste && navigator.clipboard && navigator.clipboard.readText) {
            paste.style.display = 'flex';
            paste.addEventListener('click', function(e){
              if (e.target.classList.contains('paste-banner-dismiss')) {
                paste.style.display = 'none';
                return;
              }
              navigator.clipboard.readText().then(function(text){
                var trimmed = (text || '').trim();
                if (/^https?:\\/\\/\\S+/i.test(trimmed)) {
                  var target = document.querySelector('input[name="url_value"], input[name="value"]');
                  if (target) { target.value = trimmed; target.focus(); target.blur(); }
                  paste.style.display = 'none';
                } else {
                  paste.querySelector('.paste-banner-title').textContent = '剪贴板没有链接';
                  paste.querySelector('.paste-banner-preview').textContent = '复制一个 http(s) 链接后再试';
                }
              }).catch(function(){
                // iOS Safari 拒绝读取时静默隐藏 banner,不打扰用户。
                paste.style.display = 'none';
              });
            });
          }
        })();
        </script>
        </body>
        </html>
        """
    }

    private func configPage(pluginInput: Bool) -> String {
        let brand = pluginInput ? "AngelLive" : "Angel Live"
        let title = pluginInput ? "填写来源" : "添加视频"
        return pageHTML(
            brand: brand,
            documentTitle: "\(brand) · \(title)",
            pageTitle: title,
            subtitle: pluginInput ? "输入订阅源地址、兑换码或 M3U 播放列表地址，在 Apple TV 上确认。" : "输入视频地址,提交后自动填入 Apple TV。",
            body: """
            <form class="card" onsubmit="return submitForm(this,'r1')">
              <div class="field">
                <label class="field-label">\(pluginInput ? "播放列表名称" : "收藏标题") <span class="optional">可选</span></label>
                <input class="input" type="text" name="title_value" placeholder="\(pluginInput ? "给播放列表起个名字" : "给视频起个名字")" autocomplete="off" autocapitalize="off" autocorrect="off">
              </div>
              <div class="field">
                <label class="field-label">\(pluginInput ? "来源地址或兑换码" : "视频地址")</label>
                <input class="input" type="text" name="url_value" placeholder="\(pluginInput ? "订阅地址、兑换码或 M3U 地址" : "https://... 或 .json 订阅")" autocomplete="off" autocapitalize="off" autocorrect="off" inputmode="url" spellcheck="false">
              </div>
              <button class="btn-primary" type="submit">
                <span class="btn-label">填入 Apple TV</span>
                <span class="btn-check">✓ 已同步</span>
              </button>
              <p class="result" id="r1"></p>
            </form>
            <p class="footer-hint">\(pluginInput ? "名称仅用于 M3U 播放列表。" : "支持视频链接、<code>.json</code> 订阅地址或兑换码")</p>
            """,
            showPasteBanner: true
        )
    }

    private func translationPage() -> String {
        pageHTML(
            documentTitle: "AngelLive · 翻译与字幕",
            pageTitle: "填写翻译配置",
            subtitle: "局域网内以明文传输，包括 API Key。请仅在可信网络中使用，也可以在 Apple TV 上单独输入密钥。",
            body: """
            <form class="card" method="post" action="/input" onsubmit="return submitForm(this,'r1')" autocomplete="off">
              <input type="hidden" name="field" value="translationAPI">
              <div class="field">
                <label class="field-label" for="baseURL">API 地址</label>
                <input class="input" id="baseURL" type="url" name="baseURL" placeholder="https://…/v1" inputmode="url" autocapitalize="off" autocorrect="off" spellcheck="false">
              </div>
              <div class="field">
                <label class="field-label" for="model">模型名称</label>
                <input class="input" id="model" type="text" name="model" placeholder="服务商提供的模型名称" autocapitalize="off" autocorrect="off" spellcheck="false">
              </div>
              <div class="field">
                <label class="field-label" for="apiKey">API Key</label>
                <input class="input" id="apiKey" type="password" name="apiKey" placeholder="留空不修改" autocomplete="off" autocapitalize="off" autocorrect="off" spellcheck="false">
              </div>
              <button class="btn-primary" type="submit">
                <span class="btn-label">填入 Apple TV</span>
                <span class="btn-check">✓ 已填入，请在电视上保存</span>
              </button>
              <p class="result" id="r1" role="status"></p>
            </form>
            <p class="footer-hint">至少填写一项，留空的项目保持不变。发送后，请在 Apple TV 上核对并选择“保存配置”。</p>
            """
        )
    }

    private func searchPage() -> String {
        pageHTML(
            documentTitle: "AngelLive · 搜索",
            pageTitle: "远程搜索",
            subtitle: "输入主播名、链接或分享口令,提交后会发送到 Apple TV 搜索框。",
            body: """
            <form class="card" onsubmit="return submitForm(this,'r1')">
              <input type="hidden" name="field" value="search">
              <div class="field">
                <label class="field-label">搜索内容</label>
                <input class="input" type="text" name="value" placeholder="主播名 / 链接 / 分享口令" autocomplete="off" autocapitalize="off" autocorrect="off" spellcheck="false">
              </div>
              <button class="btn-primary" type="submit">
                <span class="btn-label">发送到搜索框</span>
                <span class="btn-check">✓ 已同步</span>
              </button>
              <p class="result" id="r1"></p>
            </form>
            <p class="footer-hint">支持主播昵称、房间链接或第三方分享口令</p>
            """,
            showPasteBanner: true
        )
    }

    // MARK: - Cookie 输入页

    private func cookiePage(platformTitle: String, hint: String) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let platformLabel = platformTitle.isEmpty ? "Cookie" : "\(escaped(platformTitle)) Cookie"
        let escapedHint = escaped(hint)
        let hintBlock = escapedHint.isEmpty ? "" : """
        <div class="field-label" style="margin-top:6px;font-weight:500;color:var(--text-2);text-transform:none;letter-spacing:0;">
          提示:\(escapedHint)
        </div>
        """
        return pageHTML(
            documentTitle: "AngelLive · 输入 \(platformLabel)",
            pageTitle: "输入 \(platformLabel)",
            subtitle: "粘贴完整的 Cookie 字符串,Apple TV 会自动验证。",
            body: """
            <form class="card" onsubmit="return submitForm(this,'r1')">
              <input type="hidden" name="field" value="cookie">
              <div class="field">
                <label class="field-label">Cookie 字符串</label>
                <textarea class="textarea" name="value" rows="6" placeholder="在这里粘贴 Cookie..." autocomplete="off" autocapitalize="off" autocorrect="off" spellcheck="false"></textarea>
              </div>
              \(hintBlock)
              <button class="btn-primary" type="submit">
                <span class="btn-label">发送到 Apple TV</span>
                <span class="btn-check">✓ 已同步</span>
              </button>
              <p class="result" id="r1"></p>
            </form>
            <p class="footer-hint">Cookie 仅在本机局域网传输,Apple TV 收到后会立即验证</p>
            """,
            showPasteBanner: false
        )
    }

    // MARK: - URL Query 解析

    private func parseQueryParams(from requestLine: String) -> [String: String] {
        // requestLine: "GET /cookie?platform=xx&hint=yy HTTP/1.1"
        let parts = requestLine.components(separatedBy: " ")
        guard parts.count >= 2, let urlComponents = URLComponents(string: parts[1]) else {
            return [:]
        }
        var result: [String: String] = [:]
        for item in urlComponents.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
    }

    // MARK: - 获取本机局域网 IP（使用 Common.getWiFiIPAddress）
}

