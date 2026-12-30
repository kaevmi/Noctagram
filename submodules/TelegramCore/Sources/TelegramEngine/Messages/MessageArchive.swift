import Foundation
import Darwin
import Postbox
import SGSimpleSettings
import SwiftSignalKit

public typealias ArchivedMessageKind = MessageArchiveKind

public struct ArchivedMessageAttachment: Codable, Equatable {
    public let name: String?
    public let mimeType: String
    fileprivate let identity: String
    fileprivate var file: UUID?
    fileprivate var byteCount: Int64 = 0

    public var isSaved: Bool {
        return self.file != nil
    }
}

public struct ArchivedMessageVersion: Codable {
    public let timestamp: Int32
    public let editedAt: Int32?
    public let capturedAt: Int32
    public let authorId: EnginePeer.Id?
    public let authorName: String?
    public let isIncoming: Bool
    public let text: String
    public let entities: [MessageTextEntity]
    public fileprivate(set) var attachments: [ArchivedMessageAttachment]
}

public struct ArchivedMessage: Codable {
    public let id: EngineMessage.Id
    public let threadId: Int64?
    public let chatName: String?
    public let kind: ArchivedMessageKind
    public fileprivate(set) var versions: [ArchivedMessageVersion]
}

public struct ArchivedMessagePage {
    public let entries: [ArchivedMessage]
    public let next: EngineMessage.Id?
}

/// Keeps an account-local playback copy alive while the viewer is open.
public final class ArchivedMediaPlayback {
    private let lease: MediaBoxPlaintextLease
    public var path: String { self.lease.path }

    fileprivate init(lease: MediaBoxPlaintextLease) {
        self.lease = lease
    }
}

private struct MessageArchiveUsage: Codable {
    var bytes: Int64 = 0
    var entries: [Int] = [0, 0, 0]
    var generation: UUID?
}

enum MessageArchive {
    static let maxVersions = 30
    static let maxEntriesPerKind = 2000
    static let maxFileBytes: Int64 = 100 * 1024 * 1024
    static let maxTotalBytes: Int64 = 1024 * 1024 * 1024

    private static let usageKey = ValueBoxKey("noctagram.messageArchive.usage.v1")
    private static let playbackQueue = Queue(name: "Noctagram.ArchivePlayback")
    private static let fileMarker = PreferencesEntry(data: Data([1]))

    private static func fileKey(_ file: UUID) -> ValueBoxKey {
        return ValueBoxKey("noctagram.messageArchive.file.\(file.uuidString)")
    }

