//
//  PlayerSettingModel.swift
//  AngelLiveCore
//
//  Created by Claude on 11/1/25.
//

import Foundation
import SwiftUI
import Observation

/// FullUI 首次进入房间时的默认画质偏好。
public enum DefaultPlaybackQuality: Int, CaseIterable, Sendable {
    case highest = 0
    case balanced = 1
    case dataSaver = 2

    public var title: String {
        switch self {
        case .highest: return "最高画质"
        case .balanced: return "均衡"
        case .dataSaver: return "省流"
        }
    }
}

// MARK: - Video Scale Mode

/// 视频缩放模式
public enum VideoScaleMode: Int, CaseIterable, Sendable {
    case fit = 0        // 适应（保持比例，可能有黑边）
    case stretch = 1    // 拉伸（填满屏幕，不保持比例）
    case fill = 2       // 铺满（保持比例，裁剪填满）

    public var title: String {
        switch self {
        case .fit: return "适应"
        case .stretch: return "拉伸"
        case .fill: return "铺满"
        }
    }

    public var iconName: String {
        switch self {
        case .fit: return "rectangle.arrowtriangle.2.inward"
        case .stretch: return "arrow.up.left.and.arrow.down.right"
        case .fill: return "rectangle.arrowtriangle.2.outward"
        }
    }
}

/// 播放器内核
public enum PlayerKernel: Int, CaseIterable, Sendable {
    case ksplayer = 0

    public var title: String { "KSPlayer" }
}

@Observable
public final class PlayerSettingModel {

    public static let globalVideoScaleMode = "SimpleLive.Setting.VideoScaleMode"

    public static let globalOpenExitPlayerViewWhenLiveEnd = "SimpleLive.Setting.OpenExitPlayerViewWhenLiveEnd"
    public static let globalOpenExitPlayerViewWhenLiveEndSecond = "SimpleLive.Setting.globalOpenExitPlayerViewWhenLiveEndSecond"
    public static let globalOpenExitPlayerViewWhenLiveEndSecondIndex = "SimpleLive.Setting.globalOpenExitPlayerViewWhenLiveEndSecondIndex"
    public static let globalEnableBackgroundAudio = "SimpleLive.Setting.EnableBackgroundAudio"
    public static let globalEnableAutoPiPOnBackground = "SimpleLive.Setting.EnableAutoPiPOnBackground"
    public static let globalMixWithOtherAudio = "AngelLive.Setting.MixWithOtherAudio"
    public static let mixWithOtherAudioDidChangeNotification = Notification.Name("AngelLive.Setting.MixWithOtherAudioDidChange")
    public static let globalPlayerKernel = "SimpleLive.Setting.PlayerKernel"
    public static let globalDefaultPlaybackQuality = "AngelLive.Setting.DefaultPlaybackQuality"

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

    convenience init(qualityDefaults: UserDefaults, changes: ObservationRegistrar = .init()) {
        self.init(defaults: qualityDefaults, changes: changes)
    }

    @ObservationIgnored
    public var defaultPlaybackQuality: DefaultPlaybackQuality {
        get {
            changes.access(self, keyPath: \.defaultPlaybackQuality)
            let rawValue = defaults.object(forKey: Self.globalDefaultPlaybackQuality) as? Int
            return rawValue.flatMap(DefaultPlaybackQuality.init(rawValue:)) ?? .highest
        }
        set {
            changes.withMutation(of: self, keyPath: \.defaultPlaybackQuality) {
                defaults.set(newValue.rawValue, forKey: Self.globalDefaultPlaybackQuality, synchronize: true)
            }
        }
    }

    nonisolated public static let timeArray: [String] = ["1分钟", "2分钟", "3分钟", "5分钟", "10分钟"]

    @ObservationIgnored
    public var videoScaleMode: VideoScaleMode {
        get {
            changes.access(self, keyPath: \.videoScaleMode)
            let rawValue = defaults.object(forKey: Self.globalVideoScaleMode) as? Int ?? 0
            return VideoScaleMode(rawValue: rawValue) ?? .fit
        }
        set {
            changes.withMutation(of: self, keyPath: \.videoScaleMode) {
                defaults.set(newValue.rawValue, forKey: Self.globalVideoScaleMode, synchronize: true)
            }
        }
    }

    /// 用户是否主动设置过视频缩放模式。
    /// 未设置时使用宿主的默认画面比例。
    public var hasUserSetVideoScaleMode: Bool {
        changes.access(self, keyPath: \.videoScaleMode)
        return defaults.object(forKey: Self.globalVideoScaleMode) != nil
    }

