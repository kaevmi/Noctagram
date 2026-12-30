import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext
import SGSimpleSettings
import SGStrings

private struct GhostSettingsArguments {
    let setEnabled: (Bool) -> Void
    let toggleExpanded: () -> Void
    let openArchive: () -> Void
    let setChoice: (GhostModeSettings.Key, Bool) -> Void
}

private enum GhostSettingsEntry: ItemListNodeEntry {
    case master(enabled: Bool, expanded: Bool, title: String, disclosureLabel: String)
    case archive(title: String)
    case choice(index: Int, key: GhostModeSettings.Key, value: Bool, title: String)

    var section: ItemListSectionId {
        if case .archive = self { return 1 }
        return 0
    }
    var stableId: Int {
        switch self {
        case .master: return 0
        case .archive: return 10
        case let .choice(index, _, _, _): return index + 1
        }
    }

    static func < (lhs: GhostSettingsEntry, rhs: GhostSettingsEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! GhostSettingsArguments
        switch self {
        case let .master(enabled, expanded, title, disclosureLabel):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, icon: ghostModeIcon, title: title, value: enabled, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: arguments.setEnabled, disclosure: (expanded, disclosureLabel, arguments.toggleExpanded))
        case let .archive(title):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: "", sectionId: self.section, style: .blocks, action: arguments.openArchive)
        case let .choice(_, key, value, title):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { arguments.setChoice(key, $0) })
        }
    }
}