    private static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(value)
    }

    private static func decodeRecord(_ entry: OrderedItemListEntry?) -> ArchivedMessage? {
        guard let data = entry?.contents.data else { return nil }
        return try? PropertyListDecoder().decode(ArchivedMessage.self, from: data)
    }

    private static func collection(_ kind: ArchivedMessageKind) -> Int32 {
        return 0x4e410100 + Int32(kind.rawValue)
    }

    private static func key(_ id: MessageId) -> MemoryBuffer {
        let buffer = WriteBuffer()
        id.encodeToBuffer(buffer)
        return buffer
    }

    private static func id(_ buffer: MemoryBuffer) -> MessageId {
        return MessageId(ReadBuffer(memoryBufferNoCopy: buffer))
    }

    private static func usage(_ transaction: Transaction) -> MessageArchiveUsage {
        guard let data = transaction.getLatestPreferencesEntry(key: self.usageKey)?.data else { return MessageArchiveUsage() }
        return (try? PropertyListDecoder().decode(MessageArchiveUsage.self, from: data)) ?? MessageArchiveUsage()
    }

    private static func directory(_ mediaBox: MediaBox) -> URL {
        return URL(fileURLWithPath: mediaBox.basePath, isDirectory: true)
            .deletingLastPathComponent().appendingPathComponent("noctagram-message-archive-v1", isDirectory: true)
    }

    private static func prepareDirectory(_ mediaBox: MediaBox) throws -> URL {
        var url = self.directory(mediaBox)
        #if os(iOS)
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #endif
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: attributes)
        }
        if try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
        mediaBox.protect(directory: url.path)
        return url
    }

    private struct AttachmentSource {
        var attachment: ArchivedMessageAttachment
        let resources: [MediaResourceId]
    }

    private static func attachmentSources(_ media: [Media]) -> [AttachmentSource] {
        return media.compactMap { media in
            if let file = media as? TelegramMediaFile {
                let mimeType = file.isVoice ? "audio/ogg" : (file.isInstantVideo ? "video/mp4" : file.mimeType.lowercased())
                return AttachmentSource(
                    attachment: ArchivedMessageAttachment(name: file.fileName, mimeType: mimeType, identity: file.fileId.description),
                    resources: [file.resource.id]
                )
            }
            if let image = media as? TelegramMediaImage {
                return AttachmentSource(
                    attachment: ArchivedMessageAttachment(name: nil, mimeType: "image/jpeg", identity: image.imageId.description),
                    resources: image.representations.sorted { $0.dimensions.width > $1.dimensions.width }.map { $0.resource.id }
                )
            }
            if media is TelegramMediaWebpage || media is TelegramMediaAction {
                return nil
            }
            return AttachmentSource(
                attachment: ArchivedMessageAttachment(name: nil, mimeType: "application/octet-stream", identity: media.id?.description ?? String(describing: type(of: media))),
                resources: []
            )
        }
    }

    private static func editDate(_ attributes: [MessageAttribute]) -> Int32? {
        return attributes.lazy.compactMap { ($0 as? EditedMessageAttribute)?.date }.first
    }

    private static func entities(_ attributes: [MessageAttribute]) -> [MessageTextEntity] {
        return attributes.lazy.compactMap { ($0 as? TextEntitiesMessageAttribute)?.entities }.first ?? []
    }

    static func isDisappearing(_ message: Message) -> Bool {
        return message.attributes.contains { $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute }
    }

    static func captureDeletes(transaction: Transaction, mediaBox: MediaBox, ids: [MessageId], settings: MessageArchiveSettings.Snapshot = MessageArchiveSettings.shared.snapshot) {
        guard settings[.deleted] || settings[.disappearing] else {
            return
        }
        for id in ids where id.namespace == Namespaces.Message.Cloud {
            guard let message = transaction.getMessage(id) else {
                continue
            }
            let kind: ArchivedMessageKind = self.isDisappearing(message) ? .disappearing : .deleted
            if settings[kind] {
                self.capture(transaction: transaction, mediaBox: mediaBox, message: message, kind: kind)
            }
        }
    }

    static func captureExpiry(transaction: Transaction, mediaBox: MediaBox, message: Message, settings: MessageArchiveSettings.Snapshot = MessageArchiveSettings.shared.snapshot) {
        if settings[.disappearing], self.isDisappearing(message) {
            self.capture(transaction: transaction, mediaBox: mediaBox, message: message, kind: .disappearing)
        }
    }

    static func captureEdits(transaction: Transaction, mediaBox: MediaBox, updates: [StoreMessage], settings: MessageArchiveSettings.Snapshot = MessageArchiveSettings.shared.snapshot) {
        guard settings[.edited] || settings[.disappearing] else {
            return
        }
        for updated in updates {
            if case let .Id(id) = updated.id, let previous = transaction.getMessage(id) {
                self.captureReplacement(transaction: transaction, mediaBox: mediaBox, previous: previous, updated: updated, settings: settings)
            }
        }
    }

    static func captureReplacement(transaction: Transaction, mediaBox: MediaBox, previous: Message, updated: StoreMessage, authoritativeEdit: Bool = false, settings: MessageArchiveSettings.Snapshot = MessageArchiveSettings.shared.snapshot) {
        if updated.media.contains(where: { $0 is TelegramMediaExpiredContent }) {
            self.captureExpiry(transaction: transaction, mediaBox: mediaBox, message: previous, settings: settings)
            return
        }
        guard settings[.edited], !self.isDisappearing(previous) else { return }
        if let date = self.editDate(updated.attributes) {
            guard date >= (self.editDate(previous.attributes) ?? previous.timestamp) else { return }
        } else if !authoritativeEdit {
            return
        }
        let oldMedia = self.attachmentSources(previous.media).map { $0.attachment.identity }
        let newMedia = self.attachmentSources(updated.media).map { $0.attachment.identity }
        guard previous.text != updated.text || self.entities(previous.attributes) != self.entities(updated.attributes) || oldMedia != newMedia else {
            return
        }
        self.capture(transaction: transaction, mediaBox: mediaBox, message: previous, kind: .edited)
    }

    @discardableResult
    private static func link(source: String, to destination: URL, maxBytes: Int64) -> Int64? {
        var info = stat()
        guard lstat(source, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= maxBytes else {
            return nil
        }
        guard Darwin.link(source, destination.path) == 0 else {
            return nil
        }
        var linkedInfo = stat()
        guard lstat(destination.path, &linkedInfo) == 0, linkedInfo.st_ino == info.st_ino,
              linkedInfo.st_dev == info.st_dev, linkedInfo.st_size == info.st_size else {
            unlink(destination.path)
            return nil
        }
        return info.st_size
    }

    private static func evictFiles(_ attachments: [ArchivedMessageAttachment], directory: URL, transaction: Transaction, usage: inout MessageArchiveUsage) {
        let files = attachments.compactMap(\.file)
        guard !files.isEmpty else { return }
        usage.bytes = max(0, usage.bytes - attachments.reduce(0) { $0 + $1.byteCount })
        for file in files {
            transaction.setPreferencesEntry(key: self.fileKey(file), value: nil)
        }
        transaction.afterCommit {
            for file in files {
                unlink(directory.appendingPathComponent(file.uuidString).path)
            }
        }
    }

    private static func capture(transaction: Transaction, mediaBox: MediaBox, message: Message, kind: ArchivedMessageKind) {
        guard message.id.namespace == Namespaces.Message.Cloud,
              message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              !message.flags.contains(.Failed), !message.flags.contains(.Unsent),
              !message.media.contains(where: { $0 is TelegramMediaAction || $0 is TelegramMediaExpiredContent }) else {
            return
        }
        let sources = self.attachmentSources(message.media)
        guard !message.text.isEmpty || !sources.isEmpty else {
            return
        }

        let collection = self.collection(kind)
        let key = self.key(message.id)
        let existing = self.decodeRecord(transaction.getOrderedItemListItem(collectionId: collection, itemId: key))
        var usage = self.usage(transaction)
        guard existing != nil || usage.entries[kind.rawValue] < self.maxEntriesPerKind else { return }

        let peer = message.peers[message.id.peerId]
        var record = existing ?? ArchivedMessage(id: message.id, threadId: message.threadId, chatName: peer?.debugDisplayTitle, kind: kind, versions: [])
        let editDate = self.editDate(message.attributes)
        let entities = self.entities(message.attributes)
        let identities = sources.map { $0.attachment.identity }
        let existingIndex = record.versions.firstIndex { version in
            version.editedAt == editDate && version.text == message.text && version.entities == entities && version.attachments.map(\.identity) == identities
        }
        if kind != .edited, !record.versions.isEmpty, existingIndex == nil {
            return
        }
        var attachments = existingIndex.map { record.versions[$0].attachments } ?? sources.map(\.attachment)
        var newFiles: [(id: UUID, url: URL)] = []
        var directory: URL?
        for (index, source) in sources.enumerated() where attachments[index].file == nil {
            let available = min(self.maxFileBytes, self.maxTotalBytes - usage.bytes)
            guard available > 0 else { break }
            let file = UUID()
            for resource in source.resources {
                guard let path = mediaBox.completedResourceStoragePath(id: resource) else { continue }
                if directory == nil {
                    directory = try? self.prepareDirectory(mediaBox)
                }
                guard let directory else { break }
                let destination = directory.appendingPathComponent(file.uuidString)
                guard let size = self.link(source: path, to: destination, maxBytes: available) else { continue }
                attachments[index].file = file
                attachments[index].byteCount = size
                usage.bytes += size
                newFiles.append((file, destination))
                break
            }
        }
        if let existingIndex {
            guard !newFiles.isEmpty else { return }
            record.versions[existingIndex].attachments = attachments
        } else {
            record.versions.insert(ArchivedMessageVersion(timestamp: message.timestamp, editedAt: editDate, capturedAt: Int32(clamping: Int64(Date().timeIntervalSince1970)), authorId: message.author?.id, authorName: message.author?.debugDisplayTitle, isIncoming: message.flags.contains(.Incoming), text: message.text, entities: entities, attachments: attachments), at: 0)
        }

        let removed = record.versions.dropFirst(self.maxVersions).flatMap(\.attachments)
        record.versions = Array(record.versions.prefix(self.maxVersions))
        if existing == nil {
            usage.entries[kind.rawValue] += 1
        }
        let releasedBytes = removed.reduce(Int64(0)) { $0 + $1.byteCount }
        var committedUsage = usage
        committedUsage.bytes = max(0, usage.bytes - releasedBytes)

        guard let data = self.encode(record), let usageData = self.encode(committedUsage) else {
            for file in newFiles { unlink(file.url.path) }
            return
        }
        let entry = CodableEntry(data: data)
        self.evictFiles(removed, directory: self.directory(mediaBox), transaction: transaction, usage: &usage)
        for file in newFiles {
            transaction.setPreferencesEntry(key: self.fileKey(file.id), value: self.fileMarker)
        }
        transaction.setPreferencesEntry(key: self.usageKey, value: PreferencesEntry(data: usageData))
        if existingIndex != nil {
            transaction.updateOrderedItemListItem(collectionId: collection, itemId: key, item: entry)
        } else {
            transaction.addOrMoveToFirstPositionOrderedItemListItem(collectionId: collection, item: OrderedItemListEntry(id: key, contents: entry), removeTailIfCountExceeds: nil)
        }
    }

    static func message(transaction: Transaction, id: EngineMessage.Id, kind: ArchivedMessageKind) -> ArchivedMessage? {
        return self.decodeRecord(transaction.getOrderedItemListItem(collectionId: self.collection(kind), itemId: self.key(id)))
    }

    static func page(transaction: Transaction, kind: ArchivedMessageKind, peerId: EnginePeer.Id?, after: EngineMessage.Id?) -> ArchivedMessagePage {
        let ids = transaction.getOrderedListItemIds(collectionId: self.collection(kind)).lazy.map { self.id($0) }
        let matching = Array(ids.filter { peerId == nil || $0.peerId == peerId })
        let start = after.flatMap { matching.firstIndex(of: $0).map { $0 + 1 } } ?? 0
        let page = matching.dropFirst(start).prefix(40)
        let entries = page.compactMap { self.message(transaction: transaction, id: $0, kind: kind) }
        return ArchivedMessagePage(entries: entries, next: start + page.count < matching.count ? page.last : nil)
    }

    static func clear(transaction: Transaction, mediaBox: MediaBox, peerId: EnginePeer.Id?) {
        var usage = self.usage(transaction)
        usage.generation = UUID()
        let directory = self.directory(mediaBox)
        for kind in ArchivedMessageKind.allCases {
            let collection = self.collection(kind)
            var retained: [OrderedItemListEntry] = []
            var attachments: [ArchivedMessageAttachment] = []
            let entries = transaction.getOrderedListItems(collectionId: collection)
            for entry in entries {
                if let peerId, self.id(entry.id).peerId != peerId {
                    retained.append(entry)
                } else {
                    attachments.append(contentsOf: self.decodeRecord(entry)?.versions.flatMap(\.attachments) ?? [])
                }
            }
            self.evictFiles(attachments, directory: directory, transaction: transaction, usage: &usage)
            if retained.count != entries.count {
                transaction.replaceOrderedItemListItems(collectionId: collection, items: retained)
            }
            usage.entries[kind.rawValue] = retained.count
        }
        if let data = self.encode(usage) {
            transaction.setPreferencesEntry(key: self.usageKey, value: PreferencesEntry(data: data))
        }
    }

    /// Reclaims links left by a process that died before committing. Directory enumeration is
    /// outside Postbox. The ownership check waits for any other writer, including the extension.
    static func reconcileFiles(postbox: Postbox) -> Signal<Void, NoError> {
        let directory = self.directory(postbox.mediaBox)
        return Signal<[UUID], NoError> { subscriber in
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            subscriber.putNext(files.compactMap { UUID(uuidString: $0) })
            subscriber.putCompletion()
            return EmptyDisposable
        }
        |> runOn(self.playbackQueue)
        |> mapToSignal { files -> Signal<Void, NoError> in
            guard !files.isEmpty else { return .single(()) }
            return postbox.transaction { transaction in
                let remaining = files.filter { transaction.getLatestPreferencesEntry(key: self.fileKey($0)) == nil }
                transaction.afterCommit {
                    self.playbackQueue.async {
                        for file in remaining {
                            unlink(directory.appendingPathComponent(file.uuidString).path)
                        }
                    }
                }
            }
        }
    }

    /// Observes downloads already initiated by the normal viewer. A clear invalidates in-flight
    /// observations, including when the server expired the original before the download finished.
    static func observeViewer(postbox: Postbox, id: EngineMessage.Id) -> Signal<Never, NoError> {
        guard id.peerId.namespace != Namespaces.Peer.SecretChat, MessageArchiveSettings.shared.snapshot[.disappearing] else {
            return .complete()
        }
        let mediaBox = postbox.mediaBox
        return postbox.transaction { transaction -> (Message, UUID?)? in
            guard let message = transaction.getMessage(id), message.hasMediaViewTimer,
                  MessageArchiveSettings.shared.snapshot[.disappearing] else {
                return nil
            }
            self.capture(transaction: transaction, mediaBox: mediaBox, message: message, kind: .disappearing)
            return (message, self.usage(transaction).generation)
        }
        |> mapToSignal { value -> Signal<Never, NoError> in
            guard let (message, generation) = value else { return .complete() }
            let resources = Set(self.attachmentSources(message.media).compactMap { $0.resources.first })
            let completions: [Signal<Void, NoError>] = resources.map { resource in
                return mediaBox.resourceData(id: resource, option: .complete(waitUntilFetchStatus: false))
                |> filter { $0.complete }
                |> take(1)
                |> mapToSignal { _ -> Signal<Void, NoError> in
                    return postbox.transaction { transaction in
                        guard MessageArchiveSettings.shared.snapshot[.disappearing],
                              self.usage(transaction).generation == generation else { return }
                        self.capture(transaction: transaction, mediaBox: mediaBox, message: message, kind: .disappearing)
                    }
                }
            }
            return combineLatest(completions) |> ignoreValues
        }
    }

    static func open(mediaBox: MediaBox, attachment: ArchivedMessageAttachment) -> Signal<ArchivedMediaPlayback?, NoError> {
        guard let file = attachment.file else { return .single(nil) }
        return Signal { subscriber in
            let directory = self.directory(mediaBox)
            mediaBox.protect(directory: directory.path)
            let proposedExtension = attachment.name.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
            let ext: String
            if !proposedExtension.isEmpty, proposedExtension.count <= 8,
               proposedExtension.utf8.allSatisfy({ (97 ... 122).contains($0) || (48 ... 57).contains($0) }) {
                ext = proposedExtension
            } else {
                switch attachment.mimeType {
                case "image/jpeg": ext = "jpg"
                case "image/png": ext = "png"
                case "audio/ogg", "audio/opus": ext = "ogg"
                case "audio/mpeg": ext = "mp3"
                case "audio/mp4": ext = "m4a"
                case "video/quicktime": ext = "mov"
                default: ext = "mp4"
                }
            }
            let lease = MediaBoxContent.lease(path: directory.appendingPathComponent(file.uuidString).path, fileName: "attachment.\(ext)")
            subscriber.putNext(lease.map(ArchivedMediaPlayback.init(lease:)))
            subscriber.putCompletion()
            return EmptyDisposable
        }
        |> runOn(self.playbackQueue)
    }
}

