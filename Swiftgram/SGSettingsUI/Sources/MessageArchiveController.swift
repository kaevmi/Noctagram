import Foundation
import UIKit
import SwiftUI
import AVKit
import AccountContext
import TelegramCore
import SwiftSignalKit
import SGSimpleSettings
import SGStrings
import UniversalMediaPlayer
import TextFormat

public func noctagramMessageArchiveController(context: AccountContext, language: String, peerId: EnginePeer.Id? = nil, revision: ArchivedMessage? = nil) -> UIViewController {
    let dark = context.sharedContext.currentPresentationData.with { $0.theme.overallDarkAppearance }
    let controller = UIHostingController(rootView: MessageArchiveScreen(context: context, language: language, peerId: peerId, revision: revision))
    controller.overrideUserInterfaceStyle = dark ? .dark : .light
    return controller
}

private func archiveString(_ key: String, _ language: String) -> String {
    return i18n("Settings.MessageArchive.\(key)", language)
}

private extension ArchivedMessageKind {
    func title(_ language: String) -> String {
        switch self {
        case .deleted: return archiveString("Deleted", language)
        case .edited: return archiveString("Edited", language)
        case .disappearing: return archiveString("Disappearing", language)
        }
    }

    func setting(_ language: String) -> String {
        switch self {
        case .deleted: return archiveString("KeepDeleted", language)
        case .edited: return archiveString("KeepEdited", language)
        case .disappearing: return archiveString("KeepDisappearing", language)
        }
    }
}

private struct MessageArchiveScreen: View {
    @Environment(\.presentationMode) private var presentationMode
    let context: AccountContext
    let language: String
    let peerId: EnginePeer.Id?
    let revision: ArchivedMessage?

