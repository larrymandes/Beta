import UIKit
import Display
import SettingsUI
import AccountContext
import TelegramCore
import SwiftSignalKit

struct ClipHeart {
    var count = 0
    var liked = false

    static func isHeart(_ value: String) -> Bool {
        value == "❤" || value == "❤️"
    }

    mutating func select(_ desired: Bool) {
        guard liked != desired else { return }
        count = max(0, count + (desired ? 1 : -1))
        liked = desired
    }

    // Only the most recent tap may complete the UI. A delayed or missing
    // update of the local history is not a negative acknowledgement.
    func outcome(for desired: Bool, status: ClipReactionStatus) -> ClipReactionStatus {
        if status == .uncertain && liked == desired { return .applied }
        return status
    }
}

extension ClipHeart {
    init(_ message: EngineMessage) {
        self.init()
        let reactions = message.attributes.compactMap { $0 as? ReactionsMessageAttribute }.first?.reactions ?? []
        for reaction in reactions {
            if case let .builtin(value) = reaction.value, Self.isHeart(value) {
                liked = reaction.isSelected
                count = Int(reaction.count)
                break
            }
        }
    }

    // sendReaction replaces the whole free selection. Keep the most recent
    // other choices when adding a heart up to this account's reaction limit.
    static func selection(_ message: EngineMessage, desired: Bool) -> [UpdateMessageReaction] {
        let reactions = message.attributes.compactMap { $0 as? ReactionsMessageAttribute }.first?.reactions ?? []
        var selected: [UpdateMessageReaction] = []
        let mine = reactions.filter { $0.isSelected }.sorted { ($0.chosenOrder ?? 0) < ($1.chosenOrder ?? 0) }
        for reaction in mine {
            switch reaction.value {
            case let .builtin(value) where !isHeart(value): selected.append(.builtin(value))
            case let .custom(fileId): selected.append(.custom(fileId: fileId, file: nil))
            default: break
            }
        }
        if desired { selected.append(.builtin("❤")) }
        return selected
    }
}

// Serialize mutations per message. A new tap can supersede an unsent value,
// but can't cancel an RPC already accepted by Telegram. Each chat and the
// matching public post have independent queues.
final class ClipHeartWriter {
    private struct Intent {
        let desired: Bool
        let peer: EnginePeer?
        let expectedPost: URL?
        let completion: (ClipHeart?, ClipReactionStatus) -> Void
    }

    private final class Write {
        let disposable = MetaDisposable()
        var intent: Intent

        init(_ intent: Intent) { self.intent = intent }
        deinit { disposable.dispose() }
    }

    private let context: AccountContext
    private var writes: [EngineMessage.Id: Write] = [:]
    init(context: AccountContext) { self.context = context }

    func busy(_ id: EngineMessage.Id) -> Bool { writes[id] != nil }

    func set(_ desired: Bool, id: EngineMessage.Id, peer: EnginePeer? = nil, expectedPost: URL? = nil, completion: @escaping (ClipHeart?, ClipReactionStatus) -> Void) {
        let intent = Intent(desired: desired, peer: peer, expectedPost: expectedPost, completion: completion)
        if let write = writes[id] {
            write.intent = intent
            return
        }
        let write = Write(intent)
        writes[id] = write
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak write] in
            guard let write else { return }
            self?.read(id, write, checking: nil)
        }
    }

    private func read(_ id: EngineMessage.Id, _ write: Write, checking: Intent?) {
        guard writes[id] === write else { return }
        let request = context.engine.messages.getClipReactionTarget(id, peer: write.intent.peer)
        |> timeout(10.0, queue: .mainQueue(), alternate: .single(.result([])))
        |> deliverOnMainQueue
        write.disposable.set(request.start(next: { [weak self, weak write] value in
            guard let self, let write, self.writes[id] === write, case let .result(messages) = value else { return }
            let intent = checking ?? write.intent
            guard let raw = messages.first(where: { $0.id == id }),
                  intent.expectedPost == nil || PawlyGramClip.firstPost(in: raw.text) == intent.expectedPost else {
                self.finish(id, write, intent, nil, checking == nil ? .unavailable : .uncertain)
                return
            }
            let message = EngineMessage(raw)
            if checking != nil {
                let actual = ClipHeart(message)
                self.finish(id, write, intent, actual, actual.outcome(for: intent.desired, status: .uncertain))
            } else {
                self.send(id, write, intent, message)
            }
        }, error: { [weak self, weak write] _ in
            guard let write else { return }
            self?.finish(id, write, checking ?? write.intent, nil, checking == nil ? .restricted : .uncertain)
        }))
    }

    private func send(_ id: EngineMessage.Id, _ write: Write, _ intent: Intent, _ message: EngineMessage) {
        let selected = ClipHeart.selection(message, desired: intent.desired)
        let actual = ClipHeart(message)
        let request = context.engine.messages.sendClipReactions(message: message, reactions: selected)
        |> timeout(15.0, queue: .mainQueue(), alternate: .single(.uncertain))
        |> deliverOnMainQueue
        write.disposable.set(request.start(next: { [weak self, weak write] status in
            guard let self, let write, self.writes[id] === write else { return }
            if status == .uncertain {
                // Only reconcile a lost reply. A successful RPC is authoritative,
                // even if the cached history hasn't applied its updates yet.
                self.read(id, write, checking: intent)
                return
            }
            var heart = actual
            if status == .applied { heart.select(intent.desired) }
            self.finish(id, write, intent, heart, status)
        }))
    }

    private func finish(_ id: EngineMessage.Id, _ write: Write, _ intent: Intent, _ actual: ClipHeart?, _ status: ClipReactionStatus) {
        guard writes[id] === write else { return }
        let latest = write.intent
        if latest.desired != intent.desired || latest.expectedPost != intent.expectedPost {
            read(id, write, checking: nil)
            return
        }
        writes[id] = nil
        write.disposable.dispose()
        latest.completion(actual, status)
    }
}

private struct ClipPost {
    let id: EngineMessage.Id
    let url: URL
    let linkedId: String?
    var replies: Int
    var liked: Bool
    var confirmed: Bool

    init(message: EngineMessage, url: URL) {
        self.id = message.id
        self.url = url
        replies = Int(message.attributes.compactMap { $0 as? ReplyThreadMessageAttribute }.first?.count ?? 0)
        let selected = ClipHeart(message).liked
        liked = selected
        confirmed = selected
        if PawlyGramClip.isPostPath(url.path) {
            linkedId = url.lastPathComponent
        } else {
            linkedId = message.media.compactMap { media -> String? in
                guard let page = media as? TelegramMediaWebpage, case let .Loaded(data) = page.content,
                      let link = PawlyGramClip.postURL(data.url), PawlyGramClip.isPostPath(link.path),
                      PawlyGramClip.firstPost(in: message.text) == url,
                      message.text.split(whereSeparator: { $0.isWhitespace }).count == 1 else { return nil }
                return link.lastPathComponent
            }.first
        }
    }
}

// Independent cursors and request lifetimes prevent a slow forward search
// from blocking a swipe towards earlier shares.
private final class ClipChatSide {
    let request = MetaDisposable()
    var cursor: EngineMessage.Id?
    var window = PGChatWindow()
    var budget = 4
    var reading = false
    var failed = false
    var waitingForMedia = false
    var missingTail = false

    func cancel() {
        request.set(nil)
        reading = false
        waitingForMedia = false
    }

    deinit { request.dispose() }
}