public extension TelegramEngine.Messages {
    func observeDisappearingMediaForArchive(id: EngineMessage.Id) -> Signal<Never, NoError> {
        return MessageArchive.observeViewer(postbox: self.account.postbox, id: id)
    }

    func archivedMessages(kind: ArchivedMessageKind, peerId: EnginePeer.Id? = nil, after: EngineMessage.Id? = nil) -> Signal<ArchivedMessagePage, NoError> {
        let postbox = self.account.postbox
        let page = postbox.transaction { transaction in
            MessageArchive.page(transaction: transaction, kind: kind, peerId: peerId, after: after)
        }
        if after == nil {
            return MessageArchive.reconcileFiles(postbox: postbox) |> mapToSignal { _ in page }
        }
        return page
    }

    func archivedMessage(id: EngineMessage.Id, kind: ArchivedMessageKind) -> Signal<ArchivedMessage?, NoError> {
        return self.account.postbox.transaction { transaction in
            MessageArchive.message(transaction: transaction, id: id, kind: kind)
        }
    }

    func clearArchivedMessages(peerId: EnginePeer.Id? = nil) -> Signal<Void, NoError> {
        let postbox = self.account.postbox
        return (postbox.transaction { transaction in
            MessageArchive.clear(transaction: transaction, mediaBox: postbox.mediaBox, peerId: peerId)
        }) |> mapToSignal { _ in MessageArchive.reconcileFiles(postbox: postbox) }
    }

    func openArchivedMedia(_ attachment: ArchivedMessageAttachment) -> Signal<ArchivedMediaPlayback?, NoError> {
        return MessageArchive.open(mediaBox: self.account.postbox.mediaBox, attachment: attachment)
    }
}
