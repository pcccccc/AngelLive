import Foundation

enum LoginChallengeConsoleOperation: Sendable {
    case create
    case poll
    case submitVerification
    case resendVerification
    case push
    case cancel
}

enum SensitivePluginConsolePolicy: Sendable {
    case omitted
    case loginChallenge(LoginChallengeConsoleOperation)
}

extension LiveParsePluginManager {
    static func consoleEntryKind(function: String) -> PluginConsoleEntryKind {
        switch function {
        case "onDanmakuFrame", "onDanmakuTick":
            return .highFrequency
        default:
            return .invocation
        }
    }

    static func highFrequencyRequestSummary(
        function: String,
        payload: [String: Any]
    ) -> String {
        var summary: [String: Any] = [
            "function": function,
            "hasConnectionId": nonemptyString(payload["connectionId"])
        ]
        switch function {
        case "onDanmakuFrame":
            summary["frameType"] = allowedString(
                payload["frameType"],
                values: ["text", "binary", "http_response"]
            ) ?? "unknown"
            if let text = payload["text"] as? String {
                summary["textByteCount"] = text.utf8.count
            }
            if let encoded = payload["bytesBase64"] as? String {
                summary["binaryByteCount"] = decodedBase64ByteCount(encoded)
            }
            addBoundedInteger(payload["statusCode"], key: "statusCode", to: &summary)
            if let headers = payload["responseHeaders"] as? [String: Any] {
                summary["responseHeaderCount"] = headers.count
            } else if let headers = payload["responseHeaders"] as? [String: String] {
                summary["responseHeaderCount"] = headers.count
            }
        case "onDanmakuTick":
            summary["reason"] = allowedString(
                payload["reason"],
                values: ["heartbeat", "polling"]
            ) ?? "unknown"
        default:
            break
        }
        return consoleJSONString(summary)
    }

    static func highFrequencyResponseSummary(function: String, value: Any) -> String {
        var summary: [String: Any] = ["function": function]
        guard let response = value as? [String: Any] else {
            summary["responseType"] = String(describing: type(of: value))
            return consoleJSONString(summary)
        }
        if let ok = response["ok"] as? Bool {
            summary["ok"] = ok
        }
        summary["messageCount"] = (response["messages"] as? [Any])?.count ?? 0
        summary["writeCount"] = (response["writes"] as? [Any])?.count ?? 0
        summary["hasTimer"] = response["timer"] != nil && !(response["timer"] is NSNull)
        summary["hasPoll"] = response["poll"] != nil && !(response["poll"] is NSNull)
        return consoleJSONString(summary)
    }

    private static func decodedBase64ByteCount(_ encoded: String) -> Int {
        let characterCount = encoded.utf8.reduce(into: 0) { count, byte in
            if byte != 0x0A, byte != 0x0D, byte != 0x20, byte != 0x09 {
                count += 1
            }
        }
        guard characterCount > 0 else { return 0 }
        let padding = encoded.reversed().prefix(2).prefix { $0 == "=" }.count
        return max(0, characterCount / 4 * 3 - padding)
    }

    static func sensitiveRequestSummary(
        policy: SensitivePluginConsolePolicy,
        payload: [String: Any]
    ) -> String {
        guard case .loginChallenge(let operation) = policy else {
            return "<sensitive request omitted>"
        }

        var summary: [String: Any] = ["privacy": "sensitive fields redacted"]
        switch operation {
        case .create:
            summary["transactionId"] = "<redacted>"
            summary["platform"] = allowedString(
                payload["platform"],
                values: ["ios", "macos", "tvos"]
            ) ?? "unknown"
            if let bootstrap = payload["bootstrap"] as? [String: Any] {
                var bootstrapSummary: [String: Any] = [
                    "state": allowedString(
                        bootstrap["state"],
                        values: ["ok", "timeout", "failed", "skipped"]
                    ) ?? "unknown"
                ]
                bootstrapSummary["cookieNameCount"] = min(
                    (bootstrap["cookieNames"] as? [Any])?.count ?? 0,
                    64
                )
                addBoundedInteger(bootstrap["navigations"], key: "navigations", to: &bootstrapSummary)
                addBoundedInteger(bootstrap["elapsedMs"], key: "elapsedMs", to: &bootstrapSummary)
                summary["bootstrap"] = bootstrapSummary
            }
        case .poll:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
        case .submitVerification:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
            summary["verificationId"] = "<redacted>"
            summary["code"] = "<redacted>"
        case .resendVerification:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
            summary["verificationId"] = "<redacted>"
        case .push:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
            summary["event"] = allowedString(
                payload["event"],
                values: ["message", "tick"]
            ) ?? "unknown"
            summary["hasFrame"] = payload["frame"] != nil
        case .cancel:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
        }
        return consoleJSONString(summary)
    }

