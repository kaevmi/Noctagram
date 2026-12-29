import Foundation
import SwiftSignalKit

import SGRegDateScheme
import AccountContext
import SGSimpleSettings

public enum RegDateError {
    case generic
}

public func getRegDate(context: AccountContext, peerId: Int64) -> Signal<RegDate?, NoError> {
    // Keep previously cached dates readable without contacting a third-party service.
    guard let data = SGSimpleSettings.shared.regDateCache[String(peerId)],
          let date = try? JSONDecoder().decode(RegDate.self, from: data),
          date.validUntil == 0 || date.validUntil > Int64(Date().timeIntervalSince1970) else {
        return .single(nil)
    }
    return .single(date)
}
