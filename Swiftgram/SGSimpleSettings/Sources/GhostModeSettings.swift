import Foundation
import SGAppGroupIdentifier

/// App-wide privacy switches, shared with the notification/share extensions. All default to off.
/// The snapshot is read synchronously before any presence subscription can send online.
public final class GhostModeSettings: NSObject {
    public enum Key: String, CaseIterable {
        case hideReadReceipts
        case hideStoryViews
        case hideOnline
        case hideTyping
        case automaticOffline
    }

    public struct Snapshot: Equatable {
        public let hideReadReceipts: Bool
        public let hideStoryViews: Bool
        public let hideOnline: Bool
        public let hideTyping: Bool
        public let automaticOffline: Bool

        public var suppressOnline: Bool {
            return self.hideOnline || self.automaticOffline
        }
    }

    public static let shared = GhostModeSettings(defaults: UserDefaults(suiteName: sgAppGroupIdentifier()) ?? .standard)
    public static let didChange = Notification.Name("Noctagram.GhostModeSettings.didChange")
    private static let storageKey = "noctagram.ghostMode.v1"
    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        super.init()
    }

    public var snapshot: Snapshot {
        self.lock.lock()
        defer { self.lock.unlock() }
        let values = self.defaults.dictionary(forKey: Self.storageKey) ?? [:]
        func enabled(_ key: Key) -> Bool { return values[key.rawValue] as? Bool ?? false }
        return Snapshot(hideReadReceipts: enabled(.hideReadReceipts), hideStoryViews: enabled(.hideStoryViews), hideOnline: enabled(.hideOnline), hideTyping: enabled(.hideTyping), automaticOffline: enabled(.automaticOffline))
    }

    public func set(_ key: Key, value: Bool) {
        self.lock.lock()
        var values = self.defaults.dictionary(forKey: Self.storageKey) ?? [:]
        let changed = (values[key.rawValue] as? Bool ?? false) != value
        values[key.rawValue] = value
        self.defaults.set(values, forKey: Self.storageKey)
        self.lock.unlock()
        if changed {
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }
}