    static func sensitiveResponseSummary(
        policy: SensitivePluginConsolePolicy,
        value: Any
    ) -> String {
        guard case .loginChallenge(let operation) = policy,
              let response = value as? [String: Any] else {
            return "<sensitive response omitted>"
        }

        var summary: [String: Any] = ["privacy": "sensitive fields redacted"]
        switch operation {
        case .create:
            summary["kind"] = allowedString(response["kind"], values: ["qrcode"]) ?? "unknown"
            addBoundedInteger(response["pollIntervalMs"], key: "pollIntervalMs", to: &summary)
            summary["hasExpiration"] = numericValue(response["expiresAt"]) != nil
            summary["hasHint"] = nonemptyString(response["hint"])
            summary["challengeId"] = "<redacted>"
            summary["qrContent"] = "<redacted>"
            summary["hasQRImage"] = nonemptyString(response["qrImage"])
            summary["hasPush"] = response["push"] != nil
        case .poll:
            summary["state"] = allowedString(
                response["state"],
                values: ["waiting", "scanned", "verification_required", "confirmed", "expired", "failed"]
            ) ?? "unknown"
            addBoundedInteger(response["rawStatus"], key: "rawStatus", to: &summary)
            if let ready = response["credentialReady"] as? Bool {
                summary["credentialReady"] = ready
            }
            summary["hasMessage"] = nonemptyString(response["message"])
            if let verification = response["verification"] as? [String: Any] {
                summary["verification"] = verificationConsoleSummary(verification)
            }
        case .submitVerification:
            summary["state"] = allowedString(
                response["state"],
                values: ["accepted", "rejected"]
            ) ?? "unknown"
            summary["hasMessage"] = nonemptyString(response["message"])
            if let verification = response["verification"] as? [String: Any] {
                summary["verification"] = verificationConsoleSummary(verification)
            }
        case .resendVerification:
            summary["verification"] = verificationConsoleSummary(response)
        case .push:
            if let pollNow = response["pollNow"] as? Bool {
                summary["pollNow"] = pollNow
            }
            if let close = response["close"] as? Bool {
                summary["close"] = close
            }
            summary["sendFrameCount"] = (response["send"] as? [Any])?.count ?? 0
        case .cancel:
            if let ok = response["ok"] as? Bool {
                summary["ok"] = ok
            }
        }
        return consoleJSONString(summary)
    }

    static func sensitiveErrorSummary(
        policy: SensitivePluginConsolePolicy,
        error: Error
    ) -> String {
        guard case .loginChallenge = policy else {
            return "Sensitive plugin call failed"
        }
        if case .standardized(let standard)? = error as? LiveParsePluginError {
            return "Login challenge failed [\(standard.code.rawValue)]"
        }
        if error is CancellationError {
            return "Login challenge cancelled"
        }
        return "Login challenge failed [details omitted]"
    }

    private static func verificationConsoleSummary(_ value: [String: Any]) -> [String: Any] {
        var summary: [String: Any] = [
            "kind": allowedString(value["kind"], values: ["sms_code"]) ?? "unknown",
            "verificationId": "<redacted>",
            "hasPrompt": nonemptyString(value["prompt"]),
            "hasDestination": nonemptyString(value["maskedDestination"])
        ]
        addBoundedInteger(value["codeLength"], key: "codeLength", to: &summary)
        addBoundedInteger(value["resendAfterMs"], key: "resendAfterMs", to: &summary)
        if let canResend = value["canResend"] as? Bool {
            summary["canResend"] = canResend
        }
        return summary
    }

    private static func allowedString(_ value: Any?, values: Set<String>) -> String? {
        guard let value = value as? String else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return values.contains(normalized) ? normalized : nil
    }

