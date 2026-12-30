import Foundation
import XCTest
import SGSimpleSettings

final class GhostModeSettingsTests: XCTestCase {
    private func isolated(_ test: (GhostModeSettings, UserDefaults) -> Void) {
        let name = "Noctagram.GhostSettings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        test(GhostModeSettings(defaults: defaults), defaults)
    }

    func testFreshInstallDisablesEverySwitch() {
        self.isolated { settings, _ in
            let s = settings.snapshot
            XCTAssertFalse(s.hideReadReceipts)
            XCTAssertFalse(s.hideStoryViews)
            XCTAssertFalse(s.hideOnline)
            XCTAssertFalse(s.hideTyping)
            XCTAssertFalse(s.automaticOffline)
            XCTAssertFalse(s.suppressOnline)
        }
    }

    func testAllCombinationsRemainIndependentAcrossReloads() {
        self.isolated { settings, defaults in
            for bits in 0 ..< 32 {
                for (index, key) in GhostModeSettings.Key.allCases.enumerated() {
                    settings.set(key, value: bits & (1 << index) != 0)
                }
                let s = GhostModeSettings(defaults: defaults).snapshot
                let actual = [s.hideReadReceipts, s.hideStoryViews, s.hideOnline, s.hideTyping, s.automaticOffline]
                XCTAssertEqual(actual, (0 ..< 5).map { bits & (1 << $0) != 0 }, "combination \(bits)")
                XCTAssertEqual(s.suppressOnline, s.hideOnline || s.automaticOffline)
            }
        }
    }

    func testEachOnlineSwitchWorksWhenTheOtherIsOff() {
        self.isolated { settings, _ in
            settings.set(.automaticOffline, value: true)
            XCTAssertTrue(settings.snapshot.suppressOnline)
            XCTAssertFalse(settings.snapshot.hideOnline)
            settings.set(.hideOnline, value: true)
            settings.set(.automaticOffline, value: false)
            XCTAssertTrue(settings.snapshot.suppressOnline)
            XCTAssertFalse(settings.snapshot.automaticOffline)
        }
    }

