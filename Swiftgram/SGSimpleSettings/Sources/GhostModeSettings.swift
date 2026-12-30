import Foundation
import SGAppGroupIdentifier

/// App-wide privacy switches shared with extensions. `snapshot` contains only active effects.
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

    private func selection(_ values: [String: Any]) -> Snapshot {
        func enabled(_ key: Key) -> Bool { return values[key.rawValue] as? Bool ?? false }
        return Snapshot(hideReadReceipts: enabled(.hideReadReceipts), hideStoryViews: enabled(.hideStoryViews), hideOnline: enabled(.hideOnline), hideTyping: enabled(.hideTyping), automaticOffline: enabled(.automaticOffline))
    }

    private func enabled(_ values: [String: Any]) -> Bool {
        // Missing master value is the 0.2.0 format. Infer it without changing any old flag,
        // including when an extension reads the store before the app first opens after upgrade.
        return values["enabled"] as? Bool ?? Key.allCases.contains { values[$0.rawValue] as? Bool == true }
    }

    public var isEnabled: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.enabled(self.defaults.dictionary(forKey: Self.storageKey) ?? [:])
    }

    /// Saved choices for the editor, including while the effects are paused.
    public var selectedSnapshot: Snapshot {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.selection(self.defaults.dictionary(forKey: Self.storageKey) ?? [:])
    }

    public var snapshot: Snapshot {
        self.lock.lock()
        defer { self.lock.unlock() }
        let values = self.defaults.dictionary(forKey: Self.storageKey) ?? [:]
        return self.selection(self.enabled(values) ? values : [:])
    }

    /// Materialize the legacy inferred master before editing individual choices. This leaves
    /// all active effects unchanged and prevents the first saved choice from enabling the mode.
    public func prepareForEditing() {
        self.lock.lock()
        defer { self.lock.unlock() }
        var values = self.defaults.dictionary(forKey: Self.storageKey) ?? [:]
        if values["enabled"] == nil {
            values["enabled"] = self.enabled(values)
            self.defaults.set(values, forKey: Self.storageKey)
        }
    }

    public func setEnabled(_ value: Bool) {
        self.lock.lock()
        var values = self.defaults.dictionary(forKey: Self.storageKey) ?? [:]
        let previous = values as NSDictionary
        if value && !Key.allCases.contains(where: { values[$0.rawValue] as? Bool == true }) {
            // A first activation must do something. Match the approved preset: four protections,
            // leaving the extra proactive offline behaviour opt-in.
            for key in Key.allCases {
                values[key.rawValue] = key != .automaticOffline
            }
        }
        values["enabled"] = value
        self.defaults.set(values, forKey: Self.storageKey)
        let changed = !previous.isEqual(to: values)
        self.lock.unlock()
        if changed {
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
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
