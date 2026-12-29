import Foundation
internal import TelegramApi
import SGSimpleSettings
import MtProtoKit
import SwiftSignalKit

/// Pending reads made before enabling ghost mode wait for permission. Hidden reads created by the
/// UI are rejected at the same intent/handler points used by Ghostgram, so they are not replayed.
/// A request already handed to the transport may have reached the server and cannot be recalled.
func ghostModeSettingsSignal(settings: GhostModeSettings = .shared) -> Signal<GhostModeSettings.Snapshot, NoError> {
    return Signal { subscriber in
        let observer = NotificationCenter.default.addObserver(forName: GhostModeSettings.didChange, object: settings, queue: nil) { _ in
            subscriber.putNext(settings.snapshot)
        }
        subscriber.putNext(settings.snapshot)
        return ActionDisposable {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

func ghostModeReadPermission(stories: Bool, settings: GhostModeSettings = .shared) -> Signal<Void, NoError> {
    return ghostModeSettingsSignal(settings: settings)
    |> filter { value in
        return stories ? !value.hideStoryViews : !value.hideReadReceipts
    }
    |> take(1)
    |> map { _ in return Void() }
}

/// Match the account-removal gate's lifetime semantics: a waiting request fails once on removal;
/// later subscriptions (including retryRequest's) are refused without retaining the subscriber.
func ghostModeReadRequest<T>(stories: Bool, requestGate: NetworkRequestGate, perform: @escaping () -> Signal<T, MTRpcError>) -> Signal<T, MTRpcError> {
    return Signal { subscriber in
        guard !requestGate.closed else { return EmptyDisposable }
        return (combineLatest(ghostModeSettingsSignal(), requestGate.closedSignal)
        |> filter { value, closed in
            return closed || (stories ? !value.hideStoryViews : !value.hideReadReceipts)
        }
        |> take(1)
        |> mapToSignalPromotingError { _, closed -> Signal<T, MTRpcError> in
            if closed { return .fail(NetworkRequestGate.closedError) }
            return perform()
        }).start(next: { value in
            subscriber.putNext(value)
        }, error: { error in
            subscriber.putError(error)
        }, completed: {
            subscriber.putCompletion()
        })
    }
}

/// These methods acknowledge reading, rather than fetching content. Keep ordinary history/sync
/// requests running. Secret-content receipts are gated before their existing encrypted sender.
func ghostModeReadRequestKind(_ name: String) -> Bool? {
    switch name {
    case "stories.readStories", "stories.incrementStoryViews":
        return true
    case "messages.readHistory", "channels.readHistory", "messages.readEncryptedHistory",
         "messages.readDiscussion", "messages.readSavedHistory", "messages.readMessageContents",
         "channels.readMessageContents", "messages.readMentions", "messages.readReactions", "messages.readPollVotes":
        return false
    default:
        return nil
    }
}

func ghostModeSuppressesTyping(_ description: FunctionDescription) -> Bool {
    guard GhostModeSettings.shared.snapshot.hideTyping else { return false }
    if description.name == "messages.setEncryptedTyping" { return true }
    guard description.name == "messages.setTyping" else { return false }
    for (name, parameter) in description.parameters where name == "action" {
        if let action = parameter.value as? Api.SendMessageAction {
            switch action {
            case .speakingInGroupCallAction, .sendMessageStopDraftAction:
                return false
            default:
                return true
            }
        }
    }
    return true
}