final class PawlyGramClipsFeed {
    private let context: AccountContext
    let details = URLSession(configuration: .ephemeral)
    private var waitingForControl = false
    private var wantsFeed = false
    // The chat owns scheduling. Join identical requests from multiple open
    // views and keep every waiter, including while the first manifest loads.
    private var previews: [URL: PGClipPreview] = [:]
    private let previewSession = PGClipPreview.makeSession()
    private var knownRevision: UInt64?
    var disabledReason: String? { recommendations.monitor.reason }
    var permitted: Bool { hasAccess && recommendations.monitor.allowed && !waitingForControl }
    private var accessKey: String {
        PawlyGramClipsSettings.storage(context) + ".consent.v1." + String(context.account.peerId.id._internalGetInt64Value())
    }
    var hasAccess: Bool {
        let age = Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: accessKey)
        return age >= 0 && age < 86400
    }
    private let accessProbe = MetaDisposable()
    private var accessExpiry: DispatchWorkItem?
    private(set) var checkingAccess = false
    private func setExpiry() {
        accessExpiry?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.hasAccess else { return }
            self.configureChatCovers(false)
            self.controlChanged()
        }
        accessExpiry = task
        let ttl = UserDefaults.standard.double(forKey: accessKey) + 86400 - Date().timeIntervalSince1970
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, ttl + 1), execute: task)
    }

    // Only the private bot can confirm consent. There is deliberately no path
    // from the client to the "agree" callback, including on first launch.
    func checkAccess(_ completion: @escaping (Bool) -> Void) {
        guard !checkingAccess else { return }
        if hasAccess { completion(true); return }
        checkingAccess = true
        let bot = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(9011045578))
        let engine = context.engine
        let id = UserDefaults.standard.integer(forKey: accessKey + ".message")
        let receipt: Signal<Int32?, NoError>
        if id > 0, let stored = Int32(exactly: id) {
            receipt = .single(stored)
        } else {
            receipt = engine.data.get(TelegramEngine.EngineData.Item.Messages.ChatListIndex(id: bot))
            |> take(1)
            |> mapToSignal { index -> Signal<Int32?, NoError> in
                guard index != nil else { return .single(nil) }
                return engine.messages.clipHistory(peer: bot)
                |> take(1)
                |> map { messages -> Int32? in
                    messages.first(where: { message in
                        message.id.peerId == bot && message.id.namespace == Namespaces.Message.Cloud &&
                        message.author?.id == bot && message.forwardInfo == nil &&
                        message.text.hasPrefix("Доступ к клипам открыт · v1\n")
                    })?.id.id
                }
            }
        }
        let query = receipt |> mapToSignal { mid -> Signal<Int32?, NoError> in
            guard let mid else { return .single(nil) }
            let message = EngineMessage.Id(peerId: bot, namespace: Namespaces.Message.Cloud, id: mid)
            return engine.messages.requestMessageActionCallback(messageId: message, isGame: false, password: nil,
                data: EngineMemoryBuffer(data: Data("fb:access:1".utf8)))
            |> map { answer -> Int32? in
                switch answer {
                case let .toast(text), let .alert(text):
                    return text == "Доступ к клипам открыт · v1" ? mid : nil
                default: return nil
                }
            }
            |> `catch` { _ -> Signal<Int32?, NoError> in .single(nil) }
        }
        accessProbe.set((query |> take(1) |> deliverOnMainQueue
            |> timeout(12, queue: .mainQueue(), alternate: .single(nil))).start(next: { [weak self] mid in
            guard let self else { return }
            self.checkingAccess = false
            guard let mid else {
                UserDefaults.standard.removeObject(forKey: self.accessKey + ".message")
                completion(false)
                return
            }
            UserDefaults.standard.set(Int(mid), forKey: self.accessKey + ".message")
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: self.accessKey)
            self.setExpiry()
            self.configureChatCovers(PawlyGramClipsSettings(context: self.context).chatCovers)
            completion(true)
        }))
    }
    var stopped: (() -> Void)?

    func checkControl(force: Bool = false) {
        guard hasAccess else { return }
        recommendations.monitor.check(force: force)
    }

    private func controlChanged() {
        let revision = recommendations.monitor.directory?.header.revision
        let resume = waitingForControl || (revision != nil && revision != knownRevision)
        if knownRevision != revision {
            emptySearch.removeAll()
            if lookup == nil { lookupClip = nil }
        }
        knownRevision = revision
        waitingForControl = false
        if !permitted {
            cancelShareLookups()
            generation += 1
            cancelPreviews()
            recommendations.reset()
            page.set(nil)
            earlier.cancel()
            later.cancel()
            latest.set(nil)
            cancelLookup()
            stopWarmup()
            for task in tasks.values { task.cancel() }
            tasks.removeAll()
            resolved.removeAll()
            slow.removeAll()
            skipped.removeAll()
            missingUntil.removeAll()
            rejected.removeAll()
            refreshed.removeAll()
            failures = 0
            items.removeAll()
            loading = false
            reading = false
            failed = disabledReason == nil
            stopped?()
            changed?()
        } else {
            if wantsFeed && (resume || items.isEmpty || recommendations.catalogFailed) {
                if ranked && !reading { recommendations.retryCatalog() }
                failed = false
                pump()
            }
            for preview in Array(previews.values) where !preview.running { startPreview(preview) }
        }
    }

    private let page = MetaDisposable()
    private let latest = MetaDisposable()
    let hearts: ClipHeartWriter
    private var lookup: DisposableSet?
    private var lookupClip: PawlyGramClip?
    private var lookupMid: Int32?
    private var lookupAnswer: ((Bool) -> Void)?
    private var emptySearch = Set<String>()
    private var reactionLookups: [String: DisposableSet] = [:]
    private var postByClip = [String: Int32]()
    private let localKey: String
    private var localLikes: [String]
    private struct SavedShare: Codable {
        let link: String
        let peer: Int64?
        let message: Int32?
        var channelPost: Int32? = nil
        // Optional for bookmarks created by older builds. Undoing a local
        // bookmark must never remove a reaction the user left in Telegram.
        var localOnly: Bool? = nil
        var source: EngineMessage.Id? {
            guard let peer, let message, message > 0 else { return nil }
            return EngineMessage.Id(peerId: EnginePeer.Id(peer), namespace: Namespaces.Message.Cloud, id: message)
        }
    }
    private var savedShares: [String: SavedShare] = [:]
    // Snapshot membership, never the heart state. A second tap can undo an
    // accidental unlike without jumping to another video.
    private var displayedShares: [(String, URL)] = []
    private var displayedSources: [String: SavedShare] = [:]
    private var displayedLikes = Set<Int32>()
    private var shareSelections: [EngineMessage.Id: Bool] = [:]
    private var aliases: [String: String] = [:]
    private var peerId: EnginePeer.Id?
    private var state: SearchMessagesState?
    private var posts: [Int32: ClipPost] = [:]
    private var withdrawn = Set<Int32>()
    func withdraw(_ mid: Int32) {
        withdrawn.insert(mid)
        if !friends && !likedOnly { pump() }
    }
    private var order = PawlyGramClipOrder()
    let recommendations: PGRecommendations
    private(set) var personalize = true
    var scope: PGRanker.Scope? { recommendations.scope }
    private var ranked: Bool { scope != nil || (personalize && !shuffle && !friends && !likedOnly) }
    private var selectionHasOverflow = false
    var finishedCatalog: Bool {
        if !submissions.isEmpty { return !loading && items.count + skipped.count >= submissions.count }
        if scope != nil && selectionHasOverflow { return false }
        if scope == nil && shuffle && !friends && !likedOnly { return exhausted && !failed }
        return ranked && recommendations.exhausted && !recommendations.fallback && !recommendations.catalogFailed
    }
    var canReplay: Bool {
        !isSelection && permitted && finishedCatalog && !loading &&
            recommendations.history.events.contains(where: { entry in
                let event = entry.value
                return event.excludedAsSeen && event.mark >= 0 && !event.liked && !self.recommendations.savedLikes.contains(entry.key)
            })
    }

    func learningId(_ clip: PawlyGramClip) -> UInt64? {
        guard (ranked || shuffle && !friends && !likedOnly), clip.friendKey == nil, clip.channelId != nil, clip.source != standalone else { return nil }
        return UInt64(clip.id)
    }
    private(set) var shuffle = false
    private var lookAhead = 7
    private var shownThrough = 0
    private var exhausted = false
    private var failures = 0
    // A few missing posts should not strand a new viewer on an empty page.
    // Stay conservative on transport errors and background preloading.
    private var failureLimit: Int {
        ranked && standalone == nil && !warmingStartup && (items.isEmpty || scope != nil) ? 10 : 5
    }
    private var missingUntil: [URL: Date] = [:]
    private var reading = false
    private var resolved: [URL: (Date, PawlyGramClip)] = [:]
    private var tasks: [URL: URLSessionDataTask] = [:]
    private var skipped = Set<URL>()
    private var slow = Set<URL>()
    private var standalone: URL?
    var isRecommendationFeed: Bool {
        permitted && !anchored && !friends && !likedOnly && !reviewing
    }

    // Drop the outgoing page only once the player has switched. Do not lose the
    // next item's prepared decoder, or remove the same link from chat / Likes.
    func removeDislikedPage(at index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
        if shownThrough > index { shownThrough -= 1 }
    }
    private var friendState: SearchMessagesState?
    private var chatAnchor: EngineMessage?
    private var earlier = ClipChatSide()
    private var later = ClipChatSide()
    private var didSearchChat = false
    private var beforeLimit = 1
    private var beforeCount = 0
    var anchored: Bool { chatAnchor != nil }
    private(set) var submissions: [PGReviewCard] = []
    var isSelection: Bool { scope != nil || !submissions.isEmpty }
    func submission(_ clip: PawlyGramClip) -> PGReviewCard? {
        submissions.first { $0.link.lastPathComponent == clip.id }
    }
    var reviewing: Bool {
        if !submissions.isEmpty { return true }
        guard let chatAnchor, let card = PGReviewCard(chatAnchor) else { return false }
        return card.link == standalone
    }
    private var friendRows: [(String, URL)] = []
    private var friendMessages: [String: EngineMessage] = [:]
    private var friendSeen = Set<String>()
    private var friendEnd = false
    private var friendFilter: PawlyGramClipsSettings?
    private var friendSince: Int32?
    private var warmingStartup = false
    var videoCache: PawlyGramVideoCache { PawlyGramVideoCache.forSession(details) }
    var hasWatchedMatches = false
    var hasFriendSources: Bool {
        guard let f = friendFilter else { return true }
        return !f.selectedChats.isEmpty || (!f.selectedOnly && (f.privateClips || f.groupClips || f.channelClips || f.botClips))
    }
    func friendSourcesChanged(_ next: PawlyGramClipsSettings) -> Bool {
        guard let old = friendFilter else { return true }
        return old.friendDays != next.friendDays || old.includeSeen != next.includeSeen ||
            old.privateClips != next.privateClips || old.groupClips != next.groupClips ||
            old.channelClips != next.channelClips || old.botClips != next.botClips ||
            old.selectedOnly != next.selectedOnly || old.selectedChats != next.selectedChats ||
            old.excludedChats != next.excludedChats
    }

    func warmStartup(_ preferences: PawlyGramClipsSettings) {
        guard hasAccess else { return }
        videoCache.configure(megabytes: preferences.videoCacheMB)
        // The small verified directory also carries the public supporter list.
        checkControl()
        guard preferences.preload, preferences.startupPreload, preferences.videoCacheMB > 0 else { return }
        warmingStartup = true
        shuffle = preferences.shuffle
        personalize = preferences.recommendations
        hd = preferences.preferHD
        limit = 2
        pump()
    }

    func stopWarmup() {
        warmingStartup = false
        videoCache.cancelWarmup()
    }

    func clearCache(keepingOpenChats: Bool = false) {
        stopWarmup()
        videoCache.clear()
        PawlyGramClipCovers.clear(keepingOpenChats: keepingOpenChats)
        if !keepingOpenChats { cancelPreviews() }
        // Preserve the active list, its pagination cursor and the current position.
        // These are links and metadata, not media buffers.
    }

    private func accepts(_ message: EngineMessage, filter: PawlyGramClipsSettings) -> Bool {
        guard message.id.peerId != context.account.peerId, message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              let peer = message.enginePeers[message.id.peerId] ?? message.author, peer.id == message.id.peerId, !peer.isDeleted else { return false }
        let chat = String(peer.id.toInt64())
        if filter.excludedChats[chat] != nil { return false }
        if let author = message.author, filter.excludedChats[String(author.id.toInt64())] != nil { return false }
        if filter.selectedChats[chat] != nil { return true }
        if filter.selectedOnly { return false }
        switch peer {
        case let .user(user): return user.botInfo == nil ? filter.privateClips : filter.botClips
        case .legacyGroup: return filter.groupClips
        case let .channel(channel):
            if case .broadcast = channel.info { return filter.channelClips }
            return filter.groupClips
        case .community, .secretChat: return false
        }
    }
    private var pageBudget = 4
    private var hd = true
    private var rejected = [String: Set<URL>]()
    private var audioSelections = [String: URL]()

    func useAudioStream(_ clip: PawlyGramClip, url: URL) {
        guard permitted, clip.audioAlternatives.contains(url), rejected[clip.id]?.contains(url) != true,
              items.contains(where: { $0.id == clip.id && $0.media == clip.media }) else { return }
        if audioSelections.count >= 40 { audioSelections.removeAll() }
        audioSelections[clip.id] = url
        pump()
    }

    private func playbackQuality(_ item: PawlyGramClip) -> PawlyGramClip {
        let denied = rejected[item.id] ?? []
        var clip = item.quality(hd, excluding: denied)
        if let source = audioSelections[clip.id], !denied.contains(source), clip.audioAlternatives.contains(source) {
            clip.media = source
        }
        return clip
    }
    private var refreshed = Set<String>()
    private(set) var friends = false
    private var libraryKey: String { PawlyGramClipsSettings.storage(context) }
    var hasOlder: Bool { !anchored && (friends || likedOnly) && pageBudget == 0 && !(friends ? friendEnd : exhausted) }
    func morePages() { pageBudget = 4; pump() }

    static func friendKey(_ id: EngineMessage.Id) -> String {
        String(id.peerId.toInt64()) + "." + String(id.id)
    }

    var sharedPeers: Set<EnginePeer.Id> {
        Set(friendMessages.values.map { $0.id.peerId }.filter { $0.namespace == Namespaces.Peer.CloudUser })
    }

    func sender(_ clip: PawlyGramClip) -> EngineMessage? {
        clip.friendKey.flatMap { friendMessages[$0] }
    }

    func anchorIndex(previous: String?) -> Int? {
        guard let chatAnchor else { return nil }
        let key = previous ?? Self.friendKey(chatAnchor.id)
        return items.firstIndex { $0.friendKey == key }
    }

    func markSeen(_ key: String) {
        guard !reviewing else { return }
        let path = libraryKey + ".seen"
        var ids = UserDefaults.standard.stringArray(forKey: path) ?? []
        guard !ids.contains(key) else { return }
        ids.insert(key, at: 0)
        UserDefaults.standard.set(Array(ids.prefix(5000)), forKey: path)
    }

    enum ChatEdge {
        case loading, retry, more, unavailable, end
    }

    func chatEdge(_ step: Int) -> ChatEdge {
        let side = step < 0 ? earlier : later
        if reading || side.reading || side.waitingForMedia { return .loading }
        if side.failed { return .retry }
        if side.cursor != nil { return .more }
        return side.missingTail ? .unavailable : .end
    }

    func seekChat(_ step: Int, at index: Int) {
        let side = step < 0 ? earlier : later
        side.budget = 4
        side.failed = false
        open(at: index)
    }

    private func readChat(_ anchor: EngineMessage, direction: Int) {
        guard !reading else { return }
        let side = direction < 0 ? earlier : later
        let cursor: EngineMessage.Id
        let request: MetaDisposable
        if direction == 0 {
            cursor = anchor.id
            request = page
            reading = true
        } else {
            guard let next = side.cursor, !side.reading, !side.failed, side.budget > 0 else { return }
            cursor = next
            side.budget -= 1
            side.reading = true
            request = side.request
        }
        let token = generation
        request.set((context.engine.messages.neighboringClips(cursor, direction: direction)
        |> timeout(8.0, queue: .mainQueue(), alternate: .single(nil))
        |> take(1) |> deliverOnMainQueue).start(next: { [weak self] messages in
            guard let self, self.generation == token else { return }
            if direction == 0 {
                self.reading = false
                self.didSearchChat = true
            }
            let rows = (messages ?? []).filter { $0.id.peerId == anchor.id.peerId }
            let reviewing = self.reviewing
            func receive(_ side: ClipChatSide, older: Bool) {
                side.reading = false
                side.failed = messages == nil
                guard !side.failed else {
                    side.cursor = cursor
                    return
                }
                let batch = rows.filter { older ? $0.id.id < cursor.id : $0.id.id > cursor.id }
                    .sorted { older ? $0.id.id > $1.id.id : $0.id.id < $1.id.id }
                side.cursor = batch.last?.id
                for message in batch {
                    guard let url = PawlyGramClip.firstPost(in: message.text),
                          reviewing == (PGReviewCard(message) != nil) else { continue }
                    let key = Self.friendKey(message.id)
                    if self.friendMessages[key] != nil { continue }
                    self.friendMessages[key] = message
                    side.window.append(key, url)
                }
            }
            if direction <= 0 { receive(self.earlier, older: true) }
            if direction >= 0 { receive(self.later, older: false) }
            if messages == nil { self.recommendations.monitor.log.add("Клипы чата · ошибка поиска, можно повторить") }
            self.pump()
        }))
    }

    // Only the explicit Friends tab action leaves this chat. A swipe at an
    // unfinished edge waits for that side without replacing the selected row.
    private func pumpChat(_ anchor: EngineMessage, link: URL) {
        if skipped.contains(link) {
            items.removeAll()
            loading = false
            failed = true
            changed?()
            return
        }
        if !didSearchChat { readChat(anchor, direction: 0) }
        if resolved[link] == nil && tasks[link] == nil { resolve(link) }
        func plan(_ side: ClipChatSide, count: Int, direction: Int) -> PGChatWindow.Plan {
            let result = side.window.plan(limit: count, skipped: skipped) { resolved[$0] != nil }
            side.waitingForMedia = !result.requests.isEmpty
            side.missingTail = result.skippedTail
            if didSearchChat && result.needsPage { readChat(anchor, direction: direction) }
            return result
        }
        let before = plan(earlier, count: beforeLimit, direction: -1)
        let after = plan(later, count: max(1, limit - 1), direction: 1)
        // The tapped URL has first priority. Reserve a chance for the closest
        // neighbour on each side before spending any slots on distant shares.
        for depth in 0..<2 {
            for urls in [before.requests, after.requests] where urls.indices.contains(depth) {
                let url = urls[depth]
                if tasks[url] == nil && tasks.count < 3 { resolve(url) }
            }
        }
        func makeClip(_ row: PGChatWindow.Row) -> PawlyGramClip? {
            guard var clip = resolved[row.url]?.1 else { return nil }
            clip = playbackQuality(clip)
            clip.source = row.url
            clip.friendKey = row.key
            clip.channelId = cachedPost(clip, link: row.url)
            return clip
        }
        if let center = makeClip((Self.friendKey(anchor.id), link)) {
            var result = before.visible.reversed().compactMap(makeClip)
            beforeCount = result.count
            result.append(center)
            result.append(contentsOf: after.visible.compactMap(makeClip))
            items = result
            failed = false
        }
        loading = reading || earlier.reading || later.reading || !tasks.isEmpty
        changed?()
    }

    private func readFriends() {
        guard !anchored else { return }
        guard submissions.isEmpty, !reading, !friendEnd, pageBudget > 0, let filter = friendFilter else { return }
        guard hasFriendSources else { friendEnd = true; return }
        reading = true
        pageBudget -= 1
        let token = generation
        let narrow = !filter.groupClips && !filter.channelClips && filter.selectedChats.isEmpty
        let location = SearchMessagesLocation.general(scope: narrow ? .privateChats : .everywhere, groupId: nil, tags: nil, minDate: friendSince, maxDate: nil, folderId: nil, communityId: nil)
        page.set((context.engine.messages.searchMessages(location: location, query: "tiktok", state: friendState, limit: 50)
        |> deliverOnMainQueue).start(next: { [weak self] result in
            let (batch, cursor) = result
            guard let self, token == self.generation else { return }
            self.reading = false
            self.friendEnd = batch.completed || batch.messages.isEmpty || self.friendState == cursor
            self.friendState = cursor
            let previousCount = self.friendRows.count
            for raw in batch.messages {
                let message = EngineMessage(raw)
                guard message.id.peerId != self.chatAnchor?.id.peerId, PGReviewCard(message) == nil,
                      !message.text.hasPrefix("Заявки PawlyGram · №"),
                      message.timestamp >= (self.friendSince ?? 0), self.accepts(message, filter: filter),
                      let link = PawlyGramClip.firstPost(in: message.text) else { continue }
                let key = Self.friendKey(message.id)
                if self.friendSeen.contains(key) { self.hasWatchedMatches = true; continue }
                guard self.friendMessages[key] == nil else { continue }
                self.friendMessages[key] = message
                self.friendRows.append((key, link))
            }
            self.recommendations.monitor.log.add("Друзья · найдено \(self.friendRows.count - previousCount) · конец \(self.friendEnd)")
            self.pump()
        }))
    }

    func resumeAfterNetwork(at index: Int) {
        failures = 0
        failed = false
        exhausted = false
        friendEnd = !submissions.isEmpty
        if anchored {
            earlier.failed = false
            later.failed = false
            if items.isEmpty, let standalone { skipped.remove(standalone) }
        } else if index + 1 >= items.count { skipped.removeAll() }
        if ranked { recommendations.retryCatalog() }
        open(at: index)
    }

    func preferHighQuality(_ value: Bool) {
        guard value != hd else { return }
        hd = value
        // Keep working streams, parsed metadata and page cursors. A switch
        // cannot repair a dead CDN, so do not forget failed URLs.
        refreshed.removeAll()
        failures = 0
        if items.isEmpty && !anchored {
            skipped = Set(skipped.filter { (missingUntil[$0] ?? .distantPast) > Date() })
        }
        recommendations.monitor.log.add(value ? "Качество · HD" : "Качество · обычное")
    }

    @discardableResult
    func retry(_ clip: PawlyGramClip, automatic: Bool = false) -> Bool {
        guard permitted else { return false }
        let url = clip.source ?? clip.link
        if tasks[url] != nil { return true }
        if automatic {
            var bad = rejected[clip.id] ?? []
            guard bad.insert(clip.media).inserted else { return false }
            rejected[clip.id] = bad
            if !refreshed.contains(clip.id), bad.count < 4, !bad.contains(clip.quality(hd, excluding: bad).media) {
                recommendations.monitor.log.add("Видео · смена источника")
                pump()
                return true
            }
            guard refreshed.insert(clip.id).inserted else {
                recommendations.monitor.log.add("Видео · источники исчерпаны")
                return false
            }
        } else {
            rejected[clip.id] = nil
            refreshed.remove(clip.id)
        }
        failures = 0
        skipped.remove(url)
        recommendations.monitor.log.add("Видео · обновление адреса")
        resolve(url)
        return true
    }
    private var limit = 7
    private var generation = 0
    private(set) var items: [PawlyGramClip] = []
    private(set) var likedOnly = false
    private(set) var loading = false
    private(set) var failed = false
    var changed: (() -> Void)?
    var reactionFailed: ((_ channel: Bool, _ status: ClipReactionStatus) -> Void)?

    private func reactionResult(_ status: ClipReactionStatus, channel: Bool) {
        let destination = channel ? "канал" : "чат"
        recommendations.monitor.log.add("Реакция · \(destination) · \(status.rawValue)")
        if status != .applied { reactionFailed?(channel, status) }
    }

    var postError: (() -> Void)?
    var recoveryFailed: ((URL) -> Void)?

    init(context: AccountContext) {
        self.context = context
        hearts = ClipHeartWriter(context: context)
        recommendations = PGRecommendations(context: context)
        let key = "PawlyGram.Clips.local." + String(describing: context.account.id)
        localKey = key
        let likes = UserDefaults.standard.stringArray(forKey: key) ?? []
        localLikes = likes
        recommendations.savedLikes = Set(likes.compactMap { UInt64($0) })
        if let data = UserDefaults.standard.data(forKey: key + ".shares") {
            savedShares = (try? JSONDecoder().decode([String: SavedShare].self, from: data)) ?? [:]
        }
        aliases = UserDefaults.standard.dictionary(forKey: key + ".aliases") as? [String: String] ?? [:]
        recommendations.monitor.changed = { [weak self] in self?.controlChanged() }
        if hasAccess { setExpiry() }
        configureChatCovers(PawlyGramClipsSettings(context: context).chatCovers)
    }

    func configureChatCovers(_ enabled: Bool) {
        let account = context.account.peerId.toInt64()
        if enabled && hasAccess {
            PawlyGramClipCovers.requests[account] = { [weak self] key, completion in
                guard let self else { completion(nil); return {} }
                return self.requestPreview(key, completion: completion)
            }
        } else {
            PawlyGramClipCovers.requests[account] = nil
            cancelPreviews()
        }
        NotificationCenter.default.post(name: PawlyGramClipCovers.preferencesChanged, object: account)
    }

    private func cancelPreviews() {
        let pending = previews
        previews.removeAll()
        for preview in pending.values {
            preview.cancel()
            for callback in preview.waiters.values { callback(nil) }
        }
    }

    private func requestPreview(_ key: String, completion: @escaping (UIImage?) -> Void) -> () -> Void {
        guard let url = PawlyGramClip.postURL(key) else { completion(nil); return {} }
        if let image = PawlyGramClipCovers.image(for: url.absoluteString) {
            completion(image)
            return {}
        }
        let preview = previews[url] ?? PGClipPreview(url: url, session: previewSession) { [weak self] operation, image, message in
            self?.finishPreview(operation, image: image, message: message)
        }
        let id = UUID()
        preview.waiters[id] = completion
        previews[url] = preview
        if !preview.running {
            if permitted {
                startPreview(preview)
            } else {
                checkControl()
                if !recommendations.monitor.checking && !permitted {
                    finishPreview(preview, image: nil, message: "каталог недоступен")
                }
            }
        }
        return { [weak self, weak preview] in
            guard let self, let preview, self.previews[url] === preview else { return }
            preview.waiters[id] = nil
            if preview.waiters.isEmpty {
                self.previews[url] = nil
                preview.cancel()
            }
        }
    }

    private func startPreview(_ preview: PGClipPreview) {
        let cached = resolved[preview.url].flatMap { Date().timeIntervalSince($0.0) < 900 ? $0.1 : nil }
        if let cached, let image = PawlyGramClipCovers.image(for: cached.link.absoluteString) {
            finishPreview(preview, image: image, message: "кэш плеера")
            return
        }
        recommendations.monitor.log.add("Обложка чата · запрос TikTok · активных \(previews.count)")
        preview.start(cached: cached?.cover)
    }

    private func finishPreview(_ preview: PGClipPreview, image: UIImage?, message: String) {
        guard previews[preview.url] === preview else { return }
        previews[preview.url] = nil
        recommendations.monitor.log.add("Обложка чата · " + message)
        // The chat retains the compressed thumbnail. Automatic previews must
        // not populate watch history, aliases, post selection or feed failures.
        for callback in preview.waiters.values { callback(image) }
    }

    deinit {
        accessProbe.dispose()
        accessExpiry?.cancel()
        page.dispose()
        latest.dispose()
        lookup?.dispose()
        for request in reactionLookups.values { request.dispose() }
        previewSession.invalidateAndCancel()
        details.invalidateAndCancel()
    }

    // Retain the channel's original short code when sharing so a second
    // device can find the same post without our local redirect history.
    func shareURL(_ clip: PawlyGramClip) -> URL {
        clip.channelId.flatMap { posts[$0]?.url } ?? clip.link
    }

    func messageId(_ clip: PawlyGramClip) -> EngineMessage.Id? { clip.channelId.flatMap { posts[$0]?.id } }
    func liked(_ clip: PawlyGramClip, source: EngineMessage?, reactToShares: Bool) -> Bool {
        if !reactToShares && (source != nil || clip.friendKey != nil) {
            return localLikes.contains(clip.id)
        }
        if let source {
            if let selected = shareSelections[source.id] { return selected }
            // Older versions saved the local bookmark even if the RPC never ran.
            // A bookmark must not turn a retry on that chat message into an unlike.
            if source.id.namespace == Namespaces.Message.Cloud && source.id.id > 0 {
                return ClipHeart(source).liked
            }
            return localLikes.contains(clip.id)
        }
        if likedOnly && displayedSources[clip.id] != nil { return localLikes.contains(clip.id) }
        return clip.channelId.flatMap { posts[$0]?.liked } ?? localLikes.contains(clip.id)
    }
    func comments(_ clip: PawlyGramClip) -> Int? { clip.channelId.flatMap { posts[$0]?.replies } }

    func updateComments(id: EngineMessage.Id, count: Int) {
        guard posts[id.id]?.id == id else { return }
        posts[id.id]?.replies = max(0, count)
        changed?()
    }

    func configure(shuffle: Bool, personalize: Bool, preload: Bool, index: Int) {
        self.personalize = personalize
        warmingStartup = false
        self.shuffle = shuffle
        lookAhead = preload ? 7 : 2
        let target = max(0, index - beforeCount) + lookAhead
        limit = isSelection ? max(limit, target) : target
    }

    func reset(liked: Bool, link: URL? = nil, origin: EngineMessage? = nil, reload: Bool = false, friends: Bool = false, scope: PGRanker.Scope? = nil, submissions: [PGReviewCard] = []) {
        guard hasAccess else { return }
        warmingStartup = false
        self.friends = friends
        self.submissions = submissions
        recommendations.reset(scope: scope)
        selectionHasOverflow = false
        if !liked && !friends { recommendations.reloadNeeded = false }
        friendRows.removeAll()
        friendMessages.removeAll()
        chatAnchor = friends ? origin : nil
        didSearchChat = false
        earlier = ClipChatSide()
        later = ClipChatSide()
        beforeLimit = 1
        beforeCount = 0
        if let chatAnchor { friendMessages[Self.friendKey(chatAnchor.id)] = chatAnchor }
        friendState = nil
        friendEnd = !submissions.isEmpty
        for card in submissions {
            // Key by clip rather than the shared envelope. No chat reactions or history.
            friendRows.append(("submission." + String(card.number), card.link))
        }
        pageBudget = 4
        let filter = PawlyGramClipsSettings(context: context)
        friendFilter = friends ? filter : nil
        friendSince = filter.friendDays > 0 ? Int32(clamping: Int(Date().timeIntervalSince1970) - filter.friendDays * 86400) : nil
        hasWatchedMatches = false
        friendSeen = !friends || filter.includeSeen ? [] : Set(UserDefaults.standard.stringArray(forKey: libraryKey + ".seen") ?? [])
        generation += 1
        shownThrough = 0
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        page.set(nil)
        reading = false
        likedOnly = liked
        displayedLikes.removeAll()
        displayedSources.removeAll()
        displayedShares.removeAll()
        if liked {
            for id in localLikes {
                let item = savedShares[id] ?? SavedShare(link: "https://www.tiktok.com/@_/video/\(id)", peer: nil, message: nil)
                guard let url = PawlyGramClip.postURL(item.link), url.lastPathComponent == id else { continue }
                displayedSources[id] = item
                displayedShares.append((id, url))
            }
        }
        recommendations.monitor.log.add("Лента · \(liked ? "нравится" : friends ? "друзья" : "для вас") · HD \(hd) · подгрузка \(lookAhead) · локальных \(displayedShares.count)")
        cancelLookup()
        standalone = link
        skipped.removeAll()
        slow.removeAll()
        failures = 0
        items.removeAll()
        limit = isSelection ? PGRanker.Scope.gridPageSize : lookAhead
        failed = false
        if reload {
            let rejectedIDs = Set(rejected.keys)
            if !rejectedIDs.isEmpty {
                resolved = resolved.filter { !rejectedIDs.contains($0.value.1.id) }
            }
            rejected.removeAll()
            refreshed.removeAll()
            waitingForControl = !recommendations.monitor.allowed
            checkControl(force: true)
        }
        if reload && !friends {
            state = nil
            exhausted = false
            order = PawlyGramClipOrder()
        }
        let now = Date()
        resolved = resolved.filter { now.timeIntervalSince($0.value.0) < 900 }
        missingUntil = missingUntil.filter { $0.value > now }
        if scope == nil && ranked && link == nil {
            // A refresh immediately after a failed batch should try the
            // next posts, without suppressing a direct link or a chat share.
            skipped.formUnion(missingUntil.keys.filter { resolved[$0] == nil })
        }
        open()
    }

    var selectionUnavailable: Int {
        if !submissions.isEmpty { return skipped.count }
        return scope == nil ? 0 : skipped.count + recommendations.missingPosts
    }

    // Request more grid cells without advancing the watch cursor. A manual
    // continuation after a failed batch keeps all verified playable clips.
    func extendSelection() {
        guard isSelection, permitted, !loading else { return }
        failures = 0
        failed = false
        if submissions.isEmpty { recommendations.retryCatalog() }
        limit = max(limit, items.count + PGRanker.Scope.gridPageSize)
        pump()
    }

    func open(at index: Int = 0) {
        shownThrough = max(shownThrough, index + 1)
        if failures >= failureLimit { failures = 0 }
        if hasOlder && index + 1 >= items.count && !items.isEmpty { pageBudget = 4 }
        if anchored && index <= 2 { beforeLimit = max(beforeLimit, beforeCount + 3) }
        limit = max(limit, max(0, index - beforeCount) + lookAhead)
        pump()
    }

    private func readPage() {
        if ranked && !reading { recommendations.useLatestForNextPage() }
        if scope != nil && recommendations.fallback { failed = true; return }
        let useIndex = ranked && !recommendations.fallback
        guard !reading, useIndex ? !recommendations.exhausted : !exhausted else { return }
        reading = true
        let token = generation
        guard let peerId else {
            page.set((context.engine.peers.resolvePeerByName(name: "pawlygramvideos", referrer: nil)
            |> deliverOnMainQueue).start(next: { [weak self] value in
                guard let self, self.generation == token, case let .result(peer) = value else { return }
                self.reading = false
                if let resolved = peer?.id, resolved.namespace == Namespaces.Peer.CloudChannel,
                   resolved.id._internalGetInt64Value() == PGChannels.source {
                    self.peerId = resolved
                } else {
                    self.recommendations.monitor.log.add("Не удалось подтвердить канал публикаций")
                    self.exhausted = true
                    self.failed = true
                    self.failures = self.failureLimit
                }
                self.pump()
            }))
            return
        }
        if useIndex {
            recommendations.next(peer: peerId) { [weak self] rows in
                guard let self, self.generation == token else { return }
                self.reading = false
                if self.recommendations.catalogFailed { self.failed = true }
                for item in rows where !self.hearts.busy(item.message.id) {
                    self.storePost(ClipPost(message: item.message, url: item.link))
                }
                self.pump()
            }
            return
        }
        if likedOnly { pageBudget -= 1 }
        let location = SearchMessagesLocation.peer(peerId: peerId, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
        page.set((context.engine.messages.searchMessages(location: location, query: "", state: state, limit: 32)
        |> deliverOnMainQueue).start(next: { [weak self] result in
            guard let self, self.generation == token else { return }
            self.reading = false
            let (batch, cursor) = result
            let stalled = self.state.map { $0 == cursor } ?? false
            self.state = cursor
            self.exhausted = batch.completed || stalled || batch.messages.isEmpty || batch.messages.count >= Int(batch.totalCount)
            let existing = Set(self.order.recent)
            var fresh: [Int32] = []
            for message in batch.messages.sorted(by: { $0.id.id > $1.id.id }) where message.id.peerId == peerId && !existing.contains(message.id.id) {
                guard let url = PawlyGramClip.firstPost(in: message.text) else { continue }
                if !self.hearts.busy(message.id) {
                    self.storePost(ClipPost(message: EngineMessage(message), url: url))
                }
                fresh.append(message.id.id)
            }
            self.order.append(fresh)
            self.pump()
        }))
    }

    private func matches(_ post: ClipPost, clip: PawlyGramClip, link: URL) -> Bool {
        let knownId = resolved[post.url]?.1.id ?? post.linkedId ?? aliases[post.url.absoluteString]
        return clip.matches(channelLink: post.url, sharedLink: link, knownId: knownId)
    }

    private func storePost(_ post: ClipPost, verifiedId: String? = nil) {
        posts[post.id.id] = post
        if let key = verifiedId ?? post.linkedId ?? aliases[post.url.absoluteString] {
            postByClip[key] = post.id.id
        }
    }

    private func cachedPost(_ clip: PawlyGramClip, link: URL) -> Int32? {
        guard let mid = postByClip[clip.id], let post = posts[mid],
              matches(post, clip: clip, link: link) else { return nil }
        return mid
    }

    private func cancelLookup() {
        lookup?.dispose()
        lookup = nil
        lookupClip = nil
        lookupMid = nil
        lookupAnswer = nil
    }

    func noDiscussion(_ clip: PawlyGramClip) -> Bool {
        guard clip.channelId == nil, emptySearch.contains(clip.id), let id = UInt64(clip.id) else { return false }
        return recommendations.confirmedAbsent(id)
    }

    func canLocate(_ clip: PawlyGramClip) -> Bool {
        permitted && !reviewing && !noDiscussion(clip) && (clip.friendKey != nil || (likedOnly && displayedSources[clip.id] != nil) || (standalone != nil && clip.source == standalone))
    }

    // Only the visible shared clip needs a lookup. The private chat message
    // stays local. A comment thread must always belong to the verified channel.
    func locateVisiblePost(_ clip: PawlyGramClip, answer: ((Bool) -> Void)? = nil) {
        guard canLocate(clip), clip.channelId == nil else { cancelLookup(); return }
        if lookupClip?.id != clip.id { cancelLookup() }
        if let answer { lookupAnswer = answer }
        if friends || likedOnly || !ranked {
            recommendations.prepareSharedCatalog { [weak self] in
                guard let self, let focused = self.lookupClip, let id = UInt64(focused.id) else { return }
                if let mid = self.recommendations.row(id)?.mid, mid != self.lookupMid {
                    self.locateVisiblePost(focused)
                } else if self.lookup == nil {
                    let callback = self.lookupAnswer
                    self.lookupAnswer = nil
                    callback?(false)
                    if self.noDiscussion(focused) { self.changed?() }
                }
            }
        }
        let mid = UInt64(clip.id).flatMap { recommendations.row($0)?.mid }
        if lookupClip?.id == clip.id, lookupMid == mid, lookup != nil || answer == nil { return }
        lookup?.dispose()
        let request = DisposableSet()
        lookup = request
        lookupClip = clip
        lookupMid = mid
        findPost(clip, mid: mid, request: request) { [weak self, weak request] post, complete in
            guard let self, let request, self.lookup === request else { return }
            self.lookup = nil
            request.dispose()
            if post != nil { self.emptySearch.remove(clip.id) }
            else if complete { self.emptySearch.insert(clip.id) }
            // A cold catalog can still locate a post when text search was
            // faster but empty. Preserve an early tap until it finishes.
            if post == nil && self.recommendations.preparingSharedCatalog { return }
            let callback = self.lookupAnswer
            self.lookupAnswer = nil
            if let post {
                if !self.hearts.busy(post.id) { self.storePost(post, verifiedId: clip.id) }
                self.pump()
            } else if self.noDiscussion(clip) {
                self.changed?()
            }
            callback?(post != nil)
        }
    }

    // The visible comments lookup can be cancelled by swiping. A requested
    // reaction has its own lifetime, but must pass the same identity checks.
    private func findPost(_ clip: PawlyGramClip, mid: Int32?, request: DisposableSet, finish: @escaping (ClipPost?, Bool) -> Void) {
        let link = clip.source ?? clip.link
        let deadline = DispatchWorkItem { [weak self] in
            self?.recommendations.monitor.log.add("Обсуждение · тайм-аут поиска поста")
            finish(nil, false)
        }
        request.add(ActionDisposable { deadline.cancel() })
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: deadline)

        func verified(_ message: EngineMessage, peer: EnginePeer.Id) -> ClipPost? {
            guard message.id.peerId == peer, message.id.namespace == Namespaces.Message.Cloud,
                  let url = PawlyGramClip.firstPost(in: message.text) else { return nil }
            let post = ClipPost(message: message, url: url)
            return self.matches(post, clip: clip, link: link) ? post : nil
        }
        func search(_ peer: EnginePeer.Id) {
            let location = SearchMessagesLocation.peer(peerId: peer, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
            var terms = [clip.id]
            if !PawlyGramClip.isPostPath(link.path) { terms.append(link.lastPathComponent) }
            for (raw, knownId) in self.aliases where knownId == clip.id && terms.count < 3 {
                guard let url = PawlyGramClip.postURL(raw), !terms.contains(url.lastPathComponent) else { continue }
                terms.append(url.lastPathComponent)
            }
            let queries = terms.map {
                self.context.engine.messages.searchMessages(location: location, query: $0, state: nil, limit: 16)
            }
            request.add((combineLatest(queries) |> take(1) |> deliverOnMainQueue).start(next: { batches in
                for (batch, _) in batches {
                    for message in batch.messages {
                        if let post = verified(EngineMessage(message), peer: peer) { finish(post, true); return }
                    }
                }
                finish(nil, batches.allSatisfy { $0.0.completed })
            }))
        }
        func read(_ peer: EnginePeer.Id) {
            guard let mid else { search(peer); return }
            let id = EngineMessage.Id(peerId: peer, namespace: Namespaces.Message.Cloud, id: mid)
            request.add(PGPublicMessages.read([id], context: self.context, log: self.recommendations.monitor.log) { messages in
                if let message = messages?.first(where: { $0.id == id }), let post = verified(message, peer: peer) {
                    finish(post, true)
                } else {
                    search(peer)
                }
            })
        }
        if let peerId {
            read(peerId)
        } else {
            request.add((context.engine.peers.resolvePeerByName(name: "pawlygramvideos", referrer: nil)
            |> deliverOnMainQueue).start(next: { [weak self] value in
                guard let self, case let .result(peer) = value else { return }
                guard let id = peer?.id, id.namespace == Namespaces.Peer.CloudChannel,
                      id.id._internalGetInt64Value() == PGChannels.source else { finish(nil, false); return }
                self.peerId = id
                read(id)
            }))
        }
    }

    // Only ranked suggestions can pass a slow URL. Never reorder cards the
    // user already sees or change the chronology of a chat or likes.
    private var orderedIds: [Int32] {
        if scope != nil { return recommendations.order }
        let usual = order.ids(shuffle: shuffle, likedOnly: likedOnly)
        guard ranked else { return usual }
        if !recommendations.fallback {
            guard standalone == nil else { return recommendations.order }
            return PawlyGramClipOrder.pinned(recommendations.order, displayed: items.compactMap { $0.channelId })
        }
        let prefix = Set(recommendations.order)
        return recommendations.order + usual.filter { key in
            guard !prefix.contains(key) else { return false }
            if let raw = posts[key]?.linkedId, let id = UInt64(raw), recommendations.hidden(id) { return false }
            return true
        }
    }

    private func pump() {
        guard hasAccess else { return }
        wantsFeed = true
        if !permitted {
            checkControl()
            waitingForControl = recommendations.monitor.checking
            loading = waitingForControl && disabledReason == nil
            failed = !loading && disabledReason == nil
            changed?()
            return
        }
        if let anchor = chatAnchor, let link = standalone {
            pumpChat(anchor, link: link)
            return
        }
        var queue: [(Int32?, URL, String?)] = []
        var match: Int32?
        if let standalone {
            if let clip = resolved[standalone]?.1 { match = cachedPost(clip, link: standalone) }
            queue.append((match, standalone, nil))
        }
        let mixing = (shuffle || ranked) && !likedOnly
        var seenIds = Set<String>()
        var seenLinks = Set<URL>()
        if mixing, let standalone {
            seenLinks.insert(standalone)
            if let clip = resolved[standalone]?.1 { seenIds.insert(clip.id) }
        }
        if friends {
            for (key, url) in friendRows where !skipped.contains(url) {
                queue.append((nil, url, key))
                if queue.count >= limit { break }
            }
        }
        if likedOnly {
            for (id, url) in displayedShares where !skipped.contains(url) {
                guard seenIds.insert(id).inserted else { continue }
                let post = resolved[url].flatMap { cachedPost($0.1, link: url) }
                queue.append((post, url, nil))
                if queue.count >= limit { break }
            }
        }
        // Never drop an already displayed card under a tap, even if its
        // reaction or watch state changes while the next page is arriving.
        let onScreen = Set(items.prefix(shownThrough).compactMap { $0.channelId })
        let removed = recommendations.monitor.directory?.parsed?.withdrawn
        for id in orderedIds {
            if friends || queue.count >= limit + 1 { break }
            guard !withdrawn.contains(id), let post = posts[id] else { continue }
            if !likedOnly, removed?.contains(id) == true { continue }
            if scope == nil && !likedOnly && !onScreen.contains(id) && (ranked || shuffle) {
                if post.liked { continue }
                if let key = post.linkedId ?? resolved[post.url]?.1.id ?? aliases[post.url.absoluteString],
                   let tid = UInt64(key) {
                    let event = recommendations.history.events[tid]
                    if recommendations.savedLikes.contains(tid) || event?.liked == true || event?.excludedAsSeen == true ||
                       recommendations.hidden(tid) { continue }
                }
            }
            if likedOnly {
                if post.liked { displayedLikes.insert(id) }
                guard displayedLikes.contains(id) else { continue }
                if let key = post.linkedId ?? resolved[post.url]?.1.id ?? aliases[post.url.absoluteString],
                   !seenIds.insert(key).inserted { continue }
            }
            if let scope, let clip = resolved[post.url]?.1 {
                guard let tid = UInt64(clip.id), recommendations.row(tid)?.mid == id else {
                    skipped.insert(post.url)
                    continue
                }
                if case let .sound(key) = scope.match, let actual = clip.musicId, UInt64(actual) != key {
                    skipped.insert(post.url)
                    continue
                }
            }
            if !skipped.contains(post.url) {
                if match == id || standalone == post.url { continue }
                if mixing {
                    guard seenLinks.insert(post.url).inserted else { continue }
                    if let clipId = resolved[post.url]?.1.id, !seenIds.insert(clipId).inserted { continue }
                }
                queue.append((id, post.url, nil))
            }
            if queue.count >= limit + 1 { break }
        }
        selectionHasOverflow = scope != nil && queue.count > limit
        if queue.count < limit && failures < failureLimit {
            if friends { readFriends() }
            else if !likedOnly || pageBudget > 0 { readPage() }
        }
        var result: [PawlyGramClip] = []
        let canPassSlow = scope == nil && ranked && !recommendations.fallback && standalone == nil
        var blocked = false
        for (id, url, friend) in queue.prefix(limit) {
            if var clip = resolved[url]?.1 {
                if !blocked {
                    clip = playbackQuality(clip)
                    clip.friendKey = friend
                    clip.channelId = id
                    if friend != nil && id == nil {
                        clip.channelId = cachedPost(clip, link: url)
                    }
                    clip.source = url
                    if standalone != nil, id != nil, result.first?.id == clip.id {
                        if result[0].channelId == nil { result[0].channelId = id }
                    } else {
                        result.append(clip)
                    }
                }
            } else {
                if failures >= failureLimit && tasks[url] == nil { break }
                if !canPassSlow || !slow.contains(url) { blocked = true }
                if tasks[url] == nil && tasks.count < (canPassSlow && lookAhead > 2 ? 3 : 2) {
                    resolve(url)
                    if canPassSlow {
                        let token = generation
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in
                            guard let self, self.generation == token, self.tasks[url] != nil else { return }
                            if self.slow.insert(url).inserted { self.pump() }
                        }
                    }
                }
            }
        }
        loading = reading || blocked || !tasks.isEmpty
        if canPassSlow {
            // The index sometimes has no sound ID, or a slow URL is passed.
            // Recheck resolved sounds, keeping every already exposed page fixed.
            PawlyGramClipOrder.spaceSounds(&result, fixed: shownThrough)
        }
        items = result
        if warmingStartup {
            for clip in result.prefix(2) where clip.photos.isEmpty {
                videoCache.warm(clip.media, session: details)
            }
        }
        changed?()
    }

    private func resolve(_ url: URL) {
        if PawlyGramClip.isPostPath(url.path) { fetch(url, canonical: url); return }
        let token = generation
        let task = details.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { [weak self] _, response, _ in
            DispatchQueue.main.async {
                guard let self, token == self.generation else { return }
                guard let raw = response?.url, let link = PawlyGramClip.postURL(raw.absoluteString),
                      PawlyGramClip.isPostPath(link.path) else { self.finish(url, nil); return }
                self.fetch(url, canonical: link)
            }
        }
        tasks[url] = task
        task.resume()
    }

    private func fetch(_ url: URL, canonical: URL, retry: Bool = false, firstCode: Int? = nil) {
        let path = canonical.path.replacingOccurrences(of: "/photo/", with: "/video/")
        let target = retry ? canonical.absoluteString : "https://www.tiktok.com" + path + "?lang=ru-RU&region=US"
        guard let endpoint = URL(string: target) else { finish(url, nil); return }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: retry ? 8 : 7)
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.5", forHTTPHeaderField: "Accept-Language")
        let token = generation
        let start = Date()
        let task = details.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let page = status == 200 ? data.map { PawlyGramClip.readPage($0, requestedID: canonical.lastPathComponent) } : nil
            let clip = page?.clips.first
            let code = (error as? URLError)?.code
            let transient = status == 200 || status == 408 || (500...599).contains(status) || code == .timedOut || code == .networkConnectionLost
            DispatchQueue.main.async {
                guard let self, token == self.generation else { return }
                let elapsed = Int(Date().timeIntervalSince(start) * 1000)
                let result = code.map { "ошибка сети \($0.rawValue)" } ?? (status == 0 ? "нет ответа" : "HTTP \(status)")
                if clip == nil {
                    let again = !retry && transient && self.permitted
                    let action = again ? "повтор по прямой ссылке" : "пропуск"
                    let reason = page.map { " · " + $0.issue } ?? ""
                    self.recommendations.monitor.log.add("Метаданные TikTok · \(result) · \(elapsed) мс · \(data?.count ?? 0) Б\(reason) · \(action)")
                    if again {
                        self.fetch(url, canonical: canonical, retry: true, firstCode: page?.providerCode)
                        return
                    }
                    if self.ranked, self.standalone == nil, self.resolved[url] == nil,
                       status == 200 || status == 404 || status == 410 {
                        if self.missingUntil.count >= 128, let oldest = self.missingUntil.min(by: { $0.value < $1.value }) {
                            self.missingUntil[oldest.key] = nil
                        }
                        let delay = PawlyGramClip.missingDelay(first: firstCode, second: page?.providerCode)
                        self.missingUntil[url] = Date().addingTimeInterval(delay)
                    }
                } else if retry {
                    self.recommendations.monitor.log.add("Метаданные TikTok · повтор успешен · \(elapsed) мс")
                } else if elapsed >= 1800 {
                    self.recommendations.monitor.log.add("Метаданные TikTok · \(result) · \(elapsed) мс · запросов \(self.tasks.count)")
                }
                self.finish(url, clip)
            }
        }
        tasks[url] = task
        task.resume()
    }

    private func finish(_ url: URL, _ clip: PawlyGramClip?) {
        if let clip, !PawlyGramClip.isPostPath(url.path), aliases[url.absoluteString] != clip.id {
            if aliases.count >= 1000, let old = aliases.keys.first { aliases[old] = nil }
            aliases[url.absoluteString] = clip.id
            UserDefaults.standard.set(aliases, forKey: localKey + ".aliases")
        }
        tasks[url] = nil
        slow.remove(url)
        if var clip {
            missingUntil[url] = nil
            if let prior = resolved[url]?.1, prior.id == clip.id {
                clip.playbackRevision = prior.playbackRevision &+ 1
            }
            failures = 0
            if !recommendations.catalogFailed { failed = false }
            resolved[url] = (Date(), clip)
            resolved[clip.link] = (Date(), clip)
        } else {
            if resolved[url] != nil {
                recoveryFailed?(url)
                pump()
                return
            }
            failures += (missingUntil[url] == nil && failureLimit > 5) ? 2 : 1
            failed = items.isEmpty || failures >= failureLimit
            skipped.insert(url)
            if standalone == url {
                if !anchored { standalone = nil }
                cancelLookup()
                postError?()
            }
        }
        pump()
    }

    func refreshPost(_ clip: PawlyGramClip) {
        guard permitted, let id = messageId(clip), !hearts.busy(id) else { return }
        latest.set((context.engine.messages.getVerifiedClipMessages([id])
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self, !self.hearts.busy(id), case let .result(messages) = value,
                  let message = messages.first, message.id == id, let url = PawlyGramClip.firstPost(in: message.text) else { return }
            let post = ClipPost(message: EngineMessage(message), url: url)
            guard self.matches(post, clip: clip, link: clip.source ?? clip.link) else { return }
            self.storePost(post, verifiedId: clip.id)
            self.pump()
        }))
    }

    func cancelShareLookups() {
        let pending = reactionLookups
        reactionLookups.removeAll()
        for request in pending.values { request.dispose() }
    }

    private func mirrorShareHeart(_ desired: Bool, clip: PawlyGramClip, forwarded: Int32?, except source: EngineMessage.Id?) {
        reactionLookups.removeValue(forKey: clip.id)?.dispose()
        func react(_ post: ClipPost) {
            guard post.id != source, post.id.peerId.namespace == Namespaces.Peer.CloudChannel,
                  post.id.peerId.id._internalGetInt64Value() == PGChannels.source,
                  matches(post, clip: clip, link: clip.source ?? clip.link) else { return }
            posts[post.id.id]?.liked = desired
            if desired, savedShares[clip.id]?.channelPost != post.id.id {
                savedShares[clip.id]?.channelPost = post.id.id
                saveLocalLikes()
            }
            hearts.set(desired, id: post.id, expectedPost: post.url) { [weak self] result, status in
                guard let self else { return }
                let actual = result?.liked ?? post.confirmed
                self.posts[post.id.id]?.liked = actual
                self.posts[post.id.id]?.confirmed = actual
                if status == .applied, let tid = UInt64(clip.id) {
                    self.recommendations.record(tid) { event in
                        event.liked = actual
                        if let music = clip.musicId.flatMap({ UInt64($0) }) { event.sound = music }
                    }
                }
                self.reactionResult(status, channel: true)
                self.changed?()
            }
        }
        if let mid = forwarded ?? clip.channelId ?? cachedPost(clip, link: clip.source ?? clip.link),
           let post = posts[mid], matches(post, clip: clip, link: clip.source ?? clip.link) {
            react(post)
            return
        }
        guard forwarded != nil || !noDiscussion(clip) else { return }
        let request = DisposableSet()
        reactionLookups[clip.id] = request
        let mid = forwarded ?? UInt64(clip.id).flatMap { recommendations.row($0)?.mid }
        findPost(clip, mid: mid, request: request) { [weak self, weak request] post, complete in
            guard let self, let request, self.reactionLookups[clip.id] === request else { return }
            self.reactionLookups[clip.id] = nil
            request.dispose()
            guard self.permitted, self.localLikes.contains(clip.id) == desired else { return }
            guard let post else {
                // A short URL may only become resolvable once the cold catalog arrives.
                if mid == nil, let tid = UInt64(clip.id), let found = self.recommendations.row(tid)?.mid {
                    self.mirrorShareHeart(desired, clip: clip, forwarded: found, except: source)
                    return
                }
                if !complete { self.recommendations.monitor.log.add("Лайк из чата · не удалось проверить пост канала") }
                return
            }
            self.storePost(post, verifiedId: clip.id)
            react(post)
            self.pump()
        }
    }

    private func saveLocalLikes() {
        UserDefaults.standard.set(localLikes, forKey: localKey)
        if let data = try? JSONEncoder().encode(savedShares) { UserDefaults.standard.set(data, forKey: localKey + ".shares") }
    }

    func toggle(_ clip: PawlyGramClip, source: EngineMessage?, reactToShares: Bool) {
        guard permitted, !reviewing else { return }
        let saved = likedOnly ? displayedSources[clip.id] : nil
        if source != nil || saved != nil || messageId(clip) == nil || (!reactToShares && clip.friendKey != nil) {
            let desired = !liked(clip, source: source, reactToShares: reactToShares)
            let localOnly = !reactToShares || saved?.localOnly == true
            let message = source?.id ?? saved?.source
            let target = message.flatMap { $0.namespace == Namespaces.Message.Cloud && $0.id > 0 ? $0 : nil }
            // Only trust the origin as a lookup hint. Read and verify the actual
            // channel post before mirroring a reaction on a forwarded message.
            var forwarded = saved?.channelPost
            if let original = source?.forwardInfo?.sourceMessageId,
               original.peerId.namespace == Namespaces.Peer.CloudChannel,
               original.peerId.id._internalGetInt64Value() == PGChannels.source,
               original.namespace == Namespaces.Message.Cloud, original.id > 0 {
                forwarded = original.id
            }
            localLikes.removeAll { $0 == clip.id }
            if desired {
                localLikes.insert(clip.id, at: 0)
                savedShares[clip.id] = SavedShare(link: clip.link.absoluteString, peer: target?.peerId.toInt64(), message: target?.id, channelPost: forwarded, localOnly: localOnly)
                if likedOnly { displayedSources[clip.id] = savedShares[clip.id] }
                while localLikes.count > 2000 { savedShares[localLikes.removeLast()] = nil }
            } else {
                savedShares[clip.id] = nil
            }
            recommendations.savedLikes = Set(localLikes.compactMap { UInt64($0) })
            saveLocalLikes()
            if localOnly {
                reactionLookups.removeValue(forKey: clip.id)?.dispose()
                changed?()
                return
            }
            if target != nil || clip.channelId != nil || forwarded != nil {
                mirrorShareHeart(desired, clip: clip, forwarded: forwarded, except: target)
            }
            if let target {
                let previous = shareSelections[target] ?? source.map { ClipHeart($0).liked } ?? !desired
                let originalLink = source.flatMap { PawlyGramClip.firstPost(in: $0.text) }
                shareSelections[target] = desired
                hearts.set(desired, id: target, peer: source?.enginePeers[target.peerId], expectedPost: originalLink) { [weak self] result, status in
                    guard let self else { return }
                    let channel = target.peerId.namespace == Namespaces.Peer.CloudChannel && target.peerId.id._internalGetInt64Value() == PGChannels.source
                    // Local bookmarks survive a denied reaction. For the message itself,
                    // restore the last selection so another tap can retry that leg.
                    let actual = result?.liked ?? previous
                    self.shareSelections[target] = actual
                    if channel, self.posts[target.id]?.id == target {
                        self.posts[target.id]?.liked = actual
                        self.posts[target.id]?.confirmed = actual
                    }
                    self.reactionResult(status, channel: channel)
                    self.changed?()
                }
            }
            changed?()
            return
        }
        guard let id = messageId(clip), let post = posts[id.id] else { return }
        let desired = !post.liked
        let learn = UInt64(clip.id)
        reactionLookups.removeValue(forKey: clip.id)?.dispose()
        posts[id.id]?.liked = desired
        hearts.set(desired, id: id, expectedPost: post.url) { [weak self] result, status in
            guard let self else { return }
            let actual = result?.liked ?? post.confirmed
            self.posts[id.id]?.liked = actual
            self.posts[id.id]?.confirmed = actual
            if let learn, status == .applied {
                self.recommendations.record(learn) { $0.liked = actual }
            }
            self.pump()
            self.reactionResult(status, channel: true)
        }
        pump()
    }
}
