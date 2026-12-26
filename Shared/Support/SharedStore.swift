import Foundation

/// Shared persistence for settings, history, and resume positions.
/// Prefers App Group `UserDefaults` and falls back to standard defaults when the
/// App Group entitlement is stripped during free-account sideloading.
enum SharedStore {
    private static let probeKey = "quickplay.appgroup.probe"

    static let defaults: UserDefaults = {
        if let suite = UserDefaults(suiteName: AppIdentity.appGroupID) {
            suite.set(true, forKey: probeKey)
            suite.synchronize()
            if suite.object(forKey: probeKey) != nil {
                return suite
            }
        }
        return .standard
    }()

    static var isUsingAppGroup: Bool {
        defaults != .standard
    }

    static func set(_ value: Any?, forKey key: String) {
        defaults.set(value, forKey: key)
        if defaults != .standard {
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    static func object(forKey key: String) -> Any? {
        if let value = defaults.object(forKey: key) {
            return value
        }
        return UserDefaults.standard.object(forKey: key)
    }

    static func string(forKey key: String) -> String? {
        object(forKey: key) as? String
    }

    static func bool(forKey key: String, default defaultValue: Bool) -> Bool {
        if object(forKey: key) == nil {
            return defaultValue
        }
        if let value = object(forKey: key) as? Bool {
            return value
        }
        return defaults.bool(forKey: key)
    }

    static func double(forKey key: String, default defaultValue: Double) -> Double {
        if let value = object(forKey: key) as? Double {
            return value
        }
        if let value = object(forKey: key) as? NSNumber {
            return value.doubleValue
        }
        return defaultValue
    }

    static func integer(forKey key: String, default defaultValue: Int) -> Int {
        if let value = object(forKey: key) as? Int {
            return value
        }
        if let value = object(forKey: key) as? NSNumber {
            return value.intValue
        }
        return defaultValue
    }

    static func data(forKey key: String) -> Data? {
        if let data = defaults.data(forKey: key) {
            return data
        }
        return UserDefaults.standard.data(forKey: key)
    }

    static func remove(forKey key: String) {
        defaults.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
    }
}
