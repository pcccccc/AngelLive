import Foundation
@preconcurrency import JavaScriptCore

extension JSRuntime {
    static func configureHostCrypto(in context: JSContext) {
        let md5Block: @convention(block) (String) -> String = { input in
            input.md5
        }
        let base64DecodeBlock: @convention(block) (String) -> String = { input in
            guard let decoded = input.removingPercentEncoding,
                  let data = Data(base64Encoded: decoded),
                  let str = String(data: data, encoding: .utf8)
            else {
                return ""
            }
            return str
        }
        context.setObject(md5Block, forKeyedSubscript: "__lp_crypto_md5" as NSString)
        context.setObject(base64DecodeBlock, forKeyedSubscript: "__lp_crypto_base64_decode" as NSString)
    }
}
