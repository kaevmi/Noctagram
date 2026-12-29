import Foundation
import XCTest
import SwiftSignalKit
import Postbox
import TelegramApi
import SGSimpleSettings
@testable import TelegramCore

/// Loginless tests: the real privacy entry points and serialized RPCs over ScriptedServer.
/// No test connects to Telegram or opens an account's data.
final class GhostModePrivacyTests: StateSyncTestCase {
    private var original: GhostModeSettings.Snapshot!

    override func setUpWithError() throws {
        try super.setUpWithError()
        self.original = GhostModeSettings.shared.snapshot
        for key in GhostModeSettings.Key.allCases { GhostModeSettings.shared.set(key, value: false) }
    }

    override func tearDown() {
        for (key, value) in self.values(self.original) { GhostModeSettings.shared.set(key, value: value) }
        self.original = nil
        super.tearDown()
    }

    private func values(_ snapshot: GhostModeSettings.Snapshot) -> [(GhostModeSettings.Key, Bool)] {
        return [(.hideReadReceipts, snapshot.hideReadReceipts), (.hideStoryViews, snapshot.hideStoryViews), (.hideOnline, snapshot.hideOnline), (.hideTyping, snapshot.hideTyping), (.automaticOffline, snapshot.automaticOffline)]
    }

    func testDefaultsPersistenceAndAllThirtyTwoIndependentCombinations() {
        let suite = "Noctagram.GhostModeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = GhostModeSettings(defaults: defaults)
        XCTAssertTrue(self.values(settings.snapshot).allSatisfy { !$0.1 })
        let keys = GhostModeSettings.Key.allCases
        for mask in 0 ..< 32 {
            for (index, key) in keys.enumerated() { settings.set(key, value: mask & (1 << index) != 0) }
            let reloaded = GhostModeSettings(defaults: UserDefaults(suiteName: suite)!)
            XCTAssertEqual(self.values(reloaded.snapshot).map { $0.1 }, keys.indices.map { mask & (1 << $0) != 0 })
            XCTAssertEqual(reloaded.snapshot.suppressOnline, mask & ((1 << 2) | (1 << 4)) != 0)
        }
    }

    func testOnlineRequestIsUnchangedWithAllSwitchesOff() {
        self.server.on("account.updateStatus", .result(Api.Bool.boolTrue))
        let disposable = self.network.request(Api.functions.account.updateStatus(offline: .boolFalse)).start()
        defer { disposable.dispose() }
        XCTAssertTrue(self.server.waitForRequest("account.updateStatus"))
        XCTAssertEqual(self.server.requests.last?.payload, Api.functions.account.updateStatus(offline: .boolFalse).1.makeData())
    }

    func testEitherOnlineSwitchRewritesTheFirstPacketBeforeTransport() {
        self.server.on("account.updateStatus", .result(Api.Bool.boolTrue))
        for key in [GhostModeSettings.Key.hideOnline, .automaticOffline] {
            GhostModeSettings.shared.set(key, value: true)
            let before = self.server.requests.count
            let disposable = self.network.request(Api.functions.account.updateStatus(offline: .boolFalse)).start()
            self.fixture.eventually { self.server.requests.count > before }
            XCTAssertEqual(self.server.requests.last?.payload, Api.functions.account.updateStatus(offline: .boolTrue).1.makeData())
            disposable.dispose()
            GhostModeSettings.shared.set(key, value: false)
        }
    }

    func testStatusChecksSettingsAtSubscriptionNotSignalConstruction() {
        let request = self.network.request(Api.functions.account.updateStatus(offline: .boolFalse))
        GhostModeSettings.shared.set(.automaticOffline, value: true)
        self.server.on("account.updateStatus", .result(Api.Bool.boolTrue))
        let disposable = request.start()
        defer { disposable.dispose() }
        XCTAssertTrue(self.server.waitForRequest("account.updateStatus"))
        XCTAssertEqual(self.server.requests.last?.payload, Api.functions.account.updateStatus(offline: .boolTrue).1.makeData())
    }

    func testAdditionalInfoStatusIsAlsoOffline() {
        GhostModeSettings.shared.set(.hideOnline, value: true)
        self.server.on("account.updateStatus", .result(Api.Bool.boolTrue))
        let disposable = self.network.requestWithAdditionalInfo(Api.functions.account.updateStatus(offline: .boolFalse), info: []).start()
        defer { disposable.dispose() }
        XCTAssertTrue(self.server.waitForRequest("account.updateStatus"))
        XCTAssertEqual(self.server.requests.last?.payload, Api.functions.account.updateStatus(offline: .boolTrue).1.makeData())
    }

