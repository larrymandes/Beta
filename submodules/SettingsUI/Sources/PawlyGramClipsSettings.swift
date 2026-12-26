import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import LocalizedPeerData
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext

public struct PawlyGramClipsSettings: Equatable {
    public var popularFirst = true
    public var startupPreload = true
    public var privateClips = true
    public var groupClips = false
    public var channelClips = false
    public var botClips = false
    public var selectedOnly = false
    public var friendDays = 7
    public var videoCacheMB = 24
    public var selectedChats: [String: String] = [:]
    public var excludedChats: [String: String] = [:]
    public var prepareReply = true
    public var showFriends = true
    public var includeSeen = false
    public var scrub = false
    public var preferHD = false
    public var doubleTap = true
    public var haptics = true
    public var startMuted = false
    public var smallCache = false
    public var saveHistory = true
    public var shuffle = false
    public var showLikes = true
    public var showComments = true
    public var showCounts = true
    public var preload = true
    public var holdToSpeed = true

    public static func storage(_ context: AccountContext) -> String {
        "PawlyGram.Clips.library." + String(describing: context.account.id)
    }
    public static let actionNotification = Notification.Name("PawlyGram.Clips.libraryAction")
    private static func key(_ context: AccountContext) -> String {
        return "PawlyGram.Clips.preferences." + String(describing: context.account.id)
    }

    public init(context: AccountContext) {
        let saved = UserDefaults.standard.dictionary(forKey: Self.key(context)) ?? [:]
        if let days = saved["friendDays"] as? Int, [0, 1, 7, 30, 90].contains(days) { friendDays = days }
        if let size = saved["videoCacheMB"] as? Int, [0, 8, 24, 48].contains(size) { videoCacheMB = size }
        selectedChats = saved["selectedChats"] as? [String: String] ?? [:]
        excludedChats = saved["excludedChats"] as? [String: String] ?? [:]
        for option in ClipsOption.allCases {
            if let value = saved[option.rawValue] as? Bool {
                self[keyPath: option.path] = value
            }
        }
    }

    public func save(context: AccountContext) {
        var values: [String: Any] = ["friendDays": friendDays, "videoCacheMB": videoCacheMB, "selectedChats": selectedChats, "excludedChats": excludedChats]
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
    case popular, startup, privateClips, groups, channels, bots, selectedOnly
    case prepareReply, friends, seen, scrub, hd, doubleTap, haptics, mute, smallCache, history, shuffle, likes, comments, counts, preload, speed

    var path: WritableKeyPath<PawlyGramClipsSettings, Bool> {
        switch self {
        case .popular: return \.popularFirst
        case .startup: return \.startupPreload
        case .privateClips: return \.privateClips
        case .groups: return \.groupClips
        case .channels: return \.channelClips
        case .bots: return \.botClips
        case .selectedOnly: return \.selectedOnly
        case .prepareReply: return \.prepareReply
        case .friends: return \.showFriends
        case .seen: return \.includeSeen
        case .scrub: return \.scrub
        case .hd: return \.preferHD
        case .doubleTap: return \.doubleTap
        case .haptics: return \.haptics
        case .mute: return \.startMuted
        case .smallCache: return \.smallCache
        case .history: return \.saveHistory
        case .shuffle: return \.shuffle
        case .likes: return \.showLikes
        case .comments: return \.showComments
        case .counts: return \.showCounts
        case .preload: return \.preload
        case .speed: return \.holdToSpeed
        }
    }
}

private struct ClipsSettingsActions {
    let update: (ClipsOption, Bool) -> Void
    let choose: (String) -> Void
}

private struct ClipsSettingsEntry: ItemListNodeEntry {
    enum Content: Equatable {
        case header(String)
        case toggle(ClipsOption, String, Bool)
        case action(String, String, String)
        case choose(String, String, String)
        case footer(String)
    }

    let order: Int
    let section: ItemListSectionId
    let content: Content

