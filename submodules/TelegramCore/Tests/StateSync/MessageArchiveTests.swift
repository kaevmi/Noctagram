import Foundation
import XCTest
import SwiftSignalKit
import Postbox
import TelegramApi
import SGSimpleSettings
@testable import TelegramCore

final class MessageArchiveTests: StateSyncTestCase {
    private func enable(_ kind: MessageArchiveKind) {
        let wasEnabled = MessageArchiveSettings.shared.snapshot[kind]
        MessageArchiveSettings.shared.set(kind, enabled: true)
        self.addTeardownBlock { MessageArchiveSettings.shared.set(kind, enabled: wasEnabled) }
    }

    private func archived(_ id: MessageId, _ kind: MessageArchiveKind, in fixture: StateSyncFixture? = nil) -> ArchivedMessage? {
        return (fixture ?? self.fixture).transaction { transaction in
            MessageArchive.message(transaction: transaction, id: id, kind: kind)
        } ?? nil
    }

    private func fixtureMedia(_ id: Int64) -> TelegramMediaFile {
        return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: id), partialReference: nil, resource: LocalFileMediaResource(fileId: id), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/mp4", size: nil, attributes: [.FileName(fileName: "fixture.mp4")], alternativeRepresentations: [])
    }

    func testRemoteDeleteKeepsOnlyTheArchiveCopyAndSurvivesCachePurgeAndReopen() throws {
        self.enable(.deleted)
        self.launchIdle()
        let peer = self.seedUserChat(601)
        let id = self.messageId(peer, 10)
        let older = self.messageId(peer, 9)
        let file = self.fixtureMedia(701)
        let bytes = Data("synthetic archived bytes".utf8)
        let mediaBox = self.fixture.postbox.mediaBox
        mediaBox.storeResourceData(file.resource.id, data: bytes, synchronous: true)
        self.fixture.storeMessage(peerId: peer, id: older.id, timestamp: self.baseDate, authorId: peer, text: "Older")
        let message = StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: self.baseDate + 1, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: peer, text: "Deleted", attributes: [ConsumablePersonalMentionMessageAttribute(consumed: false, pending: false)], media: [file])
        let counter = MessageCounterKey(peerId: peer, threadId: nil, kind: .mention)
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([message], location: .UpperHistoryBlock)
            transaction.resetMessageCounter(counter, holeUpperBound: id.id, count: 1, confirmed: true, answerMessageIds: [])
            transaction.fillMessageCounterHole(counter, range: 1 ... id.id, memberIds: [id.id], count: 1)
            XCTAssertEqual(transaction.getMessageCounterStats(counter)?.count, 1)
        }
        let holes = self.fixture.holes(peerId: peer)

        let update = StateSyncApi.updates([.updateDeleteMessages(.init(messages: [id.id], pts: 101, ptsCount: 1))], date: self.baseDate + 10, seq: 0)
        self.server.push(update)
        self.drainOperationQueue()
        self.server.push(update)
        self.drainOperationQueue()

        XCTAssertEqual(self.fixture.accountState()?.state?.pts, 101)
        XCTAssertNil(self.fixture.message(id))
        XCTAssertEqual(self.fixture.holes(peerId: peer), holes)
        self.fixture.transaction { transaction in
            XCTAssertEqual(transaction.getTopPeerMessageIndex(peerId: peer, namespace: Namespaces.Message.Cloud)?.id, older)
            XCTAssertFalse(transaction.getMessageCounterMembers(counter, from: id.id, limit: 10).contains(id.id))
            XCTAssertEqual(transaction.getMessageCounterStats(counter)?.count, 0)
            XCTAssertEqual(MessageArchive.page(transaction: transaction, kind: .deleted, peerId: peer, after: nil).entries.count, 1)
        }

        // Wait explicitly for the cache purge. A successful result here must come from the archive link.
        _ = self.fixture.wait(mediaBox.removeCachedResources([file.resource.id], force: true) |> filter { $0 == 1.0 })
        XCTAssertNil(mediaBox.completedResourceStoragePath(id: file.resource.id))

        self.isUpdating = nil
        self.notifications = nil
        self.significantUpdates = nil
        self.stateManager = nil
        let path = self.fixture.basePath
        XCTAssertTrue(self.fixture.close(removeFiles: false))
        self.fixture = try StateSyncFixture(name: "archive-reopen", profile: .notificationExtension, existingPath: path)
        let record = try XCTUnwrap(self.archived(id, .deleted))
        XCTAssertEqual(record.versions.first?.text, "Deleted")
        let attachment = try XCTUnwrap(record.versions.first?.attachments.first)
        XCTAssertTrue(attachment.isSaved)
        let playback = try XCTUnwrap(self.fixture.wait(MessageArchive.open(mediaBox: self.fixture.postbox.mediaBox, attachment: attachment)) ?? nil)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: playback.path)), bytes)
        XCTAssertNil(self.fixture.message(id))
    }

    func testEditsDeduplicateAndRetainTheThirtyMostRecentPreviousVersions() {
        let defaultsName = "archive-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let settings = MessageArchiveSettings(defaults: defaults)
        XCTAssertFalse(settings.snapshot.isEnabled)
        settings.set(.edited, enabled: true)
        XCTAssertFalse(settings.snapshot[.deleted])
        XCTAssertFalse(settings.snapshot[.disappearing])
        let snapshot = settings.snapshot

        let peer = self.seedUserChat(602)
        let id = self.messageId(peer, 99)
        let mediaBox = self.fixture.postbox.mediaBox
        let entities = [MessageTextEntity(range: 0 ..< 1, type: .Bold)]
        let start = self.baseDate
        self.fixture.transaction { transaction in
            for index in 0 ... 32 {
                var attributes: [MessageAttribute] = [TextEntitiesMessageAttribute(entities: entities)]
                if index > 0 {
                    attributes.append(EditedMessageAttribute(date: start + Int32(index), isHidden: false))
                }
                let message = StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: start, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: peer, text: "\(index)", attributes: attributes, media: [])
                MessageArchive.captureEdits(transaction: transaction, mediaBox: mediaBox, updates: [message, message], settings: snapshot)
                let _ = transaction.addMessages([message], location: .UpperHistoryBlock)
            }
        }

        let record = self.archived(id, .edited)
        XCTAssertEqual(record?.versions.count, 30)
        XCTAssertEqual(record?.versions.first?.text, "31")
        XCTAssertEqual(record?.versions.last?.text, "2")
        XCTAssertEqual(record?.versions.first?.entities, entities)
        XCTAssertEqual(self.fixture.message(id)?.text, "32")
        settings.set(.edited, enabled: false)
        XCTAssertFalse(settings.snapshot.isEnabled)
        XCTAssertNotNil(self.archived(id, .edited))
    }

    func testCloudViewOnceIsArchivedBeforeRemoteConsumptionExpiresIt() throws {
        self.enable(.disappearing)
        let peer = self.seedUserChat(605)
        let id = self.messageId(peer, 103)
        let mediaBox = self.fixture.postbox.mediaBox
        let resource = LocalFileMediaResource(fileId: 704)
        let bytes = Data("view-once attachment".utf8)
        mediaBox.storeResourceData(resource.id, data: bytes, synchronous: true)
        let representation = TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: 40, height: 40), resource: resource, progressiveSizes: [], immediateThumbnailData: nil)
        let photo = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: 704), representations: [representation], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
        let message = StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: self.baseDate, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: peer, text: "Caption", attributes: [AutoclearTimeoutMessageAttribute(timeout: viewOnceTimeout, countdownBeginTime: nil)], media: [photo])
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([message], location: .UpperHistoryBlock)
            markMessageContentAsConsumedRemotely(transaction: transaction, messageId: id, consumeDate: nil, mediaBox: mediaBox)
        }
        XCTAssertTrue(self.fixture.message(id)?.media.first is TelegramMediaExpiredContent)
        let attachment = try XCTUnwrap(self.archived(id, .disappearing)?.versions.first?.attachments.first)
        let playback = try XCTUnwrap(self.fixture.wait(MessageArchive.open(mediaBox: mediaBox, attachment: attachment)) ?? nil)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: playback.path)), bytes)
        XCTAssertTrue(self.server.requestNames.isEmpty)
    }

    func testMissingDisappearingMediaStaysUnavailableAndClearIsScopedToTheChat() {
        self.enable(.disappearing)
        let mediaBox = self.fixture.postbox.mediaBox
        let peers = [self.seedUserChat(603), self.seedUserChat(604)]
        let ids = peers.map { self.messageId($0, 100) }
        let file = self.fixtureMedia(702)
        let timestamp = self.baseDate
        self.fixture.transaction { transaction in
            for id in ids {
                let message = StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: 7, timestamp: timestamp, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: id.peerId, text: "", attributes: [AutoclearTimeoutMessageAttribute(timeout: viewOnceTimeout, countdownBeginTime: nil)], media: [file])
                let _ = transaction.addMessages([message], location: .Random)
                if let original = transaction.getMessage(id) {
                    MessageArchive.captureExpiry(transaction: transaction, mediaBox: mediaBox, message: original)
                }
                transaction.deleteMessages([id], forEachMedia: nil)
            }
        }
        XCTAssertEqual(self.archived(ids[0], .disappearing)?.versions.first?.attachments.first?.isSaved, false)
        XCTAssertEqual(self.archived(ids[0], .disappearing)?.threadId, 7)
        XCTAssertNil(self.archived(ids[0], .deleted))

        self.fixture.transaction { transaction in
            MessageArchive.clear(transaction: transaction, mediaBox: mediaBox, peerId: peers[0])
        }
        XCTAssertNil(self.archived(ids[0], .disappearing))
        XCTAssertNotNil(self.archived(ids[1], .disappearing))
    }

    func testIdenticalMessageIdsInDifferentAccountsHaveIndependentArchives() throws {
        self.enable(.deleted)
        let other = try StateSyncFixture(name: "archive-other-account", profile: .notificationExtension)
        defer { XCTAssertTrue(other.close()) }
        let peer = self.seedUserChat(606)
        other.seedPeers([StateSyncFixture.makeUser(id: peer, accessHash: 1, firstName: "Other")])
        other.seedChat(peerId: peer)
        let id = self.messageId(peer, 104)
        for (fixture, text) in [(self.fixture!, "First account"), (other, "Second account")] {
            fixture.storeMessage(peerId: peer, id: id.id, timestamp: self.baseDate, authorId: peer, text: text)
            let mediaBox = fixture.postbox.mediaBox
            fixture.transaction { transaction in
                MessageArchive.captureDeletes(transaction: transaction, mediaBox: mediaBox, ids: [id])
                transaction.deleteMessages([id], forEachMedia: nil)
            }
        }

        XCTAssertEqual(self.archived(id, .deleted)?.versions.first?.text, "First account")
        XCTAssertEqual(self.archived(id, .deleted, in: other)?.versions.first?.text, "Second account")
        let mediaBox = self.fixture.postbox.mediaBox
        self.fixture.transaction { transaction in
            MessageArchive.clear(transaction: transaction, mediaBox: mediaBox, peerId: nil)
        }
        XCTAssertNil(self.archived(id, .deleted))
        XCTAssertEqual(self.archived(id, .deleted, in: other)?.versions.first?.text, "Second account")
    }
}