    func testAutomaticOfflineOnColdStartAndEveryForegroundTransition() {
        GhostModeSettings.shared.set(.automaticOffline, value: true)
        self.server.on("account.updateStatus", .result(Api.Bool.boolTrue))
        let foreground = ValuePromise<Bool>(true, ignoreRepeated: true)
        let manager = AccountPresenceManager(shouldKeepOnlinePresence: foreground.get(), network: self.network)
        XCTAssertTrue(self.server.waitForRequest("account.updateStatus"))
        let _ = self.fixture.wait(manager.isPerformingUpdate() |> take(1))
        self.server.flush()
        for _ in 0 ..< 3 {
            let before = self.server.requests.count
            foreground.set(false)
            let _ = self.fixture.wait(manager.isPerformingUpdate() |> take(1))
            foreground.set(true)
            let _ = self.fixture.wait(manager.isPerformingUpdate() |> take(1))
            self.fixture.eventually { self.server.requests.count > before }
        }
        XCTAssertTrue(self.server.requests.filter { $0.name == "account.updateStatus" }.allSatisfy { $0.payload == Api.functions.account.updateStatus(offline: .boolTrue).1.makeData() })
        withExtendedLifetime(manager) {}
    }

    func testEnablingHideOnlineWhileForegroundSendsOffline() {
        self.server.on("account.updateStatus", .result(Api.Bool.boolTrue))
        let manager = AccountPresenceManager(shouldKeepOnlinePresence: .single(true), network: self.network)
        XCTAssertTrue(self.server.waitForRequest("account.updateStatus"))
        self.fixture.eventually { self.server.requests.last?.payload == Api.functions.account.updateStatus(offline: .boolFalse).1.makeData() }
        GhostModeSettings.shared.set(.hideOnline, value: true)
        self.fixture.eventually { self.server.requests.last?.payload == Api.functions.account.updateStatus(offline: .boolTrue).1.makeData() }
        withExtendedLifetime(manager) {}
    }

    func testPendingMessageReadWaitsAndResumesWithoutFakeServerAnswer() {
        GhostModeSettings.shared.set(.hideReadReceipts, value: true)
        let done = Atomic(value: false)
        let disposable = self.network.request(Api.functions.messages.readHistory(peer: .inputPeerSelf, maxId: 7)).start(next: { _ in let _ = done.swap(true) })
        defer { disposable.dispose() }
        XCTAssertFalse(self.server.requestNames.contains("messages.readHistory"))
        XCTAssertFalse(done.with { $0 })
        self.server.on("messages.readHistory", .result(Api.messages.AffectedMessages.affectedMessages(.init(pts: 100, ptsCount: 0))))
        GhostModeSettings.shared.set(.hideReadReceipts, value: false)
        XCTAssertTrue(self.server.waitForRequest("messages.readHistory"))
        self.fixture.eventually { done.with { $0 } }
    }

    func testCancellingPendingReadDoesNotReplayWhenProtectionIsDisabled() {
        GhostModeSettings.shared.set(.hideReadReceipts, value: true)
        let disposable = self.network.request(Api.functions.messages.readHistory(peer: .inputPeerSelf, maxId: 7)).start()
        disposable.dispose()
        GhostModeSettings.shared.set(.hideReadReceipts, value: false)
        self.server.flush()
        XCTAssertFalse(self.server.requestNames.contains("messages.readHistory"))
    }

    func testStoryAndMessagePermissionsAreIndependent() {
        GhostModeSettings.shared.set(.hideStoryViews, value: true)
        self.server.on("messages.readHistory", .result(Api.messages.AffectedMessages.affectedMessages(.init(pts: 100, ptsCount: 0))))
        let reads = self.network.request(Api.functions.messages.readHistory(peer: .inputPeerSelf, maxId: 7)).start()
        let stories = self.network.request(Api.functions.stories.readStories(peer: .inputPeerSelf, maxId: 7)).start()
        defer { reads.dispose(); stories.dispose() }
        XCTAssertTrue(self.server.waitForRequest("messages.readHistory"))
        XCTAssertFalse(self.server.requestNames.contains("stories.readStories"))
    }

