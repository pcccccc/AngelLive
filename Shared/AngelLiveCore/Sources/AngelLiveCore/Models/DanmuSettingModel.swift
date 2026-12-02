//
//  DanmuSettingModel.swift
//  AngelLiveCore
//
//  Created by Claude on 11/1/25.
//

import Foundation
import SwiftUI
import Observation

@Observable
public final class DanmuSettingModel {

    public static let globalShowDanmu = "SimpleLive.Setting.showDanmu"
    public static let globalShowColorDanmu = "SimpleLive.Setting.showColorDanmu"
    public static let globalDanmuTopMargin = "SimpleLive.Setting.danmuTopMargin"
    public static let globalDanmuBottomMargin = "SimpleLive.Setting.danmuBottomMargin"
    public static let globalDanmuFontSize = "SimpleLive.Setting.danmuFontSize"
    public static let globalDanmuSpeed = "SimpleLive.Setting.danmuSpeed"
    public static let globalDanmuAlpha = "SimpleLive.Setting.danmuAlpha"
    public static let globalDanmuAreaIndex = "SimpleLive.Setting.danmuAreaIndex"
    public static let globalDanmuFontSizeIndex = "SimpleLive.Setting.danmuFontSizeIndex"
    public static let globalDanmuSpeedIndex = "SimpleLive.Setting.danmuSpeedIndex"
    public static let globalDanmuBlockedKeywords = "SimpleLive.Setting.danmuBlockedKeywords"
    public static let globalDanmuAvoidanceMode = "SimpleLive.Setting.danmuAvoidanceMode"

    // Windows have separate models but observe the same persisted preferences.
    private static let sharedChanges = ObservationRegistrar()
    private let changes: ObservationRegistrar
    private let defaults: UserDefaults

    public convenience init() {
        self.init(defaults: .shared, changes: Self.sharedChanges)
    }

    public init(defaults: UserDefaults, changes: ObservationRegistrar) {
        self.defaults = defaults
        self.changes = changes
    }

    convenience init(avoidanceDefaults: UserDefaults, avoidanceChanges: ObservationRegistrar = .init()) {
        self.init(defaults: avoidanceDefaults, changes: avoidanceChanges)
    }

    nonisolated public static let danmuAreaArray: [String] = ["顶部1/4", "顶部1/2", "全屏", "底部1/2", "底部1/4"]
    nonisolated public static let danmuSpeedArray: [String] = ["慢速", "正常", "快速"]
    nonisolated public static let danmuFontSizeArray: [String] = ["30", "40", "50", "60", "65"]

    public var showDanmu: Bool {
        get { preference(\.showDanmu, key: Self.globalShowDanmu, default: true) }
        set { setPreference(newValue, for: \.showDanmu, key: Self.globalShowDanmu) }
    }

    public var showColorDanmu: Bool {
        get { preference(\.showColorDanmu, key: Self.globalShowColorDanmu, default: true) }
        set { setPreference(newValue, for: \.showColorDanmu, key: Self.globalShowColorDanmu) }
    }

    public var danmuTopMargin: Double {
        get { preference(\.danmuTopMargin, key: Self.globalDanmuTopMargin, default: 0) }
        set { setPreference(newValue, for: \.danmuTopMargin, key: Self.globalDanmuTopMargin) }
    }

    public var danmuBottomMargin: Double {
        get { preference(\.danmuBottomMargin, key: Self.globalDanmuBottomMargin, default: 0) }
        set { setPreference(newValue, for: \.danmuBottomMargin, key: Self.globalDanmuBottomMargin) }
    }

    public var danmuFontSize: Int {
        get {
            #if os(tvOS)
            let defaultSize = 50
            #else
            let defaultSize = 15
            #endif
            return preference(\.danmuFontSize, key: Self.globalDanmuFontSize, default: defaultSize)
        }
        set { setPreference(newValue, for: \.danmuFontSize, key: Self.globalDanmuFontSize) }
    }

    public var danmuSpeed: Double {
        get { preference(\.danmuSpeed, key: Self.globalDanmuSpeed, default: 0.7) }
        set { setPreference(newValue, for: \.danmuSpeed, key: Self.globalDanmuSpeed) }
    }

    public var danmuAlpha: Double {
        get { preference(\.danmuAlpha, key: Self.globalDanmuAlpha, default: 1) }
        set { setPreference(newValue, for: \.danmuAlpha, key: Self.globalDanmuAlpha) }
    }