    // Inserting an exception must not reuse a switch or header at the same row number.
    var stableId: String {
        switch content {
        case .header: return "header.\(section)"
        case .footer: return "footer.\(section)"
        case let .toggle(option, _, _): return "switch." + option.rawValue
        case let .action(_, _, command): return "action." + command
        case let .choose(_, _, command): return "choice.\(section)." + command
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.order < rhs.order }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch content {
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: section)
        case let .toggle(option, title, enabled):
            let update = (arguments as! ClipsSettingsActions).update
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: enabled, sectionId: section, style: .blocks, updated: { value in
                update(option, value)
            })
        case let .choose(title, label, command):
            let choose = (arguments as! ClipsSettingsActions).choose
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, labelStyle: .text, sectionId: section, style: .blocks, disclosureStyle: .arrow, action: { choose(command) })
        case let .action(title, key, command):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: command == "reset" ? .destructive : .generic, alignment: .natural, sectionId: section, style: .blocks, action: {
                NotificationCenter.default.post(name: PawlyGramClipsSettings.actionNotification, object: key, userInfo: ["command": command])
            })
        case let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        }
    }
}

public func pawlyGramClipsSettingsController(context: AccountContext) -> ViewController {
    var current = PawlyGramClipsSettings(context: context)
    let changes = ValuePromise(current, ignoreRepeated: true)
    var push: ((ViewController) -> Void)?
    func commit() {
        current.save(context: context)
        changes.set(current)
        NotificationCenter.default.post(name: PawlyGramClipsSettings.actionNotification, object: PawlyGramClipsSettings.storage(context), userInfo: ["command": "preferences"])
    }
    func optionTitle(_ value: Int, cache: Bool, ru: Bool) -> String {
        if cache { return value == 0 ? (ru ? "Выкл." : "Off") : "\(value) " + (ru ? "МБ" : "MB") }
        switch value {
        case 0: return ru ? "За всё время" : "All time"
        case 1: return ru ? "За сутки" : "Last 24 hours"
        default: return ru ? "За \(value) дней" : "Last \(value) days"
        }
    }
    let actions = ClipsSettingsActions(update: { option, value in
        current[keyPath: option.path] = value
        commit()
    }, choose: { command in
        let presentation = context.sharedContext.currentPresentationData.with { $0 }
        let ru = presentation.strings.primaryComponent.languageCode.lowercased().hasPrefix("ru")
        if command == "add" || command == "exclude" {
            let include = command == "add"
            let title = include ? (ru ? "Добавить в избранные" : "Add to favorites") : (ru ? "Исключить из ленты" : "Exclude from feed")
            let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(context: context, filter: [.excludeSecretChats, .excludeSavedMessages, .doNotSearchMessages], hasGlobalSearch: false, title: title))
            picker.peerSelected = { [weak picker] peer, _ in
                let id = String(peer.id.toInt64())
                current.selectedChats[id] = include ? peer.compactDisplayTitle : nil
                current.excludedChats[id] = include ? nil : peer.compactDisplayTitle
                commit()
                picker?.dismiss()
            }
            push?(picker)
            return
        }
        guard let presenter = context.sharedContext.mainWindow?.viewController?.view.window?.rootViewController else { return }
        let cache = command == "limit"
        let options: UIAlertController
        if cache || command == "period" {
            let title = cache ? (ru ? "Лимит видеокэша" : "Video cache limit") : (ru ? "Период поиска" : "Search period")
            options = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
            for value in (cache ? [0, 8, 24, 48] : [1, 7, 30, 90, 0]) {
                let selected = value == (cache ? current.videoCacheMB : current.friendDays)
                let action = UIAlertAction(title: (selected ? "✓  " : "") + optionTitle(value, cache: cache, ru: ru), style: .default) { _ in
                    if cache { current.videoCacheMB = value } else { current.friendDays = value }
                    commit()
                }
                options.addAction(action)
            }
        } else {
            guard let name = current.selectedChats[command] ?? current.excludedChats[command] else { return }
            options = UIAlertController(title: name, message: nil, preferredStyle: .actionSheet)
            options.addAction(UIAlertAction(title: ru ? "Убрать из списка" : "Remove from list", style: .destructive) { _ in
                current.selectedChats[command] = nil
                current.excludedChats[command] = nil
                commit()
            })
        }
        options.addAction(UIAlertAction(title: presentation.strings.Common_Cancel, style: .cancel))
        if let anchor = options.popoverPresentationController {
            anchor.sourceView = presenter.view
            anchor.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            anchor.permittedArrowDirections = []
        }
        presenter.present(options, animated: true)
    })
    let signal = combineLatest(context.sharedContext.presentationData, changes.get())
    |> deliverOnMainQueue
    |> map { presentation, settings -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let language = presentation.strings.primaryComponent.languageCode
        let ru = language.lowercased().hasPrefix("ru")
        let data = ItemListPresentationData(presentation)
        var entries: [ClipsSettingsEntry] = []
        func row(_ section: Int32, _ content: ClipsSettingsEntry.Content) {
            entries.append(ClipsSettingsEntry(order: entries.count, section: section, content: content))
        }
        row(0, .header(ru ? "Лента" : "Feed"))
        row(0, .toggle(.shuffle, ru ? "Случайный порядок" : "Shuffle clips", settings.shuffle))
        row(0, .footer(ru ? "В «Для вас» клипы перемешиваются по мере загрузки. Потяните вниз на первом клипе, чтобы перемешать заново. В «Нравится» свежие посты остаются сверху." : "For You shuffles clips in batches. Pull down on the first clip to shuffle again. Liked stays newest first."))
        row(1, .header(ru ? "На экране" : "On screen"))
        row(1, .toggle(.likes, ru ? "Лайки и вкладка «Нравится»" : "Likes and Liked tab", settings.showLikes))
        row(1, .toggle(.comments, ru ? "Комментарии" : "Comments", settings.showComments))
        row(1, .toggle(.popular, ru ? "Сначала популярные комментарии" : "Most liked comments first", settings.popularFirst))
        row(1, .toggle(.counts, ru ? "Счётчики под кнопками" : "Counts under buttons", settings.showCounts))
        row(1, .footer(ru ? "Скрытые кнопки можно вернуть в любой момент. Реакции и комментарии в Telegram сохранятся." : "You can show these controls again at any time. Your Telegram reactions and comments are kept."))
        row(2, .header(ru ? "Просмотр" : "Playback"))
        row(2, .toggle(.speed, ru ? "Ускорение 2× при удержании" : "Hold for 2× speed", settings.holdToSpeed))
        row(2, .toggle(.preload, ru ? "Предзагрузка клипов" : "Preload clips", settings.preload))
        row(2, .toggle(.startup, ru ? "Загружать при запуске" : "Load on startup", settings.startupPreload))
        row(2, .toggle(.scrub, ru ? "Перемотка на паузе" : "Seek while paused", settings.scrub))
        row(2, .toggle(.hd, ru ? "Высокое качество, если доступно" : "Prefer HD when available", settings.preferHD))
        row(2, .toggle(.doubleTap, ru ? "Лайк двойным касанием" : "Double tap to like", settings.doubleTap))
        row(2, .toggle(.haptics, ru ? "Тактильный отклик" : "Haptic feedback", settings.haptics))
        row(2, .toggle(.mute, ru ? "Начинать без звука" : "Start muted", settings.startMuted))
        row(2, .toggle(.smallCache, ru ? "Уменьшить кэш фото" : "Reduce photo cache", settings.smallCache))
        row(2, .footer(ru ? "Для ускорения удерживайте палец справа над кнопками. Отключите предзагрузку, чтобы экономить трафик. В мини-плеере двойное касание ставит на паузу, одинарное возвращает в клипы." : "Hold above the buttons on the right to speed up. Turn off preloading to save data. In the mini player, double tap to pause or tap once to return to Clips."))
        row(3, .header(ru ? "Друзья" : "Friends"))
        row(3, .toggle(.prepareReply, ru ? "Подготовить ответ при переходе в чат" : "Start a reply when opening chat", settings.prepareReply))
        row(3, .toggle(.friends, ru ? "Вкладка «Друзья»" : "Friends tab", settings.showFriends))
        row(3, .toggle(.seen, ru ? "Показывать просмотренные" : "Include watched clips", settings.includeSeen))
        let key = PawlyGramClipsSettings.storage(context)
        row(3, .choose(ru ? "Период поиска" : "Search period", optionTitle(settings.friendDays, cache: false, ru: ru), "period"))
        row(3, .action(ru ? "Сбросить просмотренные у друзей" : "Reset watched in Friends", key, "reset"))
        row(4, .header(ru ? "Источники клипов" : "Clip sources"))
        row(4, .toggle(.selectedOnly, ru ? "Только избранные" : "Favorites only", settings.selectedOnly))
        if !settings.selectedOnly {
            row(4, .toggle(.privateClips, ru ? "Личные чаты" : "Private chats", settings.privateClips))
            row(4, .toggle(.groups, ru ? "Группы" : "Groups", settings.groupClips))
            row(4, .toggle(.channels, ru ? "Каналы" : "Channels", settings.channelClips))
            row(4, .toggle(.bots, ru ? "Боты" : "Bots", settings.botClips))
        }
        row(4, .footer(ru ? "В «Друзьях» показываются входящие ссылки TikTok. Избранные доступны независимо от типа чата. Исключения также скрывают сообщения выбранных авторов в группах." : "Friends shows incoming TikTok links. Favorites are included regardless of chat type. Exceptions also hide selected authors in groups."))
        row(5, .header(ru ? "Избранные" : "Favorites"))
        row(5, .choose(ru ? "Добавить чат" : "Add chat", String(settings.selectedChats.count), "add"))
        for (id, name) in settings.selectedChats.sorted(by: { $0.key < $1.key }) { row(5, .choose(name, "", id)) }
        row(6, .header(ru ? "Исключения" : "Exceptions"))
        row(6, .choose(ru ? "Исключить чат или автора" : "Exclude chat or author", String(settings.excludedChats.count), "exclude"))
        for (id, name) in settings.excludedChats.sorted(by: { $0.key < $1.key }) { row(6, .choose(name, "", id)) }
        row(7, .header(ru ? "История и кэш" : "History and cache"))
        row(7, .toggle(.history, ru ? "Сохранять историю" : "Save watch history", settings.saveHistory))
        row(7, .action(ru ? "История просмотров" : "Watch history", key, "history"))
        row(7, .choose(ru ? "Лимит видеокэша" : "Video cache limit", optionTitle(settings.videoCacheMB, cache: true, ru: ru), "limit"))
        row(7, .action(ru ? "Размер и очистка кэша" : "View and clear cache", key, "cache"))
        row(7, .footer(ru ? "Кэш фрагментов видео хранится в оперативной памяти. Лимит не включает буферы плеера и изображения. При запуске загружается начало двух клипов из канала, если включены обе настройки предзагрузки и видеокэш." : "Video chunks are cached in memory. The limit excludes player buffers and images. Startup preloads the beginning of two channel clips when both preload switches and video caching are on."))
        let controller = ItemListControllerState(presentationData: data, title: .text(PawlyGramClipsSettings.title(language)), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        let list = ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false)
        return (controller, (list, actions))
    }
    let controller = ItemListController(context: context, state: signal)
    push = { [weak controller] screen in
        (controller?.navigationController as? NavigationController)?.pushViewController(screen)
    }
    return controller
}