    func testTypingSuppressedButDraftStopAndVoiceChatControlsRemainUsable() {
        GhostModeSettings.shared.set(.hideTyping, value: true)
        let typing = Api.functions.messages.setTyping(flags: 0, peer: .inputPeerSelf, topMsgId: nil, action: .sendMessageTypingAction)
        let disposable = self.network.request(typing).start()
        defer { disposable.dispose() }
        XCTAssertFalse(self.server.requestNames.contains("messages.setTyping"))
        XCTAssertFalse(ghostModeSuppressesTyping(Api.functions.messages.setTyping(flags: 0, peer: .inputPeerSelf, topMsgId: nil, action: .sendMessageStopDraftAction(.init(randomId: 1))).0))
        XCTAssertFalse(ghostModeSuppressesTyping(Api.functions.messages.setTyping(flags: 0, peer: .inputPeerSelf, topMsgId: nil, action: .speakingInGroupCallAction).0))
        XCTAssertTrue(ghostModeSuppressesTyping(Api.functions.messages.setEncryptedTyping(peer: .inputEncryptedChat(.init(chatId: 1, accessHash: 1)), typing: .boolTrue).0))
    }

    func testHiddenReadDoesNotMoveLocalMarkOrEnqueueEitherSyncPath() {
        self.launchIdle()
        let user = self.seedUserChat(200)
        self.fixture.storeMessage(peerId: user, id: 7, timestamp: self.baseDate, authorId: user, text: "test fixture")
        self.fixture.seedReadState(peerId: user, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 7, count: 1)
        GhostModeSettings.shared.set(.hideReadReceipts, value: true)
        let stateManager = self.stateManager!
        let index = self.fixture.message(self.messageId(user, 7))!.index
        self.fixture.transaction { transaction in
            _internal_applyMaxReadIndexInteractively(transaction: transaction, stateManager: stateManager, index: index)
            addPendingThreadRead(transaction: transaction, peerId: user, threadId: 1, maxId: 7)
        }
        self.drainOperationQueue()
        let local = self.fixture.transaction { $0.getPeerReadStates(user)?.first(where: { $0.0 == Namespaces.Message.Cloud })?.1 }
        if case let .idBased(maxIncomingReadId, _, _, count, _)? = local ?? nil {
            XCTAssertEqual(maxIncomingReadId, 0)
            XCTAssertEqual(count, 1)
        } else { XCTFail("missing fixture read state") }
        XCTAssertFalse(self.server.requestNames.contains("messages.readHistory"))
        XCTAssertFalse(self.server.requestNames.contains("messages.readDiscussion"))
    }

    func testReconnectSendsOfflineAgainWithoutAnOnlinePacket() {
        GhostModeSettings.shared.set(.automaticOffline, value: true)
        self.server.on("account.updateStatus", .result(Api.Bool.boolTrue))
        let manager = AccountPresenceManager(shouldKeepOnlinePresence: .single(true), network: self.network)
        XCTAssertTrue(self.server.waitForRequest("account.updateStatus"))
        let connected = self.fixture.observe(self.network.connectionStatus |> map { status -> Bool in
            if case .online = status { return true }
            return false
        })
        self.server.setConnected(false)
        connected.wait { $0.last == false }
        let _ = self.fixture.wait(manager.isPerformingUpdate() |> take(1))
        self.server.flush()
        let before = self.server.requests.count
        self.server.setConnected(true)
        connected.wait { $0.last == true }
        self.fixture.eventually { self.server.requests.count > before }
        XCTAssertTrue(self.server.requests.filter { $0.name == "account.updateStatus" }.allSatisfy { $0.payload == Api.functions.account.updateStatus(offline: .boolTrue).1.makeData() })
        withExtendedLifetime((manager, connected)) {}
    }

    func testRemovingAccountReleasesAPausedReadObserver() {
        final class Token {}
        GhostModeSettings.shared.set(.hideReadReceipts, value: true)
        var token: Token? = Token()
        weak var weakToken = token
        let _ = self.network.request(Api.functions.messages.readHistory(peer: .inputPeerSelf, maxId: 7)).start(next: { [token] _ in
            withExtendedLifetime(token) {}
        })
        token = nil
        XCTAssertNotNil(weakToken)
        self.network.closeForRemovedAccount()
        self.fixture.eventually { weakToken == nil }
        XCTAssertFalse(self.server.requestNames.contains("messages.readHistory"))
    }

