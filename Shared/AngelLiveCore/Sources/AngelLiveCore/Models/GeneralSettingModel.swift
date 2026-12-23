//
//  GeneralSettingModel.swift
//  AngelLiveCore
//
//  Created by pangchong on 2024/9/21.
//

import Foundation
import SwiftUI
import Observation

public enum AngelLiveFavoriteStyle: Int, CaseIterable, CustomStringConvertible {

    public var description: String {
        switch self {
        case .normal:
            return "普通视图"
        case .section:
            return "按平台分组"
        case .liveState:
            return "按直播状态分组"
        }
    }

    case normal = 0
    case section = 1
    case liveState = 2
}

public enum RoomEntryAnimation: String, CaseIterable, Sendable {
    case zoom
    case push
}

public enum TVStartupTab: String, CaseIterable, Sendable {
    case recommended
    case favorites
    case platforms
    case lastVisited

    public var displayTitle: String {
        switch self {
        case .recommended: "推荐"
        case .favorites: "收藏"
        case .platforms: "平台"
        case .lastVisited: "上次所在页"
        }
    }
}

public enum RefreshStrategy: String, CaseIterable, Identifiable, Sendable {
    case balanced
    case automatic
    case manualOnly

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .balanced: "平衡"
        case .automatic: "自动"
        case .manualOnly: "仅手动（省流）"
        }
    }

    public var descriptionText: String {
        switch self {
        case .balanced:
            "冷启动按优先级刷新，5 分钟内返回不重复请求，超时后轻提示按需刷新"
        case .automatic:
            "冷启动及离开超过 5 分钟返回时自动静默刷新过期房间"
        case .manualOnly:
            "除本地缓存为空外不自动刷新，退出播放页也不自动刷新"
        }
    }

    /// 是否允许冷启动首次自动刷新
    public var allowsColdStartAutoRefresh: Bool {
        switch self {
        case .balanced, .automatic: true
        case .manualOnly: false
        }
    }

    /// 超过 5 分钟返回收藏页或回前台时是否自动发起过期刷新
    public var allowsAutomaticReentryRefresh: Bool {
        switch self {
        case .automatic: true
        case .balanced, .manualOnly: false
        }
    }

    /// 退出播放页时是否自动发起单房轻量刷新
    public var allowsPlaybackExitRoomRefresh: Bool {
        switch self {
        case .balanced, .automatic: true
        case .manualOnly: false
        }
    }

    /// 陈旧态（≥ 5 分钟）是否点亮原生微点提示
    public var showsStaleRefreshCue: Bool {
        switch self {
        case .balanced: true
        case .automatic, .manualOnly: false
        }
    }
}

@Observable
public final class GeneralSettingModel {

    public static let globalGeneralDisableMaterialBackground = "SimpleLive.Setting.globalGeneralDisableMaterialBackground"
    public static let globalGeneralSettingFavoriteStyle = "SimpleLive.Setting.favorite.style"
    public static let globalEnablePlayerGesture = "SimpleLive.Setting.enablePlayerGesture"
    public static let roomEntryAnimationKey = "SimpleLive.Setting.roomEntryAnimation"
    public static let globalDeveloperMode = "SimpleLive.Setting.developerMode"
    public static let globalVodAutoplay = "SimpleLive.Setting.vodAutoplay"
    public static let tvStartupTabKey = "SimpleLive.Setting.tvStartupTab"
    public static let tvLastVisitedTabKey = "SimpleLive.Setting.tvLastVisitedTab"
    public static let refreshStrategyKey = "SimpleLive.Setting.refreshStrategy"

    private static let sharedChanges = ObservationRegistrar()
    private let changes: ObservationRegistrar
    private let defaults: UserDefaults

    public convenience init() {
        self.init(defaults: .shared, changes: Self.sharedChanges)
    }

    /// 同一偏好域的实例共用一个 registrar，以便按属性通知观察者。
    public init(defaults: UserDefaults, changes: ObservationRegistrar) {
        self.defaults = defaults
        self.changes = changes
    }

