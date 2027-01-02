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
    public var showRelationships = true
    public var showVoiceComments = true
    public var showStickerComments = true
    public var ignoredCommenters: [String: String] = [:]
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
    public var showShareNotes = true
    public var reactToShares = true
    public var chatCovers = true
    public var showFriends = true
    public var includeSeen = false
    public var scrub = false
    public var preferHD = true
    public var fitVideo = false
    public var doubleTap = true
    public var haptics = true
    public var startMuted = false
    public var smallCache = false
    public var saveHistory = true
    public var recommendations = true
    public var shuffle = false
    public var showLikes = true
    public var glassComments = true
    public var glassActions = true
    public var glassTabs = true
    public var liftVideo = false
    public var showMusic = false
    public var clipsTab = true
    public var contactsTab = true
    public var callsTab = false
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

    fileprivate init() {}

    public init(context: AccountContext) {
        let saved = UserDefaults.standard.dictionary(forKey: Self.key(context)) ?? [:]
        if let days = saved["friendDays"] as? Int, [0, 1, 7, 30, 90].contains(days) { friendDays = days }
        if let size = saved["videoCacheMB"] as? Int, [0, 8, 24, 48].contains(size) { videoCacheMB = size }
        ignoredCommenters = saved["ignoredCommenters"] as? [String: String] ?? [:]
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
        var values: [String: Any] = ["friendDays": friendDays, "videoCacheMB": videoCacheMB, "selectedChats": selectedChats, "excludedChats": excludedChats, "ignoredCommenters": ignoredCommenters]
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
    case glassComments, glassActions, glassTabs, liftVideo, showMusic, clipsTab, contactsTab, callsTab
    case relationships, voiceComments, stickerComments, shareNotes, reactToShares, chatCovers
    case popular, startup, privateClips, groups, channels, bots, selectedOnly
    case chatSequence, prepareReply, friends, seen, scrub, hd, fitVideo, doubleTap, haptics, mute, smallCache, history, recommendations, shuffle, likes, comments, counts, preload, speed

    var path: WritableKeyPath<PawlyGramClipsSettings, Bool> {
        switch self {
        case .glassComments: return \.glassComments
        case .glassActions: return \.glassActions
        case .glassTabs: return \.glassTabs
        case .liftVideo: return \.liftVideo
        case .showMusic: return \.showMusic
        case .clipsTab: return \.clipsTab
        case .contactsTab: return \.contactsTab
        case .callsTab: return \.callsTab
        case .relationships: return \.showRelationships
        case .voiceComments: return \.showVoiceComments
        case .stickerComments: return \.showStickerComments
        case .popular: return \.popularFirst
        case .startup: return \.startupPreload
        case .privateClips: return \.privateClips
        case .groups: return \.groupClips
        case .channels: return \.channelClips
        case .bots: return \.botClips
        case .selectedOnly: return \.selectedOnly
        case .chatSequence: return \.chatSequence
        case .prepareReply: return \.prepareReply
        case .shareNotes: return \.showShareNotes
        case .reactToShares: return \.reactToShares
        case .chatCovers: return \.chatCovers
        case .friends: return \.showFriends
        case .seen: return \.includeSeen
        case .scrub: return \.scrub
        case .hd: return \.preferHD
        case .fitVideo: return \.fitVideo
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

    // SettingsUI uses 30pt tiles with an 8pt radius. Use Telegram's assets
    // where available and matching SF Symbols for Clips-specific gestures.
    private static let tiles = NSCache<NSString, UIImage>()

    private func tile(_ symbol: String, _ color: UIColor) -> UIImage? {
        let key = symbol as NSString
        if let image = Self.tiles.object(forKey: key) { return image }
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        guard let glyph = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(.white, renderingMode: .alwaysOriginal) else {
            return PresentationResourcesSettings.effects
        }
        let size = CGSize(width: 30, height: 30)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8).fill()
            let scale = min(1, 21 / max(glyph.size.width, glyph.size.height))
            let w = glyph.size.width * scale
            let h = glyph.size.height * scale
            glyph.draw(in: CGRect(x: (30 - w) / 2, y: (30 - h) / 2, width: w, height: h))
        }
        Self.tiles.setObject(image, forKey: key)
        return image
    }

    private func icon(_ key: String) -> UIImage? {
        switch key {
        case "recommendations": return PresentationResourcesSettings.effects
        case "feed": return PresentationResourcesSettings.reactions
        case "playback": return PresentationResourcesSettings.videos
        case "appearance": return tile("paintpalette.fill", .systemIndigo)
        case "glassComments": return tile("bubble.left.and.bubble.right.fill", .systemBlue)
        case "glassActions": return tile("heart.fill", .systemPink)
        case "glassTabs": return tile("rectangle.topthird.inset.filled", .systemTeal)
        case "liftVideo": return tile("arrow.up.to.line.compact", .systemIndigo)
        case "showMusic": return tile("music.note", .systemPink)
        case "contactsTab": return tile("person.crop.circle.fill", .systemBlue)
        case "callsTab": return tile("phone.fill", .systemGreen)
        case "clipsTab": return tile("play.rectangle.fill", .systemIndigo)
        case "hd": return tile("video.fill", .systemBlue)
        case "popular": return tile("flame.fill", .systemOrange)
        case "startup": return tile("bolt.fill", .systemOrange)
        case "selectedOnly": return tile("star.fill", .systemYellow)
        case "reactToShares": return tile("heart.circle.fill", .systemRed)
        case "shareNotes": return tile("text.bubble.fill", .systemTeal)
        case "feedback": return PresentationResourcesSettings.bot
        case "website": return PresentationResourcesSettings.links
        case "prepareReply": return tile("arrowshape.turn.up.left.fill", .systemBlue)
        case "seen": return tile("eye.fill", .systemTeal)
        case "scrub": return tile("slider.horizontal.3", .systemIndigo)
        case "doubleTap": return tile("hand.tap.fill", .systemPink)
        case "haptics": return tile("waveform", .systemTeal)
        case "mute": return tile("speaker.slash.fill", .systemOrange)
        case "smallCache": return PresentationResourcesSettings.photosBlue
        case "shuffle": return tile("shuffle", .systemIndigo)
        case "likes": return tile("heart.fill", .systemPink)
        case "comments", "discussion": return PresentationResourcesSettings.messages
        case "relationships": return tile("person.2.fill", .systemBlue)
        case "voiceComments": return tile("mic.fill", .systemPurple)
        case "stickerComments": return tile("face.smiling", .systemOrange)
        case "ignore": return tile("person.crop.circle.badge.minus", .systemRed)
        case "counts": return tile("number", .systemGreen)
        case "preload": return PresentationResourcesSettings.download
        case "chatCovers": return PresentationResourcesSettings.photosBlue
        case "speed": return tile("forward.fill", .systemBlue)
        case "friends", "add": return PresentationResourcesSettings.contacts
        case "storage", "limit": return PresentationResourcesSettings.storageUsage
        case "cache": return tile("trash.fill", .systemRed)
        case "library": return tile("play.rectangle.fill", .systemBlue)
        case "sources": return PresentationResourcesSettings.chatFolders
        case "period", "history": return PresentationResourcesSettings.clock
        case "privateClips": return PresentationResourcesSettings.privateChats
        case "groups": return PresentationResourcesSettings.groups
        case "channels": return PresentationResourcesSettings.channels
        case "bots": return PresentationResourcesSettings.bot
        case "chatSequence": return PresentationResourcesSettings.links
        case "fitVideo": return PresentationResourcesSettings.videosBlue
        case "exclude": return PresentationResourcesSettings.block
        case "rank.hidden": return tile("person.fill.xmark", .systemRed)
        case "rank.hiddenTopics": return tile("number", .systemIndigo)
        case "transfer": return tile("arrow.left.arrow.right", .systemIndigo)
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
            if command == "settings.reset" || command == "comments.erase" {
                let choose = (arguments as! ClipsSettingsActions).choose
                return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .destructive, alignment: .center, sectionId: section, style: .blocks, action: { choose(command) })
            }
            if let image = icon(command == "history" ? "library" : command) {
                return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: image, title: title, label: "", sectionId: section, style: .blocks, action: {
                    NotificationCenter.default.post(name: PawlyGramClipsSettings.actionNotification, object: key, userInfo: ["command": command])
                })
            }
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: (command == "reset" || command == "rank.reset") ? .destructive : .generic, alignment: .center, sectionId: section, style: .blocks, action: {
                NotificationCenter.default.post(name: PawlyGramClipsSettings.actionNotification, object: key, userInfo: ["command": command])
            })
        case let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        }
    }
}

