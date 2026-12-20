//
//  UserDefaults+Extension.swift
//  AngelLiveCore
//
//  Created by pangchong
//

import Foundation

public extension UserDefaults {
    nonisolated(unsafe) static let shared: UserDefaults = {
        #if DEBUG
        if let configuration = UITestLaunchConfiguration.process { return configuration.defaults }
        #endif
        #if DEBUG
        if VodDemoSandbox.isEnabled { return UserDefaults(suiteName: VodDemoSandbox.defaultsSuiteName)! }
        #endif
        return UserDefaults(suiteName: "group.dev.idog.angellivetvos")!
    }()

    func synchronized() -> UserDefaults {
        #if DEBUG
        if let configuration = UITestLaunchConfiguration.process { return configuration.defaults }
        #endif
        #if DEBUG
        if VodDemoSandbox.isEnabled { return .shared }
        #endif
        return UserDefaults(suiteName: "group.dev.idog.angellivetvos")!
    }

    /// Keep the old call signature. UserDefaults schedules persistence automatically.
    func set(_ value: (some Sendable)?, forKey key: String, synchronize _: Bool) {
        self.set(value, forKey: key)
    }

    func value(forKey key: String, synchronize: Bool) -> Any? {
        return self.value(forKey: key)
    }
}
