import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext

public struct PawlyGramClipsSettings: Equatable {
    public var shuffle = false
    public var showLikes = true
    public var showComments = true
    public var showCounts = true
    public var preload = true
    public var holdToSpeed = true

    private static func key(_ context: AccountContext) -> String {
        return "PawlyGram.Clips.preferences." + String(describing: context.account.id)
    }

    public init(context: AccountContext) {
        let saved = UserDefaults.standard.dictionary(forKey: Self.key(context)) ?? [:]
        for option in ClipsOption.allCases {
            if let value = saved[option.rawValue] as? Bool {
                self[keyPath: option.path] = value
            }
        }
    }

    fileprivate func save(context: AccountContext) {
        var values: [String: Bool] = [:]
        for option in ClipsOption.allCases {
            values[option.rawValue] = self[keyPath: option.path]
        }
        UserDefaults.standard.set(values, forKey: Self.key(context))
    }

    public static let channel = "https://t.me/pawlygram"

    public static func title(_ language: String) -> String {
        return language.lowercased().hasPrefix("ru") ? "Настройки клипов" : "Clips Settings"
    }
}

private enum ClipsOption: String, CaseIterable {
    case shuffle, likes, comments, counts, preload, speed

    var path: WritableKeyPath<PawlyGramClipsSettings, Bool> {
        switch self {
        case .shuffle: return \.shuffle
        case .likes: return \.showLikes
        case .comments: return \.showComments
        case .counts: return \.showCounts
        case .preload: return \.preload
        case .speed: return \.holdToSpeed
        }
    }
}

private struct ClipsSettingsEntry: ItemListNodeEntry {
    enum Content: Equatable {
        case header(String)
        case toggle(ClipsOption, String, Bool)
        case footer(String)
    }

    let stableId: Int32
    let section: ItemListSectionId
    let content: Content

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.stableId < rhs.stableId }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch content {
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: section)
        case let .toggle(option, title, enabled):
            let update = arguments as! (ClipsOption, Bool) -> Void
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: enabled, sectionId: section, style: .blocks, updated: { value in
                update(option, value)
            })
        case let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        }
    }
}

public func pawlyGramClipsSettingsController(context: AccountContext) -> ViewController {
    var current = PawlyGramClipsSettings(context: context)
    let changes = ValuePromise(current, ignoreRepeated: true)
    let update: (ClipsOption, Bool) -> Void = { option, value in
        current[keyPath: option.path] = value
        current.save(context: context)
        changes.set(current)
    }
    let signal = combineLatest(context.sharedContext.presentationData, changes.get())
    |> deliverOnMainQueue
    |> map { presentation, settings -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let language = presentation.strings.primaryComponent.languageCode
        let ru = language.lowercased().hasPrefix("ru")
        let data = ItemListPresentationData(presentation)
        var entries: [ClipsSettingsEntry] = []
        func row(_ section: Int32, _ content: ClipsSettingsEntry.Content) {
            entries.append(ClipsSettingsEntry(stableId: Int32(entries.count), section: section, content: content))
        }
        row(0, .header(ru ? "Лента" : "Feed"))
        row(0, .toggle(.shuffle, ru ? "Случайный порядок" : "Shuffle clips", settings.shuffle))
        row(0, .footer(ru ? "В «Для вас» клипы перемешиваются по мере загрузки. Потяните вниз на первом клипе, чтобы перемешать заново. В «Нравится» свежие посты остаются сверху." : "For You shuffles clips in batches. Pull down on the first clip to shuffle again. Liked stays newest first."))
        row(1, .header(ru ? "На экране" : "On screen"))
        row(1, .toggle(.likes, ru ? "Лайки и вкладка «Нравится»" : "Likes and Liked tab", settings.showLikes))
        row(1, .toggle(.comments, ru ? "Комментарии" : "Comments", settings.showComments))
        row(1, .toggle(.counts, ru ? "Счётчики под кнопками" : "Counts under buttons", settings.showCounts))
        row(1, .footer(ru ? "Скрытые кнопки можно вернуть в любой момент. Реакции и комментарии в Telegram сохранятся." : "You can show these controls again at any time. Your Telegram reactions and comments are kept."))
        row(2, .header(ru ? "Просмотр" : "Playback"))
        row(2, .toggle(.speed, ru ? "Ускорение 2× при удержании" : "Hold for 2× speed", settings.holdToSpeed))
        row(2, .toggle(.preload, ru ? "Предзагрузка клипов" : "Preload clips", settings.preload))
        row(2, .footer(ru ? "Для ускорения удерживайте палец справа над кнопками. Отключите предзагрузку, чтобы экономить трафик. При перелистывании может появиться пауза." : "Hold above the buttons on the right to speed up. Turn off preloading to save data. Switching clips may take longer."))
        let controller = ItemListControllerState(presentationData: data, title: .text(PawlyGramClipsSettings.title(language)), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        let list = ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false)
        return (controller, (list, update))
    }
    return ItemListController(context: context, state: signal)
}