public extension PawlyGramClipsSettings {
    static let tileIcon: UIImage = {
        let bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        return UIGraphicsImageRenderer(size: bounds.size).image { renderer in
            UIBezierPath(roundedRect: bounds, cornerRadius: 8).addClip()
            let colors = [UIColor(red: 0.57, green: 0.40, blue: 1, alpha: 1).cgColor,
                          UIColor(red: 0.27, green: 0.29, blue: 0.92, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) {
                renderer.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 24, y: 30), options: [])
            }
            renderer.cgContext.translateBy(x: 4.5, y: 4.5)
            renderer.cgContext.scaleBy(x: 0.7, y: 0.7)
            drawClipsGlyph(.white)
        }
    }()

    static func drawClipsGlyph(_ color: UIColor) {
        color.setFill()
        UIBezierPath(roundedRect: CGRect(x: 1, y: 7, width: 4, height: 16), cornerRadius: 2).fill()
        let shape = UIBezierPath(roundedRect: CGRect(x: 7, y: 2, width: 21, height: 26), cornerRadius: 6)
        shape.move(to: CGPoint(x: 14, y: 9))
        shape.addLine(to: CGPoint(x: 22, y: 15))
        shape.addLine(to: CGPoint(x: 14, y: 21))
        shape.close()
        shape.usesEvenOddFillRule = true
        shape.fill()
    }
}

private enum ClipsPage: String {
    case main, appearance, recommendations, transfer, feed, discussion, playback, friends, sources, storage, period, limit