    public var danmuAreaIndex: Int {
        get { preference(\.danmuAreaIndex, key: Self.globalDanmuAreaIndex, default: 2) }
        set { setPreference(newValue, for: \.danmuAreaIndex, key: Self.globalDanmuAreaIndex) }
    }

    public var danmuFontSizeIndex: Int {
        get { preference(\.danmuFontSizeIndex, key: Self.globalDanmuFontSizeIndex, default: 1) }
        set { setPreference(newValue, for: \.danmuFontSizeIndex, key: Self.globalDanmuFontSizeIndex) }
    }

    public var danmuSpeedIndex: Int {
        get { preference(\.danmuSpeedIndex, key: Self.globalDanmuSpeedIndex, default: 1) }
        set { setPreference(newValue, for: \.danmuSpeedIndex, key: Self.globalDanmuSpeedIndex) }
    }

    public var avoidanceMode: DanmakuAvoidanceMode {
        get {
            changes.access(self, keyPath: \.avoidanceMode)
            guard let rawValue = defaults.object(forKey: Self.globalDanmuAvoidanceMode) as? Int else { return .off }
            return DanmakuAvoidanceMode(rawValue: rawValue) ?? .off
        }
        set {
            changes.withMutation(of: self, keyPath: \.avoidanceMode) {
                defaults.set(newValue.rawValue, forKey: Self.globalDanmuAvoidanceMode, synchronize: true)
            }
        }
    }

    /// User-defined terms that are suppressed before they reach either danmaku surface.
    public var blockedKeywords: [String] {
        get {
            Self.normalizedBlockedKeywords(preference(\.blockedKeywords, key: Self.globalDanmuBlockedKeywords, default: []))
        }
        set {
            setPreference(Self.normalizedBlockedKeywords(newValue), for: \.blockedKeywords, key: Self.globalDanmuBlockedKeywords)
        }
    }

    private func preference<Value>(
        _ keyPath: KeyPath<DanmuSettingModel, Value>, key: String, default fallback: Value
    ) -> Value {
        changes.access(self, keyPath: keyPath)
        return defaults.object(forKey: key) as? Value ?? fallback
    }

    private func setPreference<Value: Sendable>(
        _ value: Value, for keyPath: KeyPath<DanmuSettingModel, Value>, key: String
    ) {
        changes.withMutation(of: self, keyPath: keyPath) {
            defaults.set(value, forKey: key, synchronize: true)
        }
    }

    public func addBlockedKeyword(_ keyword: String) {
        blockedKeywords = blockedKeywords + [keyword]
    }

    public func removeBlockedKeyword(_ keyword: String) {
        blockedKeywords = blockedKeywords.filter { $0 != keyword }
    }

    public func shouldBlockDanmu(_ text: String) -> Bool {
        Self.shouldBlockDanmu(text, keywords: blockedKeywords)
    }

    public static func normalizedBlockedKeywords(_ keywords: [String]) -> [String] {
        var seen = Set<String>()
        return keywords.compactMap { keyword in
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let identity = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            return seen.insert(identity).inserted ? trimmed : nil
        }
    }

    public static func shouldBlockDanmu(_ text: String, keywords: [String]) -> Bool {
        let normalizedKeywords = normalizedBlockedKeywords(keywords)
        return normalizedKeywords.contains { keyword in
            text.range(
                of: keyword,
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                range: nil,
                locale: .current
            ) != nil
        }
    }

    public var danmuAlphaString = ""

    public func getDanmuArea() -> (CGFloat, CGFloat) {
        getDanmuArea(in: 1080)
    }

    public func getDanmuArea(in height: CGFloat) -> (CGFloat, CGFloat) {
        switch danmuAreaIndex {
        case 0:
            return (height * 0.25, height * 0.25)
        case 1:
            return (height * 0.5, 0)
        case 2:
            return (height, 0)
        case 3:
            return (height * 0.5, height / 2)
        case 4:
            return (height * 0.25, height / 4)
        default:
            return (height, 0)
        }
    }

    public func getDanmuSize() {
        switch danmuFontSizeIndex {
        case 0:
            danmuFontSize = 30
        case 1:
            danmuFontSize = 40
        case 2:
            danmuFontSize = 50
        case 3:
            danmuFontSize = 60
        case 4:
            danmuFontSize = 65
        default:
            danmuFontSize = 50
        }
    }

    public func getDanmuSpeed(index: Int) {
        danmuSpeedIndex = index
        switch index {
        case 0:
            danmuSpeed = 0.5
        case 1:
            danmuSpeed = 0.7
        case 2:
            danmuSpeed = 0.85
        default:
            danmuSpeed = 0.7
        }
    }
}
