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
                defaults.set(newValue.rawValue, forKey: Self.tvStartupTabKey, synchronize: true)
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
                defaults.set(newValue, forKey: Self.tvLastVisitedTabKey, synchronize: true)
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
                defaults.set(newValue, forKey: Self.globalVodAutoplay, synchronize: true)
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
                defaults.set(newValue.rawValue, forKey: Self.roomEntryAnimationKey, synchronize: true)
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
                defaults.set(newValue, forKey: Self.globalGeneralDisableMaterialBackground, synchronize: true)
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
                defaults.set(newValue, forKey: Self.globalGeneralSettingFavoriteStyle, synchronize: true)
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
                defaults.set(newValue, forKey: Self.globalEnablePlayerGesture, synchronize: true)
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
                defaults.set(newValue, forKey: Self.globalDeveloperMode, synchronize: true)
            }
        }
    }
}