    func title(_ ru: Bool) -> String {
        switch self {
        case .main: return PawlyGramClipsSettings.title(ru ? "ru" : "en")
        case .transfer: return ru ? "Перенос интересов" : "Transfer interests"
        case .recommendations: return ru ? "Рекомендации" : "Recommendations"
        case .appearance: return ru ? "Прозрачность и вкладки" : "Transparency and tabs"
        case .discussion: return ru ? "Комментарии" : "Comments"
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
    func videoAboveComments(_ section: Int32) {
        row(section, .header(ru ? "Просмотр с комментариями" : "Watching with comments"))
        toggle(section, .liftVideo, ru ? "Видео над панелью" : "Video above the panel")
        row(section, .footer(ru
            ? "Клип уменьшится и целиком поместится над комментариями. Если раскрыть панель на весь экран или закрыть её, видео вернётся на место."
            : "Fit the entire clip above comments. Expanding or closing the panel restores the usual size."))
    }
    let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
    let systemHint = ru
        ? "В iOS включено снижение прозрачности. Чтобы увидеть стекло, отключите его в разделе «Универсальный доступ» → «Дисплей и размер текста»."
        : "Reduce Transparency is on. Turn it off in iOS Settings → Accessibility → Display & Text Size to see glass."
    switch page {
    case .main:
        let off = ru ? "Выкл." : "Off"
        row(0, .header(ru ? "Просмотр" : "Watching clips"))
        let quality = settings.preferHD ? "HD" : (ru ? "Обычное" : "Standard")
        let mode = settings.fitVideo ? (ru ? "Вписать" : "Fit") : (ru ? "Весь экран" : "Fill")
        link(0, .playback, mode + " · " + quality)
        link(0, .appearance)
        link(0, .feed)
        let glass = settings.glassComments && !UIAccessibility.isReduceTransparencyEnabled
        let style = glass ? (ru ? "Стекло" : "Glass") : (ru ? "Сплошной фон" : "Solid")
        link(0, .discussion, settings.showComments ? style : off)
        link(0, .friends, settings.showFriends ? ClipsPage.period.valueTitle(settings.friendDays, ru: ru) : off)
        row(1, .header(ru ? "Для вас" : "For You"))
        link(1, .recommendations, settings.shuffle ? (ru ? "Случайно" : "Shuffle") : (settings.recommendations ? (ru ? "По интересам" : "Personalized") : off))
        row(1, .action(ru ? "Сбросить просмотренные" : "Reset watched clips", key, "rank.seen"))
        row(1, .footer(ru ? "Начните ленту заново с теми же интересами. Лайки и скрытые темы сохранятся." : "Start over with the same interests, likes and hidden topics."))
        row(2, .header(ru ? "История" : "History"))
        toggle(2, .history, ru ? "Сохранять историю" : "Save history")
        row(2, .action(ru ? "История просмотров" : "Watch history", key, "history"))
        row(2, .footer(ru ? "История хранится на этом устройстве отдельно для каждого аккаунта." : "Watch history is saved separately on this device for each account."))
        row(3, .header(ru ? "Данные и диагностика" : "Data and diagnostics"))
        link(3, .storage, ClipsPage.limit.valueTitle(settings.videoCacheMB, ru: ru))
        row(3, .action(ru ? "Журнал клипов" : "Clips log", key, "rank.log"))
        row(3, .footer(ru ? "Журнал остаётся на устройстве. При обращении в бот можно вставить нужные строки без личных данных." : "The log stays on your device. You can paste relevant lines into a report after removing personal data."))
        row(4, .header(ru ? "PawlyGram · публичная бета" : "PawlyGram · Public beta"))
        row(4, .choose(ru ? "Жалобы и предложения" : "Reports and feedback", "", "feedback"))
        row(4, .choose(ru ? "Сайт проекта" : "Project website", "pawlygram.lol", "website"))
        row(4, .footer(ru ? "Лента собирается из открытых репостов TikTok и заявок. Часть роликов попадает в неё без ручной проверки. Мы не выражаем поддержку взглядам авторов. Если увидите нарушение, нажмите ••• → «Пожаловаться на клип». Жалобу рассмотрит владелец PawlyGram." : "The feed includes public TikTok reposts and submissions. Some clips appear without prior review. Their views belong to the creators. Tap ••• → Report clip to ask PawlyGram to review it."))
        row(5, .action(ru ? "Сбросить настройки клипов" : "Reset Clips settings", key, "settings.reset"))
    case .recommendations:
        toggle(0, .recommendations, ru ? "Персональная лента" : "Personalized feed")
        toggle(0, .shuffle, ru ? "Перемешивать клипы" : "Shuffle clips")
        row(0, .footer(ru ? "Персональная лента учитывает ваши просмотры и реакции. Перемешивание показывает клипы в случайном порядке и отключает подбор по интересам." : "Personalization uses your views and reactions. Shuffle shows clips in random order and turns off personalization."))
        row(1, .header(ru ? "Мои интересы" : "My interests"))
        row(1, .action(ru ? "Темы и статистика" : "Topics and statistics", key, "rank.stats"))
        row(1, .footer(ru ? "Чаще хотите видеть какую-то тему? Выберите её в статистике и настройте, как часто она появляется." : "Choose a topic in statistics to adjust how often it appears."))
        row(2, .header(ru ? "Исключения" : "Exceptions"))
        row(2, .action(ru ? "Скрытые авторы" : "Hidden creators", key, "rank.hidden"))
        row(2, .action(ru ? "Скрытые темы" : "Hidden topics", key, "rank.hiddenTopics"))
        row(2, .footer(ru ? "Эти клипы не попадут в следующую подборку «Для вас»." : "These clips are excluded from your next For You feed."))
        row(3, .header(ru ? "Дополнительно" : "Advanced"))
        link(3, .transfer)
        row(3, .action(ru ? "Сбросить просмотренные" : "Reset watched clips", key, "rank.seen"))
        row(3, .footer(ru ? "Просмотренные клипы вернутся в ленту. Ваши интересы сохранятся." : "Show watched clips again and keep your interests."))
        row(4, .action(ru ? "Сбросить рекомендации" : "Reset recommendations", key, "rank.reset"))
        row(4, .footer(ru ? "Очистить накопленные предпочтения и заново настроить подборку." : "Clear learned interests and start personalizing again."))
    case .transfer:
        row(0, .action(ru ? "Учесть репосты TikTok" : "Use TikTok reposts", key, "rank.reposts"))
        row(1, .action(ru ? "Загрузить интересы из файла" : "Import interests", key, "rank.import"))
        row(1, .action(ru ? "Сохранить интересы в файл" : "Export interests", key, "rank.export"))
        row(1, .footer(ru ? "Файл содержит только список тем и их приоритет. Переписка и история просмотров остаются на устройстве." : "Only topics and their priority are included. Chats and watch history stay on this device."))
    case .feed:
        row(0, .header(ru ? "На экране" : "On screen"))
        toggle(0, .likes, ru ? "Лайки и вкладка «Нравится»" : "Like button and Likes tab")
        toggle(0, .counts, ru ? "Счётчики" : "Counts")
        row(1, .header(ru ? "Клипы из чатов" : "Clips from chats"))
        toggle(1, .reactToShares, ru ? "Ставить реакции в Telegram" : "React in Telegram")
        row(1, .footer(settings.reactToShares
            ? (ru ? "Лайк сохранит клип в «Нравится» и поставит ❤️ на сообщении в чате. Если в канале есть этот клип, реакция появится и там." : "Liking a clip saves it to Likes and adds a heart to the chat message and any matching channel post.")
            : (ru ? "Лайки из чатов и «Друзей» сохраняются только на этом устройстве. Уже отправленные реакции останутся в Telegram." : "Likes from chats and Friends stay on this device. Existing Telegram reactions are unchanged.")))
        toggle(2, .chatCovers, ru ? "Обложки из TikTok" : "TikTok previews in chats")
        row(2, .footer(ru
            ? "Если обложка не загружается из Telegram, PawlyGram запросит её у TikTok. Это касается и двух ближайших ссылок над экраном. Сервис увидит ваш IP и ссылку на клип ещё до нажатия. Текст сообщения и данные собеседника не передаются. При выключенной настройке используются только Telegram и кэш."
            : "If Telegram is slow or a preview is missing, PawlyGram asks TikTok. This includes up to two nearby links above the screen. TikTok can see your IP and the clip link before you tap. The message text and chat details stay private. Turn this off to use only Telegram and cached previews."))
    case .appearance:
        row(0, .header(ru ? "Прозрачный фон" : "Transparent background"))
        toggle(0, .glassComments, ru ? "Комментарии" : "Comments")
        toggle(0, .glassActions, ru ? "Лайки и действия" : "Likes and actions")
        toggle(0, .glassTabs, ru ? "Верхние вкладки" : "Feed tabs")
        row(0, .footer(reduceTransparency ? systemHint : (ru
            ? "Включите стекло для нужных панелей. У остальных будет сплошной тёмный фон."
            : "Turn on glass for the panels you want. The others will have a solid dark background.")))
        videoAboveComments(1)
        row(2, .header(ru ? "Нижняя панель Telegram" : "Telegram tab bar"))
        toggle(2, .contactsTab, ru ? "Контакты" : "Contacts")
        toggle(2, .callsTab, ru ? "Звонки" : "Calls")
        toggle(2, .clipsTab, ru ? "Клипы" : "Clips")
        row(2, .footer(ru ? "Чаты и настройки всегда видны. Даже если скрыть «Клипы», ролики из чатов можно открыть." : "Chats and Settings always stay visible. You can still open clips from chats."))
    case .discussion:
        toggle(0, .comments, ru ? "Показывать комментарии" : "Show comments")
        toggle(0, .popular, ru ? "Сначала популярные" : "Most liked first")
        toggle(0, .glassComments, ru ? "Прозрачный фон" : "Transparent background")
        row(0, .footer(reduceTransparency ? systemHint : (ru
            ? "Выключите прозрачность, если удобнее читать на сплошном тёмном фоне."
            : "Turn off transparency to read on a solid dark background.")))
        videoAboveComments(1)
        row(2, .header(ru ? "Показывать в обсуждениях" : "Show in discussions"))
        toggle(2, .relationships, ru ? "Метки у имён" : "Name labels")
        toggle(2, .voiceComments, ru ? "Голосовые сообщения" : "Voice messages")
        toggle(2, .stickerComments, ru ? "Стикеры" : "Stickers")
        row(2, .footer(ru ? "Нажмите «Друг» или «Знакомый» рядом с именем, чтобы узнать, почему появилась эта метка." : "Tap Friend or Known next to a name to see why the label appears."))
        let count = settings.ignoredCommenters.count
        row(3, .choose(ru ? "Скрытые пользователи" : "Hidden users", count == 0 ? (ru ? "Нет" : "None") : String(count), "ignore"))
        row(3, .footer(ru ? "Чтобы скрыть автора, удерживайте его комментарий. Фильтры действуют только для вас в «Клипах» и не блокируют личные сообщения." : "Hold a comment to hide its author. These filters only apply to your Clips and do not block private messages."))
        row(4, .action(ru ? "Удалить мои комментарии" : "Delete my comments", key, "comments.erase"))
        row(4, .footer(ru ? "Сначала покажем, сколько комментариев нашли. Работает и после отзыва согласия." : "Review the number of matches before deleting. Also works after withdrawing consent."))
    case .playback:
        row(0, .header(ru ? "Звук и качество" : "Sound and quality"))
        toggle(0, .showMusic, ru ? "Музыка в меню клипа" : "Sound in the clip menu")
        toggle(0, .mute, ru ? "Начинать без звука" : "Start muted")
        toggle(0, .hd, ru ? "Лучшее качество (HD)" : "Best quality (HD)")
        if settings.preferHD {
            row(0, .footer(ru ? "Плеер выбирает самое высокое доступное разрешение. Это может увеличить расход трафика." : "Clips plays the highest available resolution, which may use more data."))
        } else {
            row(0, .footer(ru ? "Плеер предпочитает обычное качество. Если оно недоступно, клип откроется в другом доступном качестве." : "Clips prefers standard quality and tries another version if needed."))
        }
        row(1, .header(ru ? "Размер видео" : "Video layout"))
        row(1, .check(ru ? "На весь экран" : "Fill screen", "video.fill", !settings.fitVideo))
        row(1, .check(ru ? "Вписать в экран" : "Fit to screen", "video.fit", settings.fitVideo))
        row(1, .footer(ru ? "«На весь экран» приближает вертикальные ролики формата около 9:16. «Вписать в экран» сохраняет больше деталей по краям. Квадратные и горизонтальные видео в обоих режимах видны целиком." : "Fill screen zooms portrait videos close to 9:16. Fit to screen keeps more detail at the edges. Both show square and landscape videos in full."))
        row(2, .header(ru ? "Управление" : "Controls"))
        toggle(2, .scrub, ru ? "Перемотка на паузе" : "Seek while paused")
        toggle(2, .speed, ru ? "Ускорение 2×" : "Hold for 2×")
        toggle(2, .doubleTap, ru ? "Двойной тап для лайка" : "Double tap to like")
        toggle(2, .haptics, ru ? "Тактильный отклик" : "Haptic feedback")
        row(2, .footer(ru ? "Для ускорения удерживайте левый или правый край видео. Чтобы приблизить видео или фото, разведите два пальца. В карусели проведите по точкам для быстрого перехода к фото." : "Hold either edge of the video to speed up. Spread two fingers to zoom in. Drag across the dots to jump to a photo."))
    case .friends:
        toggle(0, .friends, ru ? "Вкладка «Друзья»" : "Show Friends tab")
        link(0, .sources)
        link(0, .period, ClipsPage.period.valueTitle(settings.friendDays, ru: ru))
        toggle(0, .seen, ru ? "Показывать просмотренные" : "Include watched")
        row(0, .footer(ru ? "Здесь собраны клипы, которыми вы и ваши собеседники делились в выбранных чатах за этот период." : "Friends includes clips you sent and received in the selected chats during this period."))
        if settings.showFriends {
            toggle(1, .chatSequence, ru ? "Листать клипы этого чата" : "Browse clips in this chat")
        }
        toggle(1, .shareNotes, ru ? "Текст из чата поверх клипа" : "Message text on clips")
        toggle(1, .prepareReply, ru ? "Сразу отвечать в чате" : "Start a reply in chat")
        row(1, .footer(ru ? "Если скрыть текст из чата, над клипом останется только имя. Нажмите на него, чтобы открыть сообщение или сразу ответить." : "Hide the message text to show only a name. Tap it to open the message or start a reply."))
        row(2, .action(ru ? "Сбросить просмотры" : "Reset watched clips", key, "reset"))
        row(2, .footer(ru ? "Только для вкладки «Друзья»." : "Only affects the Friends tab."))
    case .sources:
        row(0, .header(ru ? "Искать клипы" : "Look for clips in"))
        toggle(0, .selectedOnly, ru ? "Только выбранные чаты" : "Selected chats only")
        if !settings.selectedOnly {
            toggle(0, .privateClips, ru ? "Личные чаты" : "Private chats")
            toggle(0, .groups, ru ? "Группы" : "Groups")
            toggle(0, .channels, ru ? "Каналы" : "Channels")
            toggle(0, .bots, ru ? "Боты" : "Bots")
        }
        row(0, .footer(ru ? "Чаты из списка «Всегда показывать» учитываются независимо от типа. Исключения также скрывают сообщения выбранных авторов в группах." : "Always Include overrides chat type. Exceptions also hide selected authors in groups."))
        row(1, .header(ru ? "Исключения" : "Exceptions"))
        let none = ru ? "Нет" : "None"
        row(1, .choose(ru ? "Всегда показывать" : "Always include", settings.selectedChats.isEmpty ? none : String(settings.selectedChats.count), "add"))
        row(1, .choose(ru ? "Никогда не показывать" : "Never include", settings.excludedChats.isEmpty ? none : String(settings.excludedChats.count), "exclude"))
        row(1, .footer(ru ? "Выберите людей, группы, ботов или каналы. При добавлении чата в один список он удаляется из другого." : "Choose people, groups, bots or channels. Adding a chat moves it out of the other list."))
    case .storage:
        row(0, .header(ru ? "В памяти устройства" : "On this device"))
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
    var confirmReset: (() -> Void)?
    var openCleanup: (() -> Void)?
    var openProjectLink: ((String) -> Void)?
    let actions = ClipsSettingsActions(update: { option, value in
        model.current[keyPath: option.path] = value
        if option == .recommendations && value { model.current.shuffle = false }
        if option == .shuffle && value { model.current.recommendations = false }
        model.commit()
    }, choose: { command in
        if command == "feedback" || command == "website" {
            openProjectLink?(command == "feedback" ? "https://t.me/pawlygrambot?start=feedback" : "https://pawlygram.lol/")
            return
        }
        if command == "comments.erase" {
            openCleanup?()
            return
        }
        if command == "settings.reset" {
            confirmReset?()
            return
        }
        if page == .playback && command.hasPrefix("video.") {
            model.current.fitVideo = command != "video.fill"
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
        if command == "add" || command == "exclude" || command == "ignore" {
            let ignoring = command == "ignore"
            let include = command == "add"
            let title = ignoring ? (ru ? "Скрытые пользователи" : "Hidden users") : include ? (ru ? "Показывать" : "Include") : (ru ? "Не показывать" : "Exclude")
            let list = ignoring ? model.current.ignoredCommenters : include ? model.current.selectedChats : model.current.excludedChats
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
                            if ignoring { continue }
                            if include { model.current.excludedChats[key] = nil }
                            else { model.current.selectedChats[key] = nil }
                        }
                        if ignoring { model.current.ignoredCommenters = values }
                        else if include { model.current.selectedChats = values }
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
    openProjectLink = { [weak controller] url in
        guard let navigation = controller?.navigationController as? NavigationController else { return }
        context.sharedContext.openExternalUrl(context: context, urlContext: .generic,
            url: url, forceExternal: false,
            presentationData: context.sharedContext.currentPresentationData.with { $0 },
            navigationController: navigation, dismissInput: {})
    }
    openCleanup = { [weak controller] in
        guard let controller else { return }
        presentPawlyGramCommentCleanup(context: context, from: controller)
    }
    confirmReset = { [weak controller, weak model] in
        guard let model, var presenter = controller?.view.window?.rootViewController else { return }
        while let next = presenter.presentedViewController { presenter = next }
        let ru = model.context.sharedContext.currentPresentationData.with { $0.strings.primaryComponent.languageCode.lowercased().hasPrefix("ru") }
        let message = ru
            ? "Настройки этого аккаунта вернутся к исходным. Списки исключений в «Друзьях» и скрытых пользователей в комментариях очистятся. Лайки, просмотры, интересы, скрытые авторы и темы сохранятся."
            : "Restores defaults for this account and clears Friends exceptions and hidden commenters. Likes, watch history, interests, hidden creators and topics are kept."
        let alert = UIAlertController(title: ru ? "Сбросить настройки клипов?" : "Reset Clips settings?", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: ru ? "Сбросить" : "Reset", style: .destructive) { _ in
            model.current = PawlyGramClipsSettings()
            model.commit()
        })
        presenter.present(alert, animated: true)
    }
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
        (.main, ["PawlyGram", "TikTok", "клипы", "clips", "история", "history", "журнал", "log", "обратная связь", "ошибки", "предложения", "сайт", "пожаловаться", "feedback", "website", "beta", "сбросить настройки", "reset settings"]),
        (.transfer, ["импорт", "экспорт", "репосты", "reposts", "import", "export"]),
        (.recommendations, ["рекомендации", "статистика", "сбросить просмотренные", "темы", "скрытые авторы", "перемешать", "shuffle", "stats", "recommendations"]),
        (.feed, ["лайки", "реакции", "обложки", "предпросмотр", "likes", "reactions", "previews", "covers"]),
        (.appearance, ["оформление", "вкладки", "панель", "звонки", "контакты", "прозрачность", "стекло", "сплошной фон", "прозрачный фон", "видео над комментариями", "видео над панелью", "transparency", "appearance", "tabs", "calls", "contacts", "glass", "translucent"]),
        (.discussion, ["комментарии", "удалить мои комментарии", "мои ответы", "delete my comments", "прозрачность", "стекло", "фон комментариев", "метки", "видео над комментариями", "видео над панелью", "video above comments", "transparency", "игнор", "скрытые пользователи", "знакомый", "друг", "стикеры", "голосовые", "comments", "stickers", "voice", "ignore"]),
        (.playback, ["звук", "музыка", "трек", "music", "видео целиком", "вписать", "на весь экран", "умный", "размер", "smart", "fit video", "жесты", "качество", "перемотка", "HD", "карусель", "фото", "точки", "ускорение", "2x", "2×", "speed", "carousel", "playback", "quality", "mute", "seek"]),
        (.friends, ["друзья", "просмотренные", "ответ", "текст сообщения", "friends", "watched", "reply", "message text"]),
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

// The same privacy control is available from Settings, the Clips access
// screen and the bot help link. Presenting it never starts a search or deletion.
public func presentPawlyGramCommentCleanup(context: AccountContext, from source: UIViewController) {
    guard var presenter = source.viewIfLoaded?.window?.rootViewController else { return }
    while let next = presenter.presentedViewController {
        if next is PawlyGramCommentCleanupController { return }
        presenter = next
    }
    guard !(presenter is UIAlertController), !presenter.isBeingDismissed else { return }
    source.viewIfLoaded?.endEditing(true)
    let screen = PawlyGramCommentCleanupController(context: context)
    presenter.present(screen, animated: true)
}

private final class PawlyGramCommentCleanupController: UIViewController {
    private enum Stage { case intro, search, preview, deleting, done, interrupted }
    private let context: AccountContext
    private let ru: Bool
    private let request = MetaDisposable()
    private var stage: Stage = .intro
    private var pages = [PawlyGramCommentPage]()
    private var scanned = 0
    private var unverified = 0
    private var total = 0
    private var confirmed = 0
    private var attempted = 0
    private var stopRequested = false
    private var generation = 0
    private let symbol = UIImageView()
    private let headline = UILabel()
    private let detail = UILabel()
    private let note = UILabel()
    private let meter = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let primary = UIButton(type: .system)
    private let secondary = UIButton(type: .system)

    init(context: AccountContext) {
        self.context = context
        self.ru = context.sharedContext.currentPresentationData.with { $0.strings.primaryComponent.languageCode.lowercased().hasPrefix("ru") }
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
    }

    required init?(coder: NSCoder) { return nil }
    deinit { request.dispose() }

    private func tr(_ russian: String, _ english: String) -> String { ru ? russian : english }
    private var accountLabel: String {
        tr("Аккаунт Telegram", "Telegram account") + " · " + String(context.account.peerId.id._internalGetInt64Value())
    }
    private var exclusions: String {
        unverified == 0 ? "" : tr("\nДругие ветки и неподтверждённые ответы пропущены · \(unverified).",
                                   "\nSkipped replies in other or unverified threads · \(unverified).")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let identity = UILabel()
        identity.text = accountLabel
        identity.textColor = .secondaryLabel
        identity.font = .preferredFont(forTextStyle: .footnote)
        headline.font = .preferredFont(forTextStyle: .title1)
        headline.accessibilityTraits = .header
        detail.font = .preferredFont(forTextStyle: .body)
        note.font = .preferredFont(forTextStyle: .subheadline)
        note.textColor = .secondaryLabel
        for label in [headline, detail, note, identity] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        symbol.contentMode = .scaleAspectFit
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 54, weight: .medium)
        symbol.heightAnchor.constraint(equalToConstant: 70).isActive = true
        let card = UIStackView(arrangedSubviews: [detail, spinner, meter, note])
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
        card.axis = .vertical
        card.spacing = 14
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 20, leading: 18, bottom: 20, trailing: 18)
        let stack = UIStackView(arrangedSubviews: [symbol, headline, identity, card, primary, secondary])
        stack.axis = .vertical
        stack.spacing = 16
        stack.setCustomSpacing(6, after: headline)
        stack.setCustomSpacing(24, after: identity)
        stack.setCustomSpacing(24, after: card)
        stack.setCustomSpacing(4, after: primary)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 42),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
            primary.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            secondary.heightAnchor.constraint(greaterThanOrEqualToConstant: 46)
        ])
        primary.addTarget(self, action: #selector(startOrConfirm), for: .touchUpInside)
        secondary.addTarget(self, action: #selector(stopOrClose), for: .touchUpInside)
        show(.intro)
    }

    private func show(_ newStage: Stage) {
        stage = newStage
        let busy = stage == .search || stage == .deleting
        isModalInPresentation = busy
        spinner.isHidden = stage != .search
        if stage == .search { spinner.startAnimating() } else { spinner.stopAnimating() }
        meter.isHidden = stage != .deleting
        primary.isHidden = busy
        secondary.isEnabled = !busy || !stopRequested
        secondary.setTitle(busy ? tr("Остановить", "Stop") : tr("Закрыть", "Close"), for: .normal)
        var button = UIButton.Configuration.filled()
        button.cornerStyle = .capsule
        button.buttonSize = .large
        button.title = tr("Найти комментарии", "Find comments")
        symbol.tintColor = .systemBlue
        symbol.image = UIImage(systemName: "bubble.left.and.bubble.right.fill")
        switch stage {
        case .intro:
            headline.text = tr("Мои комментарии", "My comments")
            detail.text = tr("Найдём ваши комментарии и ответы под клипами PawlyGram, включая голосовые и стикеры. Вы увидите количество перед удалением.",
                             "Find your comments and replies on PawlyGram clips, including voice messages and stickers. Review the count before deleting.")
            note.text = tr("Поиск идёт в Telegram с этого аккаунта. Доступ к клипам и согласие с правилами не нужны. Личные чаты и чужие сообщения останутся без изменений.",
                           "Search uses this Telegram account. You don't need Clips access or consent. Private chats and other people's messages stay untouched.")
        case .search:
            headline.text = tr("Ищем в обсуждениях", "Searching discussions")
            detail.text = tr("Проверено сообщений · \(scanned)\nНайдено комментариев · \(total)", "Messages checked · \(scanned)\nComments found · \(total)")
            note.text = tr("Можно остановить поиск. Пока ничего не удалено.", "You can stop the search. Nothing has been deleted.")
        case .preview:
            headline.text = tr("Найдено · \(total)", "Found · \(total)")
            detail.text = tr("Проверено сообщений · \(scanned).", "Messages checked · \(scanned).") + exclusions
            note.text = tr("Удаление действует для всех в Telegram. Пересланные копии, скриншоты и ответы других людей могут остаться. Ваше согласие не изменится.",
                           "Deletion affects everyone in Telegram. Forwarded copies, screenshots and other people's replies may remain. Your consent stays unchanged.")
            primary.isHidden = total == 0
            button.baseBackgroundColor = .systemRed
            button.title = tr("Удалить найденные", "Delete matches")
        case .deleting:
            headline.text = stopRequested ? tr("Останавливаем…", "Stopping…") : tr("Удаляем комментарии", "Deleting comments")
            meter.setProgress(Float(attempted) / Float(max(total, 1)), animated: !UIAccessibility.isReduceMotionEnabled)
            meter.accessibilityLabel = tr("Проверено при удалении", "Processed for deletion")
            detail.text = tr("Проверено · \(attempted) из \(total)\nУдалено · \(confirmed)", "Processed · \(attempted) of \(total)\nDeleted · \(confirmed)")
            note.text = tr("Оставьте окно открытым. При остановке текущий запрос завершится. Уже удалённое вернуть нельзя.",
                           "Keep this sheet open. Stopping lets the current request finish. Deleted comments can't be restored.")
        case .done:
            let complete = total == confirmed
            symbol.image = UIImage(systemName: complete ? "checkmark.circle.fill" : "info.circle.fill")
            if complete { symbol.tintColor = .systemGreen }
            headline.text = complete ? tr("Удаление завершено", "Deletion complete") : (stopRequested
                ? tr("Удаление остановлено", "Deletion stopped")
                : tr("Удалено не всё", "Some comments remain"))
            detail.text = tr("Удалено · \(confirmed) из \(total)", "Deleted · \(confirmed) of \(total)") + exclusions
            note.text = tr("Учтены только подтверждённые удаления. Новые комментарии и копии вне обсуждения не затронуты.",
                           "Only confirmed deletions are counted. New comments and copies outside the discussion were left alone.")
            button.title = tr("Проверить ещё раз", "Check again")
        case .interrupted:
            symbol.image = UIImage(systemName: "exclamationmark.circle.fill")
            symbol.tintColor = .systemOrange
            headline.text = tr("Проверка прервана", "Check interrupted")
            detail.text = tr("Проверено сообщений · \(scanned)\nПодтверждено удалений · \(confirmed)", "Messages checked · \(scanned)\nConfirmed deletions · \(confirmed)")
            note.text = tr("Telegram не подтвердил запрос. Проверьте связь и доступ к обсуждениям. Позже повторите поиск — он покажет, что осталось.",
                           "Telegram couldn't confirm the request. Check your connection and access to the discussion. Search again later to see what remains.")
            button.title = tr("Повторить поиск", "Search again")
        }
        primary.configuration = button
    }

    @objc private func startOrConfirm() {
        switch stage {
        case .intro, .done, .interrupted:
            generation += 1
            pages.removeAll()
            scanned = 0
            unverified = 0
            total = 0
            attempted = 0
            confirmed = 0
            stopRequested = false
            meter.progress = 0
            show(.search)
            scan(after: nil)
        case .preview:
            guard total > 0 else { return }
            let alert = UIAlertController(title: tr("Удалить для всех?", "Delete for everyone?"),
                message: accountLabel + "\n" + tr("Комментарии и ответы · \(total). Отменить удаление нельзя.", "Comments and replies · \(total). This can't be undone."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: tr("Отмена", "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: tr("Удалить", "Delete"), style: .destructive) { [weak self] _ in
                guard let self, self.stage == .preview else { return }
                self.show(.deleting)
                self.removePage(0)
            })
            present(alert, animated: true)
        case .search, .deleting: break
        }
    }

    @objc private func stopOrClose() {
        if stage == .deleting {
            stopRequested = true
            show(.deleting)
        } else if stage == .search {
            generation += 1
            request.set(nil)
            pages.removeAll()
            show(.intro)
        } else {
            dismiss(animated: true)
        }
    }

    private func scan(after previous: PawlyGramCommentPage?) {
        let token = generation
        request.set((context.engine.messages.pawlyGramCommentPage(after: previous)
            |> take(1) |> deliverOnMainQueue
            |> timeout(45, queue: .mainQueue(), alternate: .single(nil))).start(next: { [weak self] value in
                guard let self, self.stage == .search, self.generation == token else { return }
                guard let page = value else { self.show(.interrupted); return }
                self.scanned += page.checked
                self.unverified += page.unresolved
                self.total += page.count
                if page.count > 0 { self.pages.append(page) }
                if page.nextOffset != nil {
                    self.show(.search)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        guard let self, self.stage == .search, self.generation == token else { return }
                        self.scan(after: page)
                    }
                } else {
                    self.show(.preview)
                }
            }))
    }

    private func removePage(_ index: Int) {
        guard !stopRequested, index < pages.count else { show(.done); return }
        guard viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active else {
            stopRequested = true
            show(.done)
            return
        }
        let page = pages[index]
        request.set((context.engine.messages.removePawlyGramComments(page)
            |> take(1) |> deliverOnMainQueue
            |> timeout(60, queue: .mainQueue(), alternate: .single(nil))).start(next: { [weak self] value in
                guard let self, self.stage == .deleting else { return }
                guard let count = value else { self.show(.interrupted); return }
                self.attempted += page.count
                self.confirmed += count
                self.show(.deleting)
                if self.stopRequested || index + 1 == self.pages.count {
                    self.show(.done)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                        self?.removePage(index + 1)
                    }
                }
            }))
    }
}
