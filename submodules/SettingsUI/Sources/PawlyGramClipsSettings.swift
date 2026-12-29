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
    public var chatSequence = true
    public var prepareReply = true
    public var showFriends = true
    public var includeSeen = false
    public var scrub = false
    public var preferHD = true
    public var fitVideo = true
    public var centerVideo = false
    public var doubleTap = true
    public var haptics = true
    public var startMuted = false
    public var smallCache = false
    public var saveHistory = true
    public var recommendations = true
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
        if saved["recommendations"] == nil && saved["shuffle"] as? Bool == true { recommendations = false }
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
    case chatSequence, prepareReply, friends, seen, scrub, hd, fitVideo, centerVideo, doubleTap, haptics, mute, smallCache, history, recommendations, shuffle, likes, comments, counts, preload, speed

    var path: WritableKeyPath<PawlyGramClipsSettings, Bool> {
        switch self {
        case .popular: return \.popularFirst
        case .startup: return \.startupPreload
        case .privateClips: return \.privateClips
        case .groups: return \.groupClips
        case .channels: return \.channelClips
        case .bots: return \.botClips
        case .selectedOnly: return \.selectedOnly
        case .chatSequence: return \.chatSequence
        case .prepareReply: return \.prepareReply
        case .friends: return \.showFriends
        case .seen: return \.includeSeen
        case .scrub: return \.scrub
        case .hd: return \.preferHD
        case .fitVideo: return \.fitVideo
        case .centerVideo: return \.centerVideo
        case .doubleTap: return \.doubleTap
        case .haptics: return \.haptics
        case .mute: return \.startMuted
        case .smallCache: return \.smallCache
        case .history: return \.saveHistory
        case .recommendations: return \.recommendations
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
        case check(String, String, Bool)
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
        case let .check(_, command, _): return "check." + command
        case let .choose(_, _, command): return "choice.\(section)." + command
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.order < rhs.order }

    private func icon(_ key: String) -> UIImage? {
        switch key {
        case "recommendations": return PresentationResourcesSettings.effects
        case "feed": return PresentationResourcesSettings.reactions
        case "playback", "hd": return PresentationResourcesSettings.videos
        case "friends", "add": return PresentationResourcesSettings.contacts
        case "storage", "cache", "limit": return PresentationResourcesSettings.storageUsage
        case "sources": return PresentationResourcesSettings.chatFolders
        case "period", "history": return PresentationResourcesSettings.clock
        case "privateClips": return PresentationResourcesSettings.privateChats
        case "groups": return PresentationResourcesSettings.groups
        case "channels": return PresentationResourcesSettings.channels
        case "bots": return PresentationResourcesSettings.bot
        case "chatSequence": return PresentationResourcesSettings.links
        case "fitVideo": return PresentationResourcesSettings.videosBlue
        case "exclude", "rank.hidden": return PresentationResourcesSettings.block
        case "rank.stats": return PresentationResourcesSettings.stats
        case "rank.reposts": return PresentationResourcesSettings.stories
        case "rank.import": return PresentationResourcesSettings.download
        case "rank.export": return PresentationResourcesSettings.upload
        case "rank.log": return PresentationResourcesSettings.recentActions
        default: return nil
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch content {
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: section)
        case let .toggle(option, title, enabled):
            let update = (arguments as! ClipsSettingsActions).update
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, icon: icon(option.rawValue), title: title, value: enabled, maximumNumberOfLines: 0, sectionId: section, style: .blocks, updated: { value in
                update(option, value)
            })
        case let .check(title, command, selected):
            let choose = (arguments as! ClipsSettingsActions).choose
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: title, style: .right, checked: selected, zeroSeparatorInsets: false, sectionId: section, action: { choose(command) })
        case let .choose(title, label, command):
            let choose = (arguments as! ClipsSettingsActions).choose
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: icon(command), title: title, label: label, labelStyle: .text, sectionId: section, style: .blocks, disclosureStyle: .arrow, action: { choose(command) })
        case let .action(title, key, command):
            if let image = icon(command) {
                return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: image, title: title, label: "", sectionId: section, style: .blocks, action: {
                    NotificationCenter.default.post(name: PawlyGramClipsSettings.actionNotification, object: key, userInfo: ["command": command])
                })
            }
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: command == "reset" ? .destructive : .generic, alignment: .natural, sectionId: section, style: .blocks, action: {
                NotificationCenter.default.post(name: PawlyGramClipsSettings.actionNotification, object: key, userInfo: ["command": command])
            })
        case let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        }
    }
}

