import Foundation
@preconcurrency import JavaScriptCore

extension JSRuntime {
    static func configureHostBootstrap(
        in context: JSContext,
        mediaTransformVersionProvider: @escaping @Sendable () -> Int,
        dualStreamProvider: @escaping @Sendable () -> Bool,
        imageLoadingVersionProvider: @escaping @Sendable () -> Int
    ) {
        let mediaTransformVersion: @convention(block) () -> Int = { mediaTransformVersionProvider() }
        context.setObject(mediaTransformVersion, forKeyedSubscript: "__lp_media_transform_version" as NSString)
        let dualStream: @convention(block) () -> Bool = { dualStreamProvider() }
        context.setObject(dualStream, forKeyedSubscript: "__lp_dual_stream" as NSString)
        let imageLoadingVersion: @convention(block) () -> Int = { imageLoadingVersionProvider() }
        context.setObject(imageLoadingVersion, forKeyedSubscript: "__lp_image_loading_version" as NSString)
        // 给插件提供一个稳定的 Host API 表层（底层由 __lp_* 提供）。
        let script = """
        (function () {
          // 提供最小浏览器环境 shim，供依赖 window/document/navigator 的第三方脚本使用
          if (typeof globalThis.document === "undefined") globalThis.document = {};
          if (typeof globalThis.window === "undefined") globalThis.window = {};
          if (typeof globalThis.navigator === "undefined") globalThis.navigator = {};
          if (!globalThis.navigator.userAgent) {
            globalThis.navigator.userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36";
          }

          // JavaScriptCore 默认没有浏览器环境里的 btoa/atob，弹幕插件会用它处理二进制帧。
          var __lpBase64Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
          if (typeof globalThis.btoa !== "function") {
            globalThis.btoa = function (input) {
              var source = String(input || "");
              var output = "";
              for (var i = 0; i < source.length; i += 3) {
                var byte1 = source.charCodeAt(i);
                var byte2 = i + 1 < source.length ? source.charCodeAt(i + 1) : NaN;
                var byte3 = i + 2 < source.length ? source.charCodeAt(i + 2) : NaN;

                if (byte1 > 0xff || (!isNaN(byte2) && byte2 > 0xff) || (!isNaN(byte3) && byte3 > 0xff)) {
                  throw new Error("InvalidCharacterError");
                }

                var chunk = (byte1 << 16) | ((isNaN(byte2) ? 0 : byte2) << 8) | (isNaN(byte3) ? 0 : byte3);
                output += __lpBase64Alphabet.charAt((chunk >> 18) & 63);
                output += __lpBase64Alphabet.charAt((chunk >> 12) & 63);
                output += isNaN(byte2) ? "=" : __lpBase64Alphabet.charAt((chunk >> 6) & 63);
                output += isNaN(byte3) ? "=" : __lpBase64Alphabet.charAt(chunk & 63);
              }
              return output;
            };
          }
          if (typeof globalThis.atob !== "function") {
            globalThis.atob = function (input) {
              var source = String(input || "").replace(/[\\t\\n\\f\\r ]+/g, "");
              if (source.length % 4 === 1) {
                throw new Error("InvalidCharacterError");
              }
              var output = "";
              for (var i = 0; i < source.length; i += 4) {
                var enc1 = source.charAt(i);
                var enc2 = source.charAt(i + 1);
                var enc3 = source.charAt(i + 2);
                var enc4 = source.charAt(i + 3);
                var idx1 = __lpBase64Alphabet.indexOf(enc1);
                var idx2 = __lpBase64Alphabet.indexOf(enc2);
                var idx3 = enc3 === "=" ? 0 : __lpBase64Alphabet.indexOf(enc3);
                var idx4 = enc4 === "=" ? 0 : __lpBase64Alphabet.indexOf(enc4);

                if (idx1 < 0 || idx2 < 0 || (enc3 !== "=" && idx3 < 0) || (enc4 !== "=" && idx4 < 0)) {
                  throw new Error("InvalidCharacterError");
                }

                var chunk = (idx1 << 18) | (idx2 << 12) | (idx3 << 6) | idx4;
                output += String.fromCharCode((chunk >> 16) & 0xff);
                if (enc3 !== "=") output += String.fromCharCode((chunk >> 8) & 0xff);
                if (enc4 !== "=") output += String.fromCharCode(chunk & 0xff);
              }
              return output;
            };
          }

          globalThis.Host = globalThis.Host || {};
          Host.makeError = function (code, message, context) {
            var normalizedContext = {};
            if (context && typeof context === "object" && !Array.isArray(context)) {
              Object.keys(context).forEach(function (key) {
                var value = context[key];
                if (value === undefined || value === null) return;
                normalizedContext[String(key)] = String(value);
              });
            }
            var payload = {
              code: String(code || "UNKNOWN"),
              message: String(message || ""),
              context: normalizedContext
            };
            return new Error("LP_PLUGIN_ERROR:" + JSON.stringify(payload));
          };
          Host.raise = function (code, message, context) {
            throw Host.makeError(code, message, context);
          };

          Host.capabilities = Host.capabilities || {};
          // Capture the native getter so plugin code cannot replace its global name.
          var mediaTransformVersion = globalThis.__lp_media_transform_version;
          delete globalThis.__lp_media_transform_version;
          Object.defineProperty(Host.capabilities, "mediaTransform", {
            enumerable: true,
            configurable: false,
            get: function () { return mediaTransformVersion(); }
          });
          var dualStream = globalThis.__lp_dual_stream;
          delete globalThis.__lp_dual_stream;
          Object.defineProperty(Host.capabilities, "dualStream", {
            enumerable: true,
            configurable: false,
            get: function () { return dualStream(); }
          });
          var imageLoadingVersion = globalThis.__lp_image_loading_version;
          delete globalThis.__lp_image_loading_version;
          Object.defineProperty(Host.capabilities, "imageLoading", {
            enumerable: true,
            configurable: false,
            get: function () { return imageLoadingVersion(); }
          });
          Host.capabilities.loginTransaction = true;
          Host.capabilities.credentialRefresh = true;
          Host.capabilities.loginChallengeProtocol = \(PlatformLoginChallengeProtocol.currentVersion);
          Host.capabilities.loginChallengePush = true;
          Host.capabilities.loginChallengeBootstrap = \(LoginChallengeWebViewBootstrapRunner.isSupported);
          Host.capabilities.credentialExposure = true;
          Host.capabilities.webSocketPlatformCookie = true;

          Host.http = Host.http || {};
          Host.http.request = function (options) {
            return new Promise(function (resolve, reject) {
              __lp_host_http_request(
                JSON.stringify(options || {}),
                function (resultJSON) {
                  resolve(JSON.parse(resultJSON));
                },
                function (err) {
                  var message = String(err || "host http request failed");
                  if (message.indexOf("LP_PLUGIN_ERROR:") !== -1) {
                    reject(new Error(message));
                  } else {
                    reject(Host.makeError("NETWORK", message, {}));
                  }
                }
              );
            });
          };

          Host.crypto = Host.crypto || {};
          Host.crypto.md5 = function (input) {
            return __lp_crypto_md5(String(input));
          };
          Host.crypto.base64Decode = function (input) {
            return __lp_crypto_base64_decode(String(input));
          };

          Host.session = Host.session || {};
          Host.session.getCookieHeader = function (platformId) {
            return __lp_host_session_get_cookie_header(String(platformId || ""));
          };
          Host.session.getTransactionCookieHeader = function () {
            return Promise.reject(Host.makeError(
              "UNSUPPORTED",
              "Login transaction cookie values are host-managed and unavailable to plugins",
              {}
            ));
          };
          Host.session.seedTransactionCookies = function (transactionId, cookies, scope) {
            return new Promise(function (resolve, reject) {
              __lp_host_session_seed_transaction_cookies(
                String(transactionId || ""),
                JSON.stringify(cookies || {}),
                JSON.stringify(scope || {}),
                function () { resolve({ ok: true }); },
                function (err) { reject(Host.makeError("INVALID_RESPONSE", String(err || "login transaction unavailable"), {})); }
              );
            });
          };

          Host.runtime = Host.runtime || {};
          Host.runtime.loadBuiltinScript = function (name) {
            return !!__lp_host_load_builtin_script(String(name || ""));
          };

          Host.nativeStream = Host.nativeStream || {};
          Host.nativeStream.resolve = function (options) {
            var request = options && typeof options === "object" ? options : {};
            return new Promise(function (resolve, reject) {
              __lp_host_native_stream_resolve(
                JSON.stringify(request),
                function (resultJSON) {
                  try {
                    resolve(JSON.parse(resultJSON || "{}"));
                  } catch (err) {
                    reject(Host.makeError("PARSE", String(err || "native stream parse failed"), {}));
                  }
                },
                function (err) {
                  reject(Host.makeError("UPSTREAM", String(err || "native stream request failed"), {
                    provider: request.provider || request.providerId || request.platformId || ""
                  }));
                }
              );
            });
          };

          Host.stream = Host.stream || {};
          Host.stream.resolve = Host.nativeStream.resolve;
          Host.stream.getInfo = Host.nativeStream.resolve;

          // 通用 WebSocket 桥:平台特定协议(TARS / 心跳 / 鉴权)全部在 plugin JS 里实现,
          // 宿主只搬字节,对协议零知识。
          Host.ws = Host.ws || {};
          Host.ws.open = function (options) {
            return new Promise(function (resolve, reject) {
              var pending = [];
              var handler = null;
              var bridgeHandler = function (eventJSON) {
                var event;
                try { event = JSON.parse(eventJSON); }
                catch (e) { event = { type: "error", message: String(e) }; }
                if (handler) {
                  try { handler(event); }
                  catch (err) { /* 用户回调异常不影响传输层 */ }
                } else {
                  pending.push(event);
                }
              };

              var sessionId;
              try {
                sessionId = String(__lp_host_ws_open(JSON.stringify(options || {}), bridgeHandler) || "");
              } catch (err) {
                reject(Host.makeError("WS_OPEN", String(err && err.message ? err.message : err), {}));
                return;
              }
              if (!sessionId) {
                reject(Host.makeError("WS_OPEN", "ws open failed: invalid options", {}));
                return;
              }

              var session = {
                sessionId: sessionId,
                onMessage: function (cb) {
                  handler = (typeof cb === "function") ? cb : null;
                  if (handler) {
                    while (pending.length) {
                      var ev = pending.shift();
                      try { handler(ev); } catch (e) { /* swallow */ }
                    }
                  }
                },
                send: function (frame) {
                  return new Promise(function (res, rej) {
                    __lp_host_ws_send(sessionId, JSON.stringify(frame || {}),
                      function () { res(); },
                      function (err) { rej(Host.makeError("WS_SEND", String(err || "ws send failed"), { sessionId: sessionId })); }
                    );
                  });
                },
                close: function (opts) {
                  return new Promise(function (res, rej) {
                    __lp_host_ws_close(sessionId, JSON.stringify(opts || {}),
                      function () { handler = null; pending.length = 0; res(); },
                      function (err) { rej(Host.makeError("WS_CLOSE", String(err || "ws close failed"), { sessionId: sessionId })); }
                    );
                  });
                }
              };
              resolve(session);
            });
          };

        })();
        """
        context.evaluateScript(script)
    }

    static func configureHostRuntime(in context: JSContext) {
        let loadBuiltinScript: @convention(block) (String) -> Bool = { scriptName in
            let raw = scriptName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return false }

            let fileName = (raw as NSString).deletingPathExtension
            let ext = (raw as NSString).pathExtension.isEmpty ? "js" : (raw as NSString).pathExtension
            guard let url = Bundle.main.url(forResource: fileName, withExtension: ext) else {
                return false
            }
            guard let script = try? String(contentsOf: url, encoding: .utf8) else {
                return false
            }

            context.evaluateScript(script, withSourceURL: url)
            return context.exception == nil
        }
        context.setObject(loadBuiltinScript, forKeyedSubscript: "__lp_host_load_builtin_script" as NSString)
    }
}
