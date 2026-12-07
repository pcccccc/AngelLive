import Foundation

/// Projects scoped cookies into the host's persisted flat credential format.
public enum PlatformCookieSanitizer {
    public static func activeCookies(
        from cookies: [HTTPCookie], allowedDomains: [String] = [], now: Date = Date()
    ) -> [HTTPCookie] {
        cookies.filter {
            !$0.name.isEmpty
                && ($0.expiresDate.map { $0 > now } ?? true)
                && (allowedDomains.isEmpty || ManifestLoginFlow.matchesWebDomain($0.domain, allowedDomains: allowedDomains))
        }
    }

    public static func deduplicatedCookies(
        from cookies: [HTTPCookie], allowedDomains: [String] = [], now: Date = Date()
    ) -> [HTTPCookie] {
        let groups = Dictionary(grouping: activeCookies(from: cookies, allowedDomains: allowedDomains, now: now), by: \.name)
        return groups.keys.sorted().compactMap { name in
            groups[name].flatMap { preferred(in: $0, cookie: { $0 }) }
        }
    }

    public static func containsAuthenticatedCookie(
        in cookies: [HTTPCookie], loginFlow: ManifestLoginFlow, now: Date = Date()
    ) -> Bool {
        deduplicatedCookies(from: cookies, allowedDomains: loginFlow.cookieDomains, now: now)
            .contains { !$0.value.isEmpty && loginFlow.authSignalCookies.contains($0.name) }
    }

    public static func makeCookieString(
        from cookies: [HTTPCookie], allowedDomains: [String] = [], now: Date = Date()
    ) -> String {
        deduplicatedCookies(from: cookies, allowedDomains: allowedDomains, now: now)
            .map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    public static func makeCookieSignature(
        from cookies: [HTTPCookie], allowedDomains: [String] = [], now: Date = Date()
    ) -> String {
        deduplicatedCookies(from: cookies, allowedDomains: allowedDomains, now: now)
            .map { "\($0.name)=\($0.value)" }.joined(separator: ";")
    }

    public static func extractUID(
        from cookies: [HTTPCookie], loginFlow: ManifestLoginFlow, now: Date = Date()
    ) -> String? {
        let values = Dictionary(uniqueKeysWithValues:
            deduplicatedCookies(from: cookies, allowedDomains: loginFlow.cookieDomains, now: now)
                .filter { !$0.value.isEmpty }.map { ($0.name, $0.value) }
        )
        return loginFlow.uidCookieNames?.lazy.compactMap { values[$0] }.first
    }

    static func preferred<T>(in candidates: [T], cookie: (T) -> HTTPCookie) -> T? {
        // Compare expiration only among persistent cookies. Select one winner in
        // each group before comparing them to keep the result stable in any order.
        let session = candidates.filter { cookie($0).expiresDate == nil }
            .min { prefers(cookie($0), cookie($1)) }
        let persistent = candidates.filter { cookie($0).expiresDate != nil }
            .min { prefers(cookie($0), cookie($1)) }
        if let session, let persistent {
            return prefers(cookie(session), cookie(persistent)) ? session : persistent
        }
        return session ?? persistent
    }

    private static func prefers(_ lhs: HTTPCookie, _ rhs: HTTPCookie) -> Bool {
        if lhs.value.isEmpty != rhs.value.isEmpty { return !lhs.value.isEmpty }
        let lhsPath = normalizedPath(lhs.path), rhsPath = normalizedPath(rhs.path)
        if lhsPath.count != rhsPath.count { return lhsPath.count < rhsPath.count }
        let lhsDomain = normalizedDomain(lhs.domain), rhsDomain = normalizedDomain(rhs.domain)
        let lhsDepth = lhsDomain.split(separator: ".").count, rhsDepth = rhsDomain.split(separator: ".").count
        if lhsDepth != rhsDepth { return lhsDepth < rhsDepth }
        if lhs.domain.hasPrefix(".") != rhs.domain.hasPrefix(".") { return lhs.domain.hasPrefix(".") }
        if let lhsExpiry = lhs.expiresDate, let rhsExpiry = rhs.expiresDate, lhsExpiry != rhsExpiry {
            return lhsExpiry > rhsExpiry
        }
        return (lhsDomain, lhsPath, lhs.value) < (rhsDomain, rhsPath, rhs.value)
    }

    static func normalizedDomain(_ domain: String) -> String {
        domain.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.newlines)).lowercased()
    }

    static func normalizedPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
    }
}