private enum ClipsPage: String {
    case main, recommendations, feed, playback, friends, sources, storage, period, limit

    func title(_ ru: Bool) -> String {
        switch self {
        case .main: return PawlyGramClipsSettings.title(ru ? "ru" : "en")
        case .recommendations: return ru ? "Рекомендации" : "Recommendations"
        case .feed: return ru ? "Лента и реакции" : "Feed and reactions"
        case .playback: return ru ? "Воспроизведение" : "Playback"
        case .friends: return ru ? "Друзья" : "Friends"
        case .sources: return ru ? "Источники" : "Sources"
        case .storage: return ru ? "Данные и кэш" : "Data and cache"
        case .period: return ru ? "Период" : "Time range"
        case .limit: return ru ? "Лимит видеокэша" : "Video cache limit"
        }
    }

    func valueTitle(_ value: Int, ru: Bool) -> String {
        if self == .limit { return value == 0 ? (ru ? "Выкл." : "Off") : "\(value) " + (ru ? "МБ" : "MB") }
        switch value {
        case 0: return ru ? "Всё время" : "All time"
        case 1: return ru ? "24 часа" : "24 hours"
        default: return ru ? "\(value) дней" : "\(value) days"
        }
    }
}

private final class ClipsPreferences {
    let context: AccountContext
    var current: PawlyGramClipsSettings
    let changes: ValuePromise<PawlyGramClipsSettings>

    init(_ context: AccountContext) {
        self.context = context
        let initial = PawlyGramClipsSettings(context: context)
        current = initial
        changes = ValuePromise(initial, ignoreRepeated: true)
    }

    func commit() {
        current.save(context: context)
        changes.set(current)
        NotificationCenter.default.post(name: PawlyGramClipsSettings.actionNotification, object: PawlyGramClipsSettings.storage(context), userInfo: ["command": "preferences"])
    }
}