public func sgSettingsController(context: AccountContext) -> ViewController {
    GhostModeSettings.shared.prepareForEditing()
    // Expansion belongs to this screen, never to the shared privacy policy.
    let expanded = ValuePromise(false, ignoreRepeated: true)
    var isExpanded = false
    let changes = Signal<Void, NoError> { subscriber in
        subscriber.putNext(())
        let observer = NotificationCenter.default.addObserver(forName: GhostModeSettings.didChange, object: nil, queue: nil) { _ in
            subscriber.putNext(())
        }
        return ActionDisposable { NotificationCenter.default.removeObserver(observer) }
    }
    var openArchive: (() -> Void)?
    let arguments = GhostSettingsArguments(setEnabled: {
        GhostModeSettings.shared.setEnabled($0)
    }, toggleExpanded: {
        isExpanded.toggle()
        expanded.set(isExpanded)
    }, openArchive: {
        openArchive?()
    }, setChoice: {
        GhostModeSettings.shared.set($0, value: $1)
    })
    let signal = combineLatest(context.sharedContext.presentationData, expanded.get(), changes)
    |> deliverOnMainQueue
    |> map { presentationData, expanded, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let lang = presentationData.strings.baseLanguageCode
        let saved = GhostModeSettings.shared.selectedSnapshot
        let values = [saved.hideReadReceipts, saved.hideStoryViews, saved.hideOnline, saved.hideTyping, saved.automaticOffline]
        let names = ["HideReadReceipts", "HideStoryViews", "HideOnline", "HideTyping", "AutomaticOffline"]
        var entries: [GhostSettingsEntry] = [.master(enabled: GhostModeSettings.shared.isEnabled, expanded: expanded, title: i18n("Settings.Ghost.Header", lang), disclosureLabel: i18n(expanded ? "Settings.Ghost.Collapse" : "Settings.Ghost.Expand", lang))]
        if expanded {
            for (index, key) in GhostModeSettings.Key.allCases.enumerated() {
                entries.append(.choice(index: index, key: key, value: values[index], title: i18n("Settings.Ghost.\(names[index])", lang)))
            }
        }
        entries.append(.archive(title: i18n("Settings.MessageArchive.Title", lang)))
        let data = ItemListPresentationData(presentationData)
        let state = ItemListControllerState(presentationData: data, title: .text("Noctagram"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        return (state, (ItemListNodeState(presentationData: data, entries: entries, style: .blocks), arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    openArchive = { [weak controller] in
        let language = context.sharedContext.currentPresentationData.with { $0.strings.baseLanguageCode }
        controller?.present(noctagramMessageArchiveController(context: context, language: language), animated: true)
    }
    return controller
}

// Vector rendition of the approved concept: straight sides, vertical eyes, rounded tails,
// and a restrained violet glow. The tile remains legible in either presentation theme.
private let ghostModeIcon: UIImage = {
    return UIGraphicsImageRenderer(size: CGSize(width: 36.0, height: 36.0)).image { renderer in
        let context = renderer.cgContext
        UIColor(red: 0.10, green: 0.06, blue: 0.20, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 36, height: 36), cornerRadius: 9).fill()
        context.saveGState()
        context.translateBy(x: 8, y: 5)
        context.scaleBy(x: 0.057, y: 0.043)
        context.setShadow(offset: .zero, blur: 55, color: UIColor(red: 0.65, green: 0.40, blue: 1, alpha: 0.6).cgColor)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: 176))
        path.addCurve(to: CGPoint(x: 352, y: 176), controlPoint1: CGPoint(x: 0, y: -59), controlPoint2: CGPoint(x: 352, y: -59))
        path.addLine(to: CGPoint(x: 352, y: 476))
        path.addCurve(to: CGPoint(x: 298, y: 476), controlPoint1: CGPoint(x: 352, y: 513), controlPoint2: CGPoint(x: 298, y: 513))
        path.addLine(to: CGPoint(x: 298, y: 399))
        path.addCurve(to: CGPoint(x: 280, y: 399), controlPoint1: CGPoint(x: 298, y: 387), controlPoint2: CGPoint(x: 280, y: 387))
        path.addLine(to: CGPoint(x: 280, y: 552))
        path.addCurve(to: CGPoint(x: 224, y: 552), controlPoint1: CGPoint(x: 280, y: 589), controlPoint2: CGPoint(x: 224, y: 589))
        path.addLine(to: CGPoint(x: 224, y: 443))
        path.addCurve(to: CGPoint(x: 206, y: 443), controlPoint1: CGPoint(x: 224, y: 431), controlPoint2: CGPoint(x: 206, y: 431))
        path.addLine(to: CGPoint(x: 206, y: 614))
        path.addCurve(to: CGPoint(x: 150, y: 614), controlPoint1: CGPoint(x: 206, y: 651), controlPoint2: CGPoint(x: 150, y: 651))
        path.addLine(to: CGPoint(x: 150, y: 479))
        path.addCurve(to: CGPoint(x: 132, y: 479), controlPoint1: CGPoint(x: 150, y: 467), controlPoint2: CGPoint(x: 132, y: 467))
        path.addLine(to: CGPoint(x: 132, y: 552))
        path.addCurve(to: CGPoint(x: 76, y: 552), controlPoint1: CGPoint(x: 132, y: 589), controlPoint2: CGPoint(x: 76, y: 589))
        path.addLine(to: CGPoint(x: 76, y: 399))
        path.addCurve(to: CGPoint(x: 58, y: 399), controlPoint1: CGPoint(x: 76, y: 387), controlPoint2: CGPoint(x: 58, y: 387))
        path.addLine(to: CGPoint(x: 58, y: 476))
        path.addCurve(to: CGPoint(x: 0, y: 476), controlPoint1: CGPoint(x: 58, y: 513), controlPoint2: CGPoint(x: 0, y: 513))
        path.close()
        path.append(UIBezierPath(roundedRect: CGRect(x: 88, y: 134, width: 46, height: 132), cornerRadius: 23))
        path.append(UIBezierPath(roundedRect: CGRect(x: 216, y: 134, width: 46, height: 132), cornerRadius: 23))
        path.usesEvenOddFillRule = true
        UIColor.white.setFill()
        path.fill()
        for index in 0 ..< 4 {
            let dash = UIBezierPath(roundedRect: CGRect(x: 246 + index * 29, y: 637 - index * 29, width: 21, height: 10), cornerRadius: 5)
            dash.fill()
        }
        context.restoreGState()
    }
}()