    var body: some View {
        NavigationView {
            Group {
                if let revision {
                    ArchiveMessageDetail(context: context, language: language, record: revision)
                } else {
                    ArchiveSettingsAndCategories(context: context, language: language, peerId: peerId)
                }
            }
            .navigationTitle(revision == nil ? archiveString("Title", language) : archiveString("RevisionHistory", language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(archiveString("Close", language)) { self.presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

private struct ArchiveSettingsAndCategories: View {
    let context: AccountContext
    let language: String
    let peerId: EnginePeer.Id?
    @State private var choices = MessageArchiveSettings.shared.snapshot
    @State private var confirmClear = false
    @State private var clearing = false

    var body: some View {
        List {
            if peerId == nil {
                Section {
                    ForEach(ArchivedMessageKind.allCases, id: \.self) { kind in
                        Toggle(kind.setting(language), isOn: Binding(get: {
                            self.choices[kind]
                        }, set: { value in
                            MessageArchiveSettings.shared.set(kind, enabled: value)
                            self.choices = MessageArchiveSettings.shared.snapshot
                        }))
                    }
                } footer: {
                    Text(archiveString("CaptureExplanation", language))
                }
            }
            Section {
                ForEach(ArchivedMessageKind.allCases, id: \.self) { kind in
                    NavigationLink(destination: ArchiveCategoryScreen(context: context, language: language, kind: kind, peerId: peerId)) {
                        Text(kind.title(language))
                    }
                }
            } header: {
                Text(archiveString("LocalCopies", language))
            } footer: {
                Text(archiveString("Limits", language))
            }
            Section {
                Button(role: .destructive) { self.confirmClear = true } label: {
                    Text(archiveString("Clear", language))
                }
                .disabled(clearing)
            }
        }
        .confirmationDialog(archiveString("Clear", language), isPresented: $confirmClear, titleVisibility: .visible) {
            Button(archiveString("Clear", language), role: .destructive) {
                self.clearing = true
                let _ = (context.engine.messages.clearArchivedMessages(peerId: peerId)
                |> deliverOnMainQueue).startStandalone(completed: {
                    self.clearing = false
                })
            }
        } message: {
            Text(archiveString(peerId == nil ? "ClearAccountPrompt" : "ClearChatPrompt", language))
        }
    }
}

private struct ArchiveCategoryScreen: View {
    let context: AccountContext
    let language: String
    let kind: ArchivedMessageKind
    let peerId: EnginePeer.Id?
    @State private var records: [ArchivedMessage] = []
    @State private var cursor: EngineMessage.Id?
    @State private var loaded = false
    @State private var loading = false

    var body: some View {
        List {
            if !loaded {
                ProgressView()
            } else if records.isEmpty {
                Text(archiveString("Empty", language)).foregroundStyle(.secondary)
            }
            ForEach(records, id: \.id) { record in
                NavigationLink(destination: ArchiveMessageDetail(context: context, language: language, record: record)
                    .navigationTitle(record.kind == .edited ? archiveString("RevisionHistory", language) : record.kind.title(language))
                    .navigationBarTitleDisplayMode(.inline)) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let chatName = record.chatName {
                            Text(chatName).font(.headline)
                        }
                        let version = record.versions.first
                        Text(version?.text.isEmpty == false ? (version?.text ?? "") : archiveString("Attachment", language))
                            .lineLimit(3)
                        if let version {
                            Text(Date(timeIntervalSince1970: TimeInterval(version.capturedAt)), style: .date)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if cursor != nil {
                Button(archiveString("More", language)) { self.loadPage() }.disabled(loading)
            }
        }
        .navigationTitle(kind.title(language))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if !loaded { self.loadPage() } }
        .refreshable {
            guard !self.loading else { return }
            self.records = []
            self.cursor = nil
            self.loadPage()
        }
    }

    private func loadPage() {
        guard !loading else { return }
        self.loading = true
        let _ = (context.engine.messages.archivedMessages(kind: kind, peerId: peerId, after: cursor)
        |> deliverOnMainQueue).startStandalone(next: { page in
            let seen = Set(self.records.map(\.id))
            self.records.append(contentsOf: page.entries.filter { !seen.contains($0.id) })
            self.cursor = page.next
            self.loaded = true
            self.loading = false
        })
    }
}

private struct ArchiveMessageDetail: View {
    let context: AccountContext
    let language: String
    let record: ArchivedMessage

    var body: some View {
        List {
            if let chatName = record.chatName {
                Text(chatName).font(.headline)
            }
            ForEach(Array(record.versions.enumerated()), id: \.offset) { _, version in
                Section {
                    if let authorName = version.authorName {
                        Text(authorName).font(.subheadline)
                    }
                    if !version.text.isEmpty {
                        ArchiveFormattedText(text: version.text, entities: version.entities)
                    }
                    ForEach(Array(version.attachments.enumerated()), id: \.offset) { _, attachment in
                        if attachment.isSaved {
                            NavigationLink(destination: ArchiveAttachmentView(context: context, language: language, attachment: attachment)) {
                                Text(attachment.name ?? archiveString("OpenAttachment", language))
                            }
                        } else {
                            VStack(alignment: .leading) {
                                if let name = attachment.name { Text(name) }
                                Text(archiveString("Unavailable", language)).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    VStack(alignment: .leading) {
                        Text(archiveString("LocalCopy", language))
                        Text(Date(timeIntervalSince1970: TimeInterval(version.editedAt ?? version.timestamp)), format: .dateTime.year().month().day().hour().minute())
                        if record.kind == .edited {
                            Text(archiveString("PreviousVersion", language))
                        }
                    }
                }
            }
        }
    }
}

private struct ArchiveFormattedText: View {
    let text: String
    let entities: [MessageTextEntity]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: UITraitCollection(preferredContentSizeCategory: self.contentSize))
        let size = font.pointSize
        let formatted = stringWithAppliedEntities(text, entities: entities, baseColor: .label, linkColor: .label, baseFont: font, linkFont: font, boldFont: .boldSystemFont(ofSize: size), italicFont: .italicSystemFont(ofSize: size), boldItalicFont: UIFont(descriptor: font.fontDescriptor.withSymbolicTraits([.traitBold, .traitItalic]) ?? font.fontDescriptor, size: size), fixedFont: .monospacedSystemFont(ofSize: size, weight: .regular), blockQuoteFont: font, external: true, message: nil)
        return Text(AttributedString(formatted))
            .environment(\.openURL, OpenURLAction { _ in .discarded })
            .fixedSize(horizontal: false, vertical: true)
    }

    private var contentSize: UIContentSizeCategory {
        switch dynamicTypeSize {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
}

private struct ArchiveAttachmentView: View {
    let context: AccountContext
    let language: String
    let attachment: ArchivedMessageAttachment
    @State private var playback: ArchivedMediaPlayback?
    @State private var image: UIImage?
    @State private var audioPlayer: MediaPlayer?
    @State private var videoPlayer: AVPlayer?
    @State private var load = MetaDisposable()
    @State private var loaded = false

    var body: some View {
        Group {
            if !loaded {
                ProgressView()
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel(archiveString("Photo", language))
            } else if let videoPlayer {
                VideoPlayer(player: videoPlayer)
            } else if let audioPlayer {
                VStack(spacing: 20) {
                    Button(archiveString("PlayPause", language)) { audioPlayer.togglePlayPause() }
                    Button(archiveString("Replay", language)) { audioPlayer.seek(timestamp: 0.0, play: true) }
                }
            } else {
                Text(archiveString("Unavailable", language))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(attachment.name ?? archiveString("Attachment", language))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { self.open() }
        .onDisappear {
            self.load.set(nil)
            self.audioPlayer?.pause()
            self.videoPlayer?.pause()
        }
    }

    private func open() {
        guard !loaded else { return }
        self.load.set((context.engine.messages.openArchivedMedia(attachment)
        |> map { playback -> (ArchivedMediaPlayback?, UIImage?) in
            let image: UIImage? = attachment.mimeType.hasPrefix("image/") ? playback.flatMap { UIImage(contentsOfFile: $0.path) } : nil
            return (playback, image)
        }
        |> deliverOnMainQueue).start(next: { playback, image in
            self.loaded = true
            self.playback = playback
            self.image = image
            guard let playback else { return }
            if attachment.mimeType.hasPrefix("video/") {
                let player = AVPlayer(url: URL(fileURLWithPath: playback.path))
                player.allowsExternalPlayback = false
                self.videoPlayer = player
            } else if attachment.mimeType.hasPrefix("audio/") || attachment.mimeType == "application/ogg" {
                self.audioPlayer = MediaPlayer(archivedAudio: playback, account: context.account, audioSessionManager: context.sharedContext.mediaManager.audioSession)
            }
        }))
    }
}