    @ObservationIgnored
    public var tvStartupTab: TVStartupTab {
        get {
            changes.access(self, keyPath: \.tvStartupTab)
            let value = defaults.string(forKey: Self.tvStartupTabKey)
            return value.flatMap(TVStartupTab.init(rawValue:)) ?? .recommended
        }
        set {
            changes.withMutation(of: self, keyPath: \.tvStartupTab) {
                defaults.set(newValue.rawValue, forKey: Self.tvStartupTabKey)
            }
        }
    }

    /// 记录实际访问的根页面，包括不在启动选项中的搜索与设置。
    @ObservationIgnored
    public var tvLastVisitedTabRawValue: String? {
        get {
            changes.access(self, keyPath: \.tvLastVisitedTabRawValue)
            return defaults.string(forKey: Self.tvLastVisitedTabKey)
        }
        set {
            changes.withMutation(of: self, keyPath: \.tvLastVisitedTabRawValue) {
                defaults.set(newValue, forKey: Self.tvLastVisitedTabKey)
            }
        }
    }

    @ObservationIgnored
    public var vodAutoplayEnabled: Bool {
        get {
            changes.access(self, keyPath: \.vodAutoplayEnabled)
            return defaults.object(forKey: Self.globalVodAutoplay) as? Bool ?? true
        }
        set {
            changes.withMutation(of: self, keyPath: \.vodAutoplayEnabled) {
                defaults.set(newValue, forKey: Self.globalVodAutoplay)
            }
        }
    }

    @ObservationIgnored
    public var roomEntryAnimation: RoomEntryAnimation {
        get {
            changes.access(self, keyPath: \.roomEntryAnimation)
            let value = defaults.string(forKey: Self.roomEntryAnimationKey)
            return value.flatMap(RoomEntryAnimation.init(rawValue:)) ?? .zoom
        }
        set {
            changes.withMutation(of: self, keyPath: \.roomEntryAnimation) {
                defaults.set(newValue.rawValue, forKey: Self.roomEntryAnimationKey)
            }
        }
    }

    @ObservationIgnored
    public var generalDisableMaterialBackground: Bool {
        get {
            changes.access(self, keyPath: \.generalDisableMaterialBackground)
            return defaults.object(forKey: Self.globalGeneralDisableMaterialBackground) as? Bool ?? false
        }
        set {
            changes.withMutation(of: self, keyPath: \.generalDisableMaterialBackground) {
                defaults.set(newValue, forKey: Self.globalGeneralDisableMaterialBackground)
            }
        }
    }

    @ObservationIgnored
    public var globalGeneralSettingFavoriteStyle: Int {
        get {
            changes.access(self, keyPath: \.globalGeneralSettingFavoriteStyle)
            return defaults.object(forKey: Self.globalGeneralSettingFavoriteStyle) as? Int ?? 0
        }
        set {
            changes.withMutation(of: self, keyPath: \.globalGeneralSettingFavoriteStyle) {
                defaults.set(newValue, forKey: Self.globalGeneralSettingFavoriteStyle)
            }
        }
    }

    @ObservationIgnored
    public var enablePlayerGesture: Bool {
        get {
            changes.access(self, keyPath: \.enablePlayerGesture)
            return defaults.object(forKey: Self.globalEnablePlayerGesture) as? Bool ?? true
        }
        set {
            changes.withMutation(of: self, keyPath: \.enablePlayerGesture) {
                defaults.set(newValue, forKey: Self.globalEnablePlayerGesture)
            }
        }
    }

    @ObservationIgnored
    public var developerModeEnabled: Bool {
        get {
            changes.access(self, keyPath: \.developerModeEnabled)
            return defaults.object(forKey: Self.globalDeveloperMode) as? Bool ?? false
        }
        set {
            changes.withMutation(of: self, keyPath: \.developerModeEnabled) {
                defaults.set(newValue, forKey: Self.globalDeveloperMode)
            }
        }
    }

    @ObservationIgnored
    public var refreshStrategy: RefreshStrategy {
        get {
            changes.access(self, keyPath: \.refreshStrategy)
            let value = defaults.string(forKey: Self.refreshStrategyKey)
            return value.flatMap(RefreshStrategy.init(rawValue:)) ?? .balanced
        }
        set {
            changes.withMutation(of: self, keyPath: \.refreshStrategy) {
                defaults.set(newValue.rawValue, forKey: Self.refreshStrategyKey)
            }
        }
    }
}
