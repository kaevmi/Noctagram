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


}

let suite = GhostModeSettingsTests.defaultTestSuite
suite.run()
guard let run = suite.testRun, run.executionCount == 6 else {
    fatalError("Expected six tests to execute")
}
exit(run.hasSucceeded ? 0 : 1)