private func clipsEntries(page: ClipsPage, settings: PawlyGramClipsSettings, key: String, ru: Bool) -> [ClipsSettingsEntry] {
    var entries: [ClipsSettingsEntry] = []
    func row(_ section: Int32, _ content: ClipsSettingsEntry.Content) {
        entries.append(ClipsSettingsEntry(order: entries.count, section: section, content: content))
    }
    func link(_ section: Int32, _ destination: ClipsPage, _ label: String = "") {
        row(section, .choose(destination.title(ru), label, destination.rawValue))
    }
    func toggle(_ section: Int32, _ option: ClipsOption, _ title: String) {
        row(section, .toggle(option, title, settings[keyPath: option.path]))
    }
    switch page {
    case .main:
        link(0, .recommendations)
        link(0, .feed)
        link(0, .playback)
        link(0, .friends, settings.showFriends ? "" : (ru ? "Выкл." : "Off"))
        link(0, .storage)
        row(1, .header(ru ? "История" : "History"))
        toggle(1, .history, ru ? "Сохранять историю" : "Save history")
        row(1, .action(ru ? "История просмотров" : "Watch history", key, "history"))
    case .recommendations:
        toggle(0, .recommendations, ru ? "Персональная лента" : "Personalized feed")
        row(0, .footer(ru ? "Просмотры и реакции в «Для вас» влияют на следующие подборки. Профиль хранится на этом устройстве отдельно для каждого аккаунта." : "Views and reactions in For You shape upcoming clips. Your profile is stored on this device for each account."))
        row(1, .header(ru ? "Мои интересы" : "My interests"))
        row(1, .action(ru ? "Статистика и веса тем" : "Stats and topic weights", key, "rank.stats"))
        row(1, .action(ru ? "Из репостов TikTok" : "From TikTok reposts", key, "rank.reposts"))
        row(1, .action(ru ? "Импорт из файла" : "Import from file", key, "rank.import"))
        row(1, .action(ru ? "Экспорт в файл" : "Export to file", key, "rank.export"))
        row(1, .footer(ru ? "В файле только веса тем. История просмотров, переписка и данные аккаунта в него не попадут." : "Only topic weights are included. Your watch history, chats and account details stay private."))
        row(2, .action(ru ? "Скрытые авторы и темы" : "Hidden creators and topics", key, "rank.hidden"))
        row(2, .action(ru ? "Журнал клипов" : "Clips log", key, "rank.log"))
        row(2, .action(ru ? "Сбросить просмотренные" : "Reset watched clips", key, "rank.seen"))
        row(2, .action(ru ? "Сбросить рекомендации" : "Reset recommendations", key, "rank.reset"))
    case .feed:
        toggle(0, .shuffle, ru ? "Перемешивать клипы" : "Shuffle clips")
        row(0, .footer(ru ? "Перемешивание отключает персональную ленту. Нажмите «Для вас» ещё раз для обновления." : "Shuffle turns off personalization. Tap For You again to refresh."))
        row(1, .header(ru ? "На экране" : "On screen"))
        toggle(1, .likes, ru ? "Лайки" : "Likes")
        toggle(1, .comments, ru ? "Комментарии" : "Comments")
        toggle(1, .counts, ru ? "Счётчики" : "Counts")
        row(1, .footer(ru ? "Вместе с лайками скрывается вкладка «Нравится». Ваши реакции сохраняются." : "Hiding likes also hides the Liked tab. Your reactions are kept."))
        if settings.showComments {
            row(2, .header(ru ? "Комментарии" : "Comments"))
            toggle(2, .popular, ru ? "Сначала популярные" : "Most liked first")
            row(2, .footer(ru ? "Выключите, чтобы видеть новые комментарии первыми." : "Turn off to see the newest comments first."))
        }
    case .playback:
        toggle(0, .mute, ru ? "Начинать без звука" : "Start muted")
        toggle(0, .hd, ru ? "Лучшее качество (HD)" : "Best quality (HD)")
        row(0, .footer(ru ? "HD выбирает лучшее доступное разрешение и может расходовать больше трафика." : "HD prefers the highest available resolution and may use more data."))
        row(1, .header(ru ? "Размер видео" : "Video layout"))
        row(1, .check(ru ? "На весь экран" : "Fill screen", "video.fill", !settings.fitVideo))
        row(1, .check(ru ? "Видео целиком" : "Fit entire video", "video.fit", settings.fitVideo && !settings.centerVideo))
        row(1, .check(ru ? "По центру · тест" : "Centered · beta", "video.center", settings.fitVideo && settings.centerVideo))
        row(1, .footer(ru ? "По центру кадр виден целиком. Под строкой состояния и у нижней панели края плавно уходят в чёрный." : "Centered keeps the full frame visible with a soft fade below the status bar and above the bottom bar."))
        row(2, .header(ru ? "Управление" : "Controls"))
        toggle(2, .scrub, ru ? "Перемотка на паузе" : "Seek while paused")
        toggle(2, .speed, ru ? "Ускорение 2×" : "Hold for 2×")
        toggle(2, .doubleTap, ru ? "Двойной тап для лайка" : "Double tap to like")
        toggle(2, .haptics, ru ? "Тактильный отклик" : "Haptic feedback")
        row(2, .footer(ru ? "Для ускорения удерживайте палец справа над кнопками. Чтобы приблизить видео или фото, разведите два пальца." : "Hold above the buttons on the right to speed up. Spread two fingers to zoom in on a video or photo."))
    case .friends:
        toggle(0, .friends, ru ? "Вкладка «Друзья»" : "Show Friends tab")
        link(0, .sources)
        link(0, .period, ClipsPage.period.valueTitle(settings.friendDays, ru: ru))
        toggle(0, .seen, ru ? "Просмотренные" : "Include watched")
        row(0, .footer(ru ? "В ленту попадают ссылки на TikTok, которые вам прислали в выбранных чатах за этот период." : "Friends includes TikTok links received from the selected chats during this period."))
        if settings.showFriends {
            toggle(1, .chatSequence, ru ? "Сначала клипы из чата" : "Clips from this chat first")
        }
        toggle(1, .prepareReply, ru ? "Начинать ответ" : "Start a reply")
        row(1, .footer(ru ? "Откройте клип из переписки, чтобы листать соседние ссылки в обе стороны, а затем перейти к другим друзьям. Можно сразу начать ответ при возврате в чат." : "Browse nearby links in both directions, then continue with other friends. Prepare a reply when returning to the chat."))
        row(2, .action(ru ? "Сбросить просмотры" : "Reset watched clips", key, "reset"))
        row(2, .footer(ru ? "Только для вкладки «Друзья»." : "Only affects the Friends tab."))
    case .sources:
        toggle(0, .selectedOnly, ru ? "Только избранные" : "Favorites only")
        if !settings.selectedOnly {
            toggle(0, .privateClips, ru ? "Личные чаты" : "Private chats")
            toggle(0, .groups, ru ? "Группы" : "Groups")
            toggle(0, .channels, ru ? "Каналы" : "Channels")
            toggle(0, .bots, ru ? "Боты" : "Bots")
        }
        row(0, .footer(ru ? "Избранные учитываются независимо от типа чата. Исключения также скрывают сообщения выбранных авторов в группах." : "Favorites are included regardless of chat type. Exceptions also hide selected authors in groups."))
        row(1, .header(ru ? "Исключения" : "Exceptions"))
        row(1, .choose(ru ? "Всегда показывать" : "Always include", String(settings.selectedChats.count), "add"))
        row(1, .choose(ru ? "Никогда не показывать" : "Never include", String(settings.excludedChats.count), "exclude"))
        row(1, .footer(ru ? "Выберите людей, группы, ботов или каналы. При добавлении чата в один список он удаляется из другого." : "Choose people, groups, bots or channels. Adding a chat moves it out of the other list."))
    case .storage:
        link(0, .limit, ClipsPage.limit.valueTitle(settings.videoCacheMB, ru: ru))
        toggle(0, .smallCache, ru ? "Меньше кэша фото" : "Smaller photo cache")
        row(0, .action(ru ? "Размер и очистка кэша" : "View and clear cache", key, "cache"))
        row(1, .header(ru ? "Загрузка" : "Loading"))
        toggle(1, .preload, ru ? "Предзагрузка" : "Preload clips")
        if settings.preload && settings.videoCacheMB > 0 {
            toggle(1, .startup, ru ? "При запуске" : "On startup")
            row(1, .footer(ru ? "При запуске приложения заранее загружается начало двух клипов из канала." : "On startup, load the beginning of two clips from the channel."))
        } else {
            row(1, .footer(ru ? "Для загрузки при запуске включите предзагрузку и видеокэш." : "Startup loading requires preloading and a video cache."))
        }
    case .period, .limit:
        let cache = page == .limit
        let selected = cache ? settings.videoCacheMB : settings.friendDays
        for value in (cache ? [0, 8, 24, 48] : [1, 7, 30, 90, 0]) {
            row(0, .check(page.valueTitle(value, ru: ru), String(value), value == selected))
        }
        if cache {
            row(0, .footer(ru ? "В памяти хранятся фрагменты видео. Буферы плеера и изображения в лимит не входят." : "Video chunks are held in memory. Player buffers and images are counted separately."))
        } else {
            row(0, .footer(ru ? "За какой срок искать клипы для вкладки «Друзья»." : "How far back to look for clips in Friends."))
        }
    }
    return entries
}