    @ObservationIgnored
    public var openExitPlayerViewWhenLiveEnd: Bool {
        get {
            changes.access(self, keyPath: \.openExitPlayerViewWhenLiveEnd)
            return defaults.object(forKey: Self.globalOpenExitPlayerViewWhenLiveEnd) as? Bool ?? false
        }
        set {
            changes.withMutation(of: self, keyPath: \.openExitPlayerViewWhenLiveEnd) {
                defaults.set(newValue, forKey: Self.globalOpenExitPlayerViewWhenLiveEnd, synchronize: true)
            }
        }
    }

    public var openExitPlayerViewWhenLiveEndSecond: Int {
        get {
            changes.access(self, keyPath: \.openExitPlayerViewWhenLiveEndSecond)
            return defaults.object(forKey: Self.globalOpenExitPlayerViewWhenLiveEndSecond) as? Int ?? 180
        }
        set {
            changes.withMutation(of: self, keyPath: \.openExitPlayerViewWhenLiveEndSecond) {
                defaults.set(newValue, forKey: Self.globalOpenExitPlayerViewWhenLiveEndSecond, synchronize: true)
            }
        }
    }

    public var openExitPlayerViewWhenLiveEndSecondIndex: Int {
        get {
            changes.access(self, keyPath: \.openExitPlayerViewWhenLiveEndSecondIndex)
            return defaults.object(forKey: Self.globalOpenExitPlayerViewWhenLiveEndSecondIndex) as? Int ?? 2
        }
        set {
            changes.withMutation(of: self, keyPath: \.openExitPlayerViewWhenLiveEndSecondIndex) {
                defaults.set(newValue, forKey: Self.globalOpenExitPlayerViewWhenLiveEndSecondIndex, synchronize: true)
            }
        }
    }

    @ObservationIgnored
    public var enableBackgroundAudio: Bool {
        get {
            changes.access(self, keyPath: \.enableBackgroundAudio)
            return defaults.object(forKey: Self.globalEnableBackgroundAudio) as? Bool ?? false
        }
        set {
            changes.withMutation(of: self, keyPath: \.enableBackgroundAudio) {
                defaults.set(newValue, forKey: Self.globalEnableBackgroundAudio, synchronize: true)
            }
        }
    }

    @ObservationIgnored
    public var enableAutoPiPOnBackground: Bool {
        get {
            changes.access(self, keyPath: \.enableAutoPiPOnBackground)
            return defaults.object(forKey: Self.globalEnableAutoPiPOnBackground) as? Bool ?? false
        }
        set {
            changes.withMutation(of: self, keyPath: \.enableAutoPiPOnBackground) {
                defaults.set(newValue, forKey: Self.globalEnableAutoPiPOnBackground, synchronize: true)
            }
        }
    }

    @ObservationIgnored
    public var mixWithOtherAudio: Bool {
        get {
            changes.access(self, keyPath: \.mixWithOtherAudio)
            return defaults.object(forKey: Self.globalMixWithOtherAudio) as? Bool ?? false
        }
        set {
            let previous = defaults.object(forKey: Self.globalMixWithOtherAudio) as? Bool ?? false
            changes.withMutation(of: self, keyPath: \.mixWithOtherAudio) {
                defaults.set(newValue, forKey: Self.globalMixWithOtherAudio, synchronize: true)
            }
            if previous != newValue {
                NotificationCenter.default.post(
                    name: Self.mixWithOtherAudioDidChangeNotification,
                    object: defaults,
                    userInfo: ["enabled": newValue]
                )
            }
        }
    }

    @ObservationIgnored
    public var playerKernel: PlayerKernel {
        get {
            changes.access(self, keyPath: \.playerKernel)
            let rawValue = defaults.object(forKey: Self.globalPlayerKernel) as? Int ?? PlayerKernel.ksplayer.rawValue
            return PlayerKernel(rawValue: rawValue) ?? .ksplayer
        }
        set {
            changes.withMutation(of: self, keyPath: \.playerKernel) {
                defaults.set(newValue.rawValue, forKey: Self.globalPlayerKernel, synchronize: true)
            }
        }
    }

    public func getTimeSecond(index: Int) {
        openExitPlayerViewWhenLiveEndSecondIndex = index
        switch index {
        case 0:
            openExitPlayerViewWhenLiveEndSecond = 60
        case 1:
            openExitPlayerViewWhenLiveEndSecond = 120
        case 2:
            openExitPlayerViewWhenLiveEndSecond = 180
        case 3:
            openExitPlayerViewWhenLiveEndSecond = 300
        case 4:
            openExitPlayerViewWhenLiveEndSecond = 600
        default:
            openExitPlayerViewWhenLiveEndSecond = 180
        }
    }
}