    func testDisablingOneOnlineSwitchDoesNotOverrideTheOther() {
        GhostModeSettings.shared.set(.hideOnline, value: true)
        GhostModeSettings.shared.set(.automaticOffline, value: true)
        self.server.on("account.updateStatus", .result(Api.Bool.boolTrue))
        let manager = AccountPresenceManager(shouldKeepOnlinePresence: .single(true), network: self.network)
        let _ = self.fixture.wait(manager.isPerformingUpdate() |> take(1))
        GhostModeSettings.shared.set(.automaticOffline, value: false)
        let _ = self.fixture.wait(manager.isPerformingUpdate() |> take(1))
        self.server.flush()
        XCTAssertFalse(self.server.requests.isEmpty)
        XCTAssertTrue(self.server.requests.filter { $0.name == "account.updateStatus" }.allSatisfy { $0.payload == Api.functions.account.updateStatus(offline: .boolTrue).1.makeData() })
        GhostModeSettings.shared.set(.hideOnline, value: false)
        self.fixture.eventually { self.server.requests.last?.payload == Api.functions.account.updateStatus(offline: .boolFalse).1.makeData() }
        withExtendedLifetime(manager) {}
    }

    func testEnablingProtectionCancelsThePreviousPresenceRequest() {
        self.server.on("account.updateStatus", .hold)
        let manager = AccountPresenceManager(shouldKeepOnlinePresence: .single(true), network: self.network)
        XCTAssertTrue(self.server.waitForRequest("account.updateStatus"))
        let first = self.server.requests.first!.index
        GhostModeSettings.shared.set(.automaticOffline, value: true)
        self.fixture.eventually { self.server.requests.count > 1 }
        XCTAssertTrue(self.server.cancelled.contains(first))
        XCTAssertEqual(self.server.requests.last?.payload, Api.functions.account.updateStatus(offline: .boolTrue).1.makeData())
        withExtendedLifetime(manager) {}
    }

    func testAllSwitchesLeaveAccountSynchronizationRequestsRunning() {
        for key in GhostModeSettings.Key.allCases { GhostModeSettings.shared.set(key, value: true) }
        self.server.on("updates.getState", .result(StateSyncApi.state(pts: 100, date: self.baseDate, seq: 10)))
        let answered = Atomic(value: false)
        let disposable = self.network.request(Api.functions.updates.getState()).start(next: { _ in
            let _ = answered.swap(true)
        })
        defer { disposable.dispose() }
        XCTAssertTrue(self.server.waitForRequest("updates.getState"))
        self.fixture.eventually { answered.with { $0 } }
        XCTAssertEqual(self.server.requests.last?.payload, Api.functions.updates.getState().1.makeData())
    }

    func testProtectedReadAfterAccountRemovalKeepsNothingEvenWhenRetried() {
        final class Token {}
        GhostModeSettings.shared.set(.hideReadReceipts, value: true)
        self.network.closeForRemovedAccount()
        var token: Token? = Token()
        weak var weakToken = token
        let _ = (self.network.request(Api.functions.messages.readHistory(peer: .inputPeerSelf, maxId: 7)) |> retryRequest).startStandalone(next: { [token] _ in
            withExtendedLifetime(token) {}
        })
        token = nil
        XCTAssertNil(weakToken)
        XCTAssertFalse(self.server.requestNames.contains("messages.readHistory"))
    }

    func testReadBarrierCoversBothSynchronizationPathsAndLeavesFetchesRunning() {
        let names = ["messages.readHistory", "channels.readHistory", "messages.readEncryptedHistory", "messages.readDiscussion", "messages.readSavedHistory", "messages.readMessageContents", "channels.readMessageContents", "messages.readMentions", "messages.readReactions", "messages.readPollVotes"]
        for name in names { XCTAssertEqual(ghostModeReadRequestKind(name), false, name) }
        XCTAssertEqual(ghostModeReadRequestKind("stories.readStories"), true)
        XCTAssertEqual(ghostModeReadRequestKind("stories.incrementStoryViews"), true)
        for name in ["messages.getHistory", "messages.getReplies", "updates.getDifference", "stories.getPeerStories", "messages.sendMessage"] {
            XCTAssertNil(ghostModeReadRequestKind(name), name)
        }
    }
}