    func testChangesAreObservedSynchronouslyAndWithoutLockedCallbacks() {
        self.isolated { settings, _ in
            var snapshots: [GhostModeSettings.Snapshot] = []
            let observer = NotificationCenter.default.addObserver(forName: GhostModeSettings.didChange, object: settings, queue: nil) { _ in
                snapshots.append(settings.snapshot)
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            settings.set(.hideReadReceipts, value: true)
            XCTAssertEqual(snapshots.count, 1)
            XCTAssertTrue(snapshots.last!.hideReadReceipts)
            settings.set(.hideReadReceipts, value: true)
            XCTAssertEqual(snapshots.count, 1, "unchanged values should not restart presence")
        }
    }

    func testConcurrentIndependentWritesDoNotLoseAnotherSwitch() {
        self.isolated { settings, _ in
            DispatchQueue.concurrentPerform(iterations: 100) { index in
                settings.set(GhostModeSettings.Key.allCases[index % 5], value: true)
                _ = settings.snapshot
            }
            let s = settings.snapshot
            XCTAssertTrue(s.hideReadReceipts && s.hideStoryViews && s.hideOnline && s.hideTyping && s.automaticOffline)
        }
    }

    func testSnapshotReadsPersistedValuesWithoutAStaleWrapperCache() {
        self.isolated { settings, defaults in
            let secondStore = GhostModeSettings(defaults: defaults)
            XCTAssertFalse(secondStore.snapshot.hideTyping)
            settings.set(.hideTyping, value: true)
            XCTAssertTrue(secondStore.snapshot.hideTyping)
            secondStore.set(.hideTyping, value: false)
            XCTAssertFalse(settings.snapshot.hideTyping)
        }
    }

    func testUpgradePreservesEveryLegacyCombination() {
        self.isolated { _, defaults in
            for bits in 0 ..< 32 {
                var old: [String: Bool] = [:]
                for (index, key) in GhostModeSettings.Key.allCases.enumerated() {
                    old[key.rawValue] = bits & (1 << index) != 0
                }
                defaults.set(old, forKey: "noctagram.ghostMode.v1")
                let upgraded = GhostModeSettings(defaults: defaults)
                XCTAssertEqual(upgraded.isEnabled, bits != 0)
                XCTAssertEqual(upgraded.snapshot, upgraded.selectedSnapshot)
                XCTAssertEqual(defaults.dictionary(forKey: "noctagram.ghostMode.v1") as? [String: Bool], old)
            }
        }
    }

    func testMasterPausesAllEffectsAndRestoresEveryNonemptySelection() {
        self.isolated { settings, defaults in
            for bits in 1 ..< 32 {
                defaults.removeObject(forKey: "noctagram.ghostMode.v1")
                for (index, key) in GhostModeSettings.Key.allCases.enumerated() {
                    settings.set(key, value: bits & (1 << index) != 0)
                }
                let selection = settings.snapshot
                settings.setEnabled(false)
                let paused = GhostModeSettings(defaults: defaults)
                XCTAssertFalse(paused.isEnabled)
                XCTAssertEqual(paused.selectedSnapshot, selection)
                XCTAssertFalse(paused.snapshot.hideReadReceipts || paused.snapshot.hideStoryViews || paused.snapshot.suppressOnline || paused.snapshot.hideTyping)
                settings.setEnabled(true)
                XCTAssertEqual(paused.snapshot, selection)
            }
        }
    }

    func testFirstActivationUsesApprovedNonemptyPreset() {
        self.isolated { settings, _ in
            XCTAssertFalse(settings.isEnabled)
            settings.setEnabled(true)
            let s = settings.snapshot
            XCTAssertTrue(settings.isEnabled)
            XCTAssertTrue(s.hideReadReceipts && s.hideStoryViews && s.hideOnline && s.hideTyping)
            XCTAssertFalse(s.automaticOffline)
            settings.setEnabled(false)
            settings.set(.automaticOffline, value: true)
            XCTAssertFalse(settings.snapshot.automaticOffline)
            settings.setEnabled(true)
            XCTAssertTrue(settings.snapshot.automaticOffline)
        }
    }

    func testEditingChoicesNeverChangesTheMigratedMaster() {
        self.isolated { settings, defaults in
            for bits in 0 ..< 32 {
                var old: [String: Bool] = [:]
                for (index, key) in GhostModeSettings.Key.allCases.enumerated() {
                    old[key.rawValue] = bits & (1 << index) != 0
                }
                defaults.set(old, forKey: "noctagram.ghostMode.v1")
                let before = settings.snapshot
                settings.prepareForEditing()
                XCTAssertEqual(settings.snapshot, before)
                XCTAssertEqual(settings.isEnabled, bits != 0)
                for key in GhostModeSettings.Key.allCases {
                    settings.set(key, value: true)
                    XCTAssertEqual(settings.isEnabled, bits != 0)
                    settings.set(key, value: false)
                    XCTAssertEqual(settings.isEnabled, bits != 0)
                }
                settings.prepareForEditing()
                XCTAssertEqual(settings.isEnabled, bits != 0, "migration must be idempotent")
            }
        }
    }

    func testMasterNotifiesAfterUnlockAndOnlyWhenChanged() {
        self.isolated { settings, _ in
            var count = 0
            let observer = NotificationCenter.default.addObserver(forName: GhostModeSettings.didChange, object: settings, queue: nil) { _ in
                _ = settings.snapshot
                _ = settings.isEnabled
                count += 1
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            settings.setEnabled(true)
            XCTAssertEqual(count, 1)
            settings.setEnabled(true)
            XCTAssertEqual(count, 1)
            settings.setEnabled(false)
            XCTAssertEqual(count, 2)
        }
    }


}

let suite = GhostModeSettingsTests.defaultTestSuite
suite.run()
guard let run = suite.testRun, run.executionCount == 11 else {
    fatalError("Expected eleven tests to execute")
}
exit(run.hasSucceeded ? 0 : 1)
