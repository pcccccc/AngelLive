/// 首页与收藏为独立栏目的宿主共用。启动偏好只决定首次选择。
public enum HomeStartupTabPolicy: Sendable {
    case recommendations
    case favorites

    public init(prefersRecommendations: Bool = true) {
        self = prefersRecommendations ? .recommendations : .favorites
    }

    /// 可在创建根状态时读取插件快照的宿主直接使用此选择。
    /// 从环境获取快照的宿主在 TabView 绑定中处理无插件的情况。
    public func initialTab(hasAvailablePlugins: Bool) -> Self {
        hasAvailablePlugins ? self : .favorites
    }

    public enum Availability: Sendable {
        case unconfirmed
        case available
        case unavailable

        public func showsHomeTab(hasAvailablePlugins: Bool, keepsUnavailableHome: Bool = false) -> Bool {
            hasAvailablePlugins && (keepsUnavailableHome || self != .unavailable)
        }

        public func shouldFallBackToFavorites(isHomeSelected: Bool) -> Bool {
            isHomeSelected && self == .unavailable
        }
    }
}