public func pawlyGramClipsSettingsController(context: AccountContext) -> ViewController {
    return clipsPageController(.main, model: ClipsPreferences(context))
}

private func clipsPageController(_ page: ClipsPage, model: ClipsPreferences) -> ViewController {
    let context = model.context
    let key = PawlyGramClipsSettings.storage(context)
    var push: ((ViewController) -> Void)?
    let actions = ClipsSettingsActions(update: { option, value in
        model.current[keyPath: option.path] = value
        if option == .recommendations && value { model.current.shuffle = false }
        if option == .shuffle && value { model.current.recommendations = false }
        model.commit()
    }, choose: { command in
        if page == .playback && command.hasPrefix("video.") {
            model.current.fitVideo = command != "video.fill"
            model.current.centerVideo = command == "video.center"
            model.commit()
            return
        }
        if let destination = ClipsPage(rawValue: command) {
            push?(clipsPageController(destination, model: model))
            return
        }
        if page == .limit || page == .period {
            guard let value = Int(command) else { return }
            if page == .limit { model.current.videoCacheMB = value }
            else { model.current.friendDays = value }
            model.commit()
            return
        }
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        let ru = strings.primaryComponent.languageCode.lowercased().hasPrefix("ru")
        if command == "add" || command == "exclude" {
            let include = command == "add"
            let title = include ? (ru ? "Показывать" : "Include") : (ru ? "Не показывать" : "Exclude")
            let list = include ? model.current.selectedChats : model.current.excludedChats
            let ids = list.keys.compactMap { key -> EnginePeer.Id? in
                guard let value = Int64(key) else { return nil }
                return EnginePeer.Id(value)
            }
            let _ = (context.engine.data.get(EngineDataMap(ids.map(TelegramEngine.EngineData.Item.Peer.Peer.init)))
            |> take(1) |> deliverOnMainQueue).start(next: { peers in
                var initial = [EnginePeer.Id: SelectivePrivacyPeer]()
                for id in ids {
                    if let maybePeer = peers[id], let peer = maybePeer {
                        initial[id] = SelectivePrivacyPeer(peer: peer, participantCount: nil)
                    }
                }
                let screen = selectivePrivacyPeersController(context: context, title: title, allowChannels: true,
                    initialPeers: initial, initialEnableForPremium: false, displayPremiumCategory: false,
                    initialEnableForBots: false, displayBotsCategory: false, updated: { peers, _, _ in
                        var values = [String: String]()
                        for (id, value) in peers where id != context.account.peerId && id.namespace != Namespaces.Peer.SecretChat {
                            let key = String(id.toInt64())
                            values[key] = EnginePeer(value.peer).compactDisplayTitle
                            if include { model.current.excludedChats[key] = nil }
                            else { model.current.selectedChats[key] = nil }
                        }
                        if include { model.current.selectedChats = values }
                        else { model.current.excludedChats = values }
                        model.commit()
                    })
                push?(screen)
            })
        }
    })
    let signal: Signal<(ItemListControllerState, (ItemListNodeState, Any)), NoError> = combineLatest(context.sharedContext.presentationData, model.changes.get())
    |> deliverOnMainQueue
    |> map { presentation, settings -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let ru = presentation.strings.primaryComponent.languageCode.lowercased().hasPrefix("ru")
        let data = ItemListPresentationData(presentation)
        let entries = clipsEntries(page: page, settings: settings, key: key, ru: ru)
        let controller = ItemListControllerState(presentationData: data, title: .text(page.title(ru)), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        let list = ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: true)
        return (controller, (list, actions))
    }
    let controller = ItemListController(context: context, state: signal)
    push = { [weak controller] screen in
        (controller?.navigationController as? NavigationController)?.pushViewController(screen)
    }
    return controller
}