    private static func nonemptyString(_ value: Any?) -> Bool {
        guard let value = value as? String else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func numericValue(_ value: Any?) -> Int? {
        guard !(value is Bool), let number = value as? NSNumber else { return nil }
        let candidate = number.int64Value
        guard candidate >= -1_000_000_000_000, candidate <= 1_000_000_000_000 else { return nil }
        return Int(candidate)
    }

    private static func addBoundedInteger(
        _ value: Any?,
        key: String,
        to summary: inout [String: Any]
    ) {
        if let value = numericValue(value) {
            summary[key] = value
        }
    }

    private static func consoleJSONString(_ value: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "<safe summary unavailable>"
        }
        return string
    }

    static func containsLoginTransactionIdentifier(_ value: Any) -> Bool {
        if let dictionary = value as? [String: Any] {
            for (key, nested) in dictionary {
                if key.lowercased() == "transactionid" { return true }
                if containsLoginTransactionIdentifier(nested) { return true }
            }
        } else if let array = value as? [Any] {
            return array.contains(where: containsLoginTransactionIdentifier)
        }
        return false
    }

    static func containsSensitiveConsoleValue(_ value: Any, key: String? = nil) -> Bool {
        if let key, isSensitiveConsoleKey(key) { return true }
        if let dictionary = value as? [String: Any] {
            return dictionary.contains { item in
                containsSensitiveConsoleValue(item.value, key: item.key)
            }
        }
        if let array = value as? [Any] {
            return array.contains { containsSensitiveConsoleValue($0) }
        }
        return false
    }

    static func isSensitivePluginFunction(_ function: String) -> Bool {
        switch function.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "setcredential", "clearcredential", "validatecredential", "getcredentialstatus", "refreshcredential",
             "startdevicelogin", "polldevicelogin", "canceldevicelogin", "refreshdevicecredential", "resetdeviceauth",
             // Playback retrieval can obtain keys before the host decodes the
             // response. Suppress plugin/HTTP logs for the entire invocation.
             "getplayback", "getplayargs", "refreshplayback":
            return true
        default:
            return false
        }
    }

    static func redactedLoginTransactionConsoleValue(_ value: Any, key: String? = nil) -> Any {
        if let key {
            let lowered = key.lowercased()
            if lowered == "mediatransform" || isSensitiveConsoleKey(lowered) {
                return "<redacted>"
            }
            if lowered == "url", let string = value as? String {
                guard var components = URLComponents(string: string) else { return "<redacted>" }
                components.query = nil
                components.fragment = nil
                return components.string ?? "<redacted>"
            }
        }

        if let dictionary = value as? [String: Any] {
            return dictionary.reduce(into: [String: Any]()) { result, item in
                result[item.key] = redactedLoginTransactionConsoleValue(item.value, key: item.key)
            }
        }
        if let array = value as? [Any] {
            return array.map { redactedLoginTransactionConsoleValue($0) }
        }
        if let text = value as? String {
            return redactedMediaTransformConsoleText(text)
        }
        return value
    }

    /// Diagnostic string results may themselves contain the playback wire JSON.
    static func redactedMediaTransformConsoleText(_ text: String) -> String {
        guard text.range(of: "mediaTransform", options: .caseInsensitive) != nil else { return text }
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              object is [String: Any] || object is [Any],
              let redacted = try? JSONSerialization.data(
                withJSONObject: redactedLoginTransactionConsoleValue(object),
                options: [.fragmentsAllowed]
              ), let output = String(data: redacted, encoding: .utf8) else {
            return "<redacted media transform payload>"
        }
        return output
    }

    private static func isSensitiveConsoleKey(_ key: String) -> Bool {
        let lowered = key.lowercased()
        let redactedKeys: Set<String> = [
            "transactionid", "challengeid", "qrcontent", "qrimage", "credential", "cookie", "set-cookie",
            "loginid", "usercode", "verificationuri", "device_code", "devicecode",
            "setcookies", "authorization", "location", "headers", "requestheaders",
            "responseheaders", "body", "bodytext", "bodybase64", "requestbody", "responsebody",
            "decryption", "decryption_key", "audiourl", "audioheaders"
        ]
        return redactedKeys.contains(lowered)
            || lowered.contains("token")
            || lowered.contains("cookie")
    }
}
