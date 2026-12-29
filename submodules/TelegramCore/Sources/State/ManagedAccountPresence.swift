import Foundation
import SGSimpleSettings
internal import TelegramApi
import Postbox
import SwiftSignalKit
import MtProtoKit

private typealias SignalKitTimer = SwiftSignalKit.Timer


private final class AccountPresenceManagerImpl {
    private let queue: Queue
    private let network: Network
    let isPerformingUpdate = ValuePromise<Bool>(false, ignoreRepeated: true)
    
    private var shouldKeepOnlinePresenceDisposable: Disposable?
    private let currentRequestDisposable = MetaDisposable()
    private var onlineTimer: SignalKitTimer?
    
    private var wasOnline: Bool = false
    private var requestedOnline: Bool = false
    private var settingsDisposable: Disposable?
    private var connectionDisposable: Disposable?
    
    init(queue: Queue, shouldKeepOnlinePresence: Signal<Bool, NoError>, network: Network) {
        self.queue = queue
        self.network = network
        
        self.shouldKeepOnlinePresenceDisposable = (shouldKeepOnlinePresence
        |> distinctUntilChanged
        |> deliverOn(self.queue)).start(next: { [weak self] value in
            guard let `self` = self else {
                return
            }
            let enteredForeground = value && !self.requestedOnline
            self.requestedOnline = value
            self.applyRequestedPresence(forceOffline: enteredForeground && GhostModeSettings.shared.snapshot.automaticOffline)
        })
        // Observe on the presence queue, as in AyuGram iOS / Ghostgram's resolved presence signal.
        // Persisted settings are consulted by the very first upstream emission above.
        self.settingsDisposable = (ghostModeSettingsSignal()
        |> distinctUntilChanged
        |> deliverOn(self.queue)).start(next: { [weak self] _ in
            guard let self else { return }
            self.applyRequestedPresence(forceOffline: GhostModeSettings.shared.snapshot.suppressOnline)
        })
        self.connectionDisposable = (network.connectionStatus
        |> map { status -> Bool in
            if case .online = status { return true }
            return false
        }
        |> distinctUntilChanged
        |> deliverOn(self.queue)).start(next: { [weak self] connected in
            guard let self, connected, GhostModeSettings.shared.snapshot.automaticOffline else { return }
            self.applyRequestedPresence(forceOffline: true)
        })
    }
    
    deinit {
        assert(self.queue.isCurrent())
        self.shouldKeepOnlinePresenceDisposable?.dispose()
        self.settingsDisposable?.dispose()
        self.connectionDisposable?.dispose()
        self.currentRequestDisposable.dispose()
        self.onlineTimer?.invalidate()
    }
    
    private func applyRequestedPresence(forceOffline: Bool) {
        let online = self.requestedOnline && !GhostModeSettings.shared.snapshot.suppressOnline
        if self.wasOnline != online || (forceOffline && !online) {
            self.wasOnline = online
            self.updatePresence(online)
        }
    }

    private func updatePresence(_ requestedOnline: Bool) {
        // A timer or a queued foreground callback must re-read the switch before sending.
        // Network.request checks again at subscription, before handing anything to the transport.
        let isOnline = requestedOnline && !GhostModeSettings.shared.snapshot.suppressOnline
        // Cancel the previous online request before starting the replacement offline request.
        self.currentRequestDisposable.set(nil)
        let request: Signal<Api.Bool, MTRpcError>
        if isOnline {
            let timer = SignalKitTimer(timeout: 30.0, repeat: false, completion: { [weak self] in
                guard let strongSelf = self else {
                    return
                }
                strongSelf.updatePresence(true)
            }, queue: self.queue)
            self.onlineTimer = timer
            timer.start()
            request = self.network.request(Api.functions.account.updateStatus(offline: .boolFalse))
        } else {
            self.onlineTimer?.invalidate()
            self.onlineTimer = nil
            request = self.network.request(Api.functions.account.updateStatus(offline: .boolTrue))
        }
        self.isPerformingUpdate.set(true)
        self.currentRequestDisposable.set((request
        |> `catch` { _ -> Signal<Api.Bool, NoError> in
            return .single(.boolFalse)
        }
        |> deliverOn(self.queue)).start(completed: { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isPerformingUpdate.set(false)
        }))
    }
}

final class AccountPresenceManager {
    private let queue = Queue()
    private let impl: QueueLocalObject<AccountPresenceManagerImpl>
    
    init(shouldKeepOnlinePresence: Signal<Bool, NoError>, network: Network) {
        let queue = self.queue
        self.impl = QueueLocalObject(queue: self.queue, generate: {
            return AccountPresenceManagerImpl(queue: queue, shouldKeepOnlinePresence: shouldKeepOnlinePresence, network: network)
        })
    }
    
    func isPerformingUpdate() -> Signal<Bool, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.isPerformingUpdate.get().start(next: { value in
                    subscriber.putNext(value)
                }))
            }
            return disposable
        }
    }
}
