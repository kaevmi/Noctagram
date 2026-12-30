import Foundation
import SGAppGroupIdentifier

public enum MessageArchiveKind: Int, CaseIterable, Codable {
    case deleted
    case edited
    case disappearing
}

public final class MessageArchiveSettings {
    public struct Snapshot {
        fileprivate let mask: Int

        public subscript(_ kind: MessageArchiveKind) -> Bool {
            return self.mask & (1 << kind.rawValue) != 0
        }

        public var isEnabled: Bool {
            return self.mask != 0
        }
    }

    private static let key = "noctagram.messageArchive.v1"
    public static let shared = MessageArchiveSettings(defaults: UserDefaults(suiteName: sgAppGroupIdentifier()) ?? .standard)
    private static let writerLock = NSLock()
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public var snapshot: Snapshot {
        return Snapshot(mask: self.defaults.integer(forKey: Self.key))
    }

    public func set(_ kind: MessageArchiveKind, enabled: Bool) {
        Self.writerLock.lock()
        defer { Self.writerLock.unlock() }
        let bit = 1 << kind.rawValue
        let mask = self.snapshot.mask
        self.defaults.set(enabled ? mask | bit : mask & ~bit, forKey: Self.key)
    }
}