// Index the same screens in Telegram's settings search, including English
// keywords when the current UI language is Russian (and vice versa).
func pawlyGramClipsSearchItems(language: String) -> [SettingsSearchableItem] {
    let ru = language.lowercased().hasPrefix("ru")
    let sections: [(ClipsPage, [String])] = [
        (.main, ["PawlyGram", "TikTok", "клипы", "clips", "история", "history"]),
        (.recommendations, ["рекомендации", "статистика", "баллы", "темы", "stats", "репосты", "импорт", "экспорт", "reposts", "recommendations", "export", "import"]),
        (.feed, ["лайки", "реакции", "комментарии", "перемешать", "comments", "shuffle", "likes"]),
        (.playback, ["звук", "видео целиком", "размер", "fit video", "жесты", "качество", "перемотка", "HD", "playback", "quality", "mute", "seek"]),
        (.friends, ["друзья", "просмотренные", "ответ", "friends", "watched", "reply"]),
        (.sources, ["чаты", "исключения", "избранные", "группы", "каналы", "chats", "exceptions", "favorites"]),
        (.period, ["период", "дни", "days", "time range"]),
        (.storage, ["кэш", "кеш", "очистить", "предзагрузка", "память", "cache", "preload"]),
        (.limit, ["видеокэш", "видеокеш", "размер", "лимит", "video cache", "limit"])
    ]
    return sections.map { page, words in
        let path = page == .main ? [] : [ClipsPage.main.title(ru)]
        return SettingsSearchableItem(id: "pawlygram-clips/" + page.rawValue, title: page.title(ru), alternate: words, icon: .data, breadcrumbs: path, present: { context, _, present in
            present(.push, clipsPageController(page, model: ClipsPreferences(context)))
        })
    }
}
