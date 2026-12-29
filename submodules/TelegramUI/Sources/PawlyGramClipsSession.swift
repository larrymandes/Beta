import UIKit
import Display
import SettingsUI
import AccountContext
import TelegramCore
import SwiftSignalKit

struct ClipHeart {
    var count = 0
    var liked = false
    var others: [UpdateMessageReaction] = []

    init(_ message: EngineMessage) {
        let reactions = message.attributes.compactMap { $0 as? ReactionsMessageAttribute }.first?.reactions ?? []
        for reaction in reactions {
            switch reaction.value {
            case let .builtin(value):
                if value.replacingOccurrences(of: "\u{FE0F}", with: "") == "❤" {
                    liked = reaction.isSelected
                    count = Int(reaction.count)
                } else if reaction.isSelected {
                    others.append(.builtin(value))
                }
            case let .custom(fileId) where reaction.isSelected: others.append(.custom(fileId: fileId, file: nil))
            default: break
            }
        }
    }
}

// Keep writes alive across sheet dismissal. An older response must never
// overwrite a newer tap on the same message.
final class ClipHeartWriter {
    private let context: AccountContext
    private var writes: [EngineMessage.Id: MetaDisposable] = [:]
    init(context: AccountContext) { self.context = context }
    deinit { for write in writes.values { write.dispose() } }

    func busy(_ id: EngineMessage.Id) -> Bool { writes[id] != nil }

    func set(_ desired: Bool, id: EngineMessage.Id, completion: @escaping (ClipHeart?) -> Void) {
        writes[id]?.dispose()
        let write = MetaDisposable()
        writes[id] = write
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak write] in
            guard let write else { return }
            self?.load(id, write, desired, verification: false, completion: completion)
        }
    }

    private func load(_ id: EngineMessage.Id, _ write: MetaDisposable, _ desired: Bool, verification: Bool, completion: @escaping (ClipHeart?) -> Void) {
        guard writes[id] === write else { return }
        // Search results are not necessarily in Telegram's local store yet.
        let request = id.peerId.namespace == Namespaces.Peer.CloudChannel
            ? context.engine.messages.getVerifiedClipMessages([id])
            : context.engine.messages.getMessagesLoadIfNecessary([id], strategy: .cloud(skipLocal: true))
        write.set((request
        |> deliverOnMainQueue).start(next: { [weak self, weak write] value in
            guard let self, let write, self.writes[id] === write, case let .result(messages) = value else { return }
            guard let message = messages.first(where: { $0.id == id }) else {
                self.finish(id, write, nil, completion)
                return
            }
            let actual = ClipHeart(EngineMessage(message))
            if verification {
                self.finish(id, write, actual, completion)
                return
            }
            var selected = actual.others
            if desired { selected.append(.builtin("❤")) }
            self.context.engine.messages.setMessageReactions(ids: [id], reactions: selected)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak write] in
                guard let write else { return }
                self?.load(id, write, desired, verification: true, completion: completion)
            }
        }, error: { [weak self, weak write] _ in
            if let write { self?.finish(id, write, nil, completion) }
        }))
    }

    private func finish(_ id: EngineMessage.Id, _ write: MetaDisposable, _ result: ClipHeart?, _ completion: (ClipHeart?) -> Void) {
        guard writes[id] === write else { return }
        writes.removeValue(forKey: id)?.dispose()
        completion(result)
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

final class PawlyGramClipsFeed {
    private let context: AccountContext
    let details = URLSession(configuration: .ephemeral)
    private var waitingForControl = false
    private var wantsFeed = false
    private var previewQueue: [String] = []
    private var knownRevision: UInt64?
    var disabledReason: String? { recommendations.monitor.reason }
    var permitted: Bool { recommendations.monitor.allowed && !waitingForControl }
    var stopped: (() -> Void)?

    func checkControl(force: Bool = false) {
        recommendations.monitor.check(force: force)
    }

    private func controlChanged() {
        let revision = recommendations.monitor.directory?.header.revision
        let resume = waitingForControl || (revision != nil && revision != knownRevision)
        knownRevision = revision
        waitingForControl = false
        if !permitted {
            generation += 1
            coverGeneration += 1
            recommendations.reset()
            page.set(nil)
            latest.set(nil)
            lookup.set(nil)
            stopWarmup()
            for task in tasks.values { task.cancel() }
            for task in previewTasks.values { task.cancel() }
            previewTasks.removeAll()
            tasks.removeAll()
            resolved.removeAll()
            slow.removeAll()
            skipped.removeAll()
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
            for key in previewQueue { requestPreview(key) }
        }
        previewQueue.removeAll()
    }

    private let page = MetaDisposable()
    private let latest = MetaDisposable()
    let hearts: ClipHeartWriter
    private let lookup = MetaDisposable()
    private var searched = false
    private var match: Int32?
    private let localKey: String
    private var localLikes: [String]
    private var aliases: [String: String] = [:]
    private var peerId: EnginePeer.Id?
    private var state: SearchMessagesState?
    private var posts: [Int32: ClipPost] = [:]
    private var order = PawlyGramClipOrder()
    let recommendations: PGRecommendations
    private(set) var personalize = true
    private var ranked: Bool { personalize && !shuffle && !friends && !likedOnly }
    var finishedCatalog: Bool { ranked && recommendations.exhausted && !recommendations.fallback && !recommendations.catalogFailed }
    var canReplay: Bool {
        permitted && finishedCatalog && !loading && (!recommendations.includeSeen || !items.isEmpty) &&
            recommendations.history.events.values.contains(where: { $0.excludedAsSeen && $0.mark >= 0 })
    }

    func learningId(_ clip: PawlyGramClip) -> UInt64? {
        guard ranked, clip.friendKey == nil, clip.channelId != nil, clip.source != standalone else { return nil }
        return UInt64(clip.id)
    }
    private(set) var shuffle = false
    private var lookAhead = 7
    private var exhausted = false
    private var failures = 0
    private var reading = false
    private var resolved: [URL: (Date, PawlyGramClip)] = [:]
    private var tasks: [URL: URLSessionDataTask] = [:]
    private var previewTasks: [URL: URLSessionDataTask] = [:]
    private var skipped = Set<URL>()
    private var slow = Set<URL>()
    private var standalone: URL?
    private var friendState: SearchMessagesState?
    private var chatAnchor: EngineMessage?
    private var earlier: [(String, URL)] = []
    private var olderCursor: EngineMessage.Id?
    private var newerCursor: EngineMessage.Id?
    private var didSearchChat = false
    private var beforeLimit = 1
    private var beforeCount = 0
    var anchored: Bool { chatAnchor != nil }
    var reviewing: Bool {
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
        videoCache.configure(megabytes: preferences.videoCacheMB)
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

    private var coverGeneration = 0
    func clearCache() {
        coverGeneration += 1
        stopWarmup()
        videoCache.clear()
        PawlyGramClipCovers.clear()
        for task in previewTasks.values { task.cancel() }
        previewTasks.removeAll()
        // Preserve the active list, its pagination cursor and the current position.
        // These are links and metadata, not media buffers.
    }

    private func accepts(_ message: EngineMessage, filter: PawlyGramClipsSettings) -> Bool {
        guard message.id.peerId != context.account.peerId, message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              message.effectivelyIncoming(context.account.peerId), message.author?.id != context.account.peerId,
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
    private var refreshed = Set<String>()
    private(set) var friends = false
    private var libraryKey: String { PawlyGramClipsSettings.storage(context) }
    var hasOlder: Bool { (friends || likedOnly) && pageBudget == 0 && !(friends ? friendEnd : exhausted) }
    func morePages() { pageBudget = 4; pump() }

    static func friendKey(_ id: EngineMessage.Id) -> String {
        String(id.peerId.toInt64()) + "." + String(id.id)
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
        let path = libraryKey + ".seen"
        var ids = UserDefaults.standard.stringArray(forKey: path) ?? []
        guard !ids.contains(key) else { return }
        ids.insert(key, at: 0)
        UserDefaults.standard.set(Array(ids.prefix(5000)), forKey: path)
    }

    // Search results can be absent from Postbox. Load the original before updating
    // reactions and verify the resulting selection instead of assuming success.
    private var friendWrites: [EngineMessage.Id: MetaDisposable] = [:]
    func react(to id: EngineMessage.Id, emoji: String, completion: @escaping (Bool?) -> Void) {
        guard friendMessages[Self.friendKey(id)]?.author?.id == id.peerId, friendWrites[id] == nil else { return }
        let write = MetaDisposable()
        friendWrites[id] = write
        func finish(_ result: Bool?) {
            guard self.friendWrites[id] === write else { return }
            self.friendWrites.removeValue(forKey: id)?.dispose()
            completion(result)
        }
        func request(_ expected: Bool?) {
            guard self.friendWrites[id] === write else { return }
            write.set((self.context.engine.messages.getMessagesLoadIfNecessary([id], strategy: .cloud(skipLocal: true))
            |> deliverOnMainQueue).start(next: { value in
                guard case let .result(list) = value else { return }
                guard let raw = list.first(where: { $0.id == id }) else { finish(nil); return }
                let message = EngineMessage(raw)
                let heart = ClipHeart(message)
                var selected = heart.others
                if heart.liked { selected.append(.builtin("❤")) }
                let had = selected.contains { $0.reaction == .builtin(emoji) }
                if let expected {
                    let key = Self.friendKey(id)
                    if self.friendMessages[key] != nil { self.friendMessages[key] = message }
                    finish(had == expected ? had : nil)
                    return
                }
                if had { selected.removeAll { $0.reaction == .builtin(emoji) } }
                else { selected.append(.builtin(emoji)) }
                self.context.engine.messages.setMessageReactions(ids: [id], reactions: selected)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { request(!had) }
            }, error: { _ in finish(nil) }))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak write] in
            guard let self, let write, self.friendWrites[id] === write else { return }
            self.friendWrites.removeValue(forKey: id)?.dispose()
            completion(nil)
        }
        request(nil)
    }

    // Keep an independent older prefix so a slow previous clip never holds up
    // the link the user tapped. Only fetch more of it near the upper edge.
    private func readChat(_ anchor: EngineMessage, direction: Int) {
        guard !reading else { return }
        let token = generation
        let cursor = (direction < 0 ? olderCursor : newerCursor) ?? anchor.id
        reading = true
        didSearchChat = true
        page.set((context.engine.messages.neighboringClips(cursor, direction: direction)
        |> take(1) |> deliverOnMainQueue).start(next: { [weak self] messages in
            guard let self, self.generation == token else { return }
            self.reading = false
            let sorted = messages.sorted { $0.id.id < $1.id.id }
            let older = sorted.filter { $0.id.id < cursor.id }
            let newer = sorted.filter { $0.id.id > cursor.id }
            if direction <= 0 { self.olderCursor = older.first?.id }
            if direction >= 0 { self.newerCursor = newer.last?.id }
            func add(_ message: EngineMessage, before: Bool) {
                guard message.id.peerId == anchor.id.peerId, message.id != anchor.id,
                      let url = PawlyGramClip.firstPost(in: message.text),
                      !self.reviewing || PGReviewCard(message) != nil else { return }
                let key = Self.friendKey(message.id)
                guard self.friendMessages[key] == nil else { return }
                self.friendMessages[key] = message
                if before { self.earlier.append((key, url)) }
                else { self.friendRows.append((key, url)) }
            }
            if direction <= 0 { for message in older.reversed() { add(message, before: true) } }
            if direction >= 0 { for message in newer { add(message, before: false) } }
            self.pump()
        }))
    }

    private func readFriends() {
        if let anchor = chatAnchor {
            if !didSearchChat { readChat(anchor, direction: 0); return }
            if newerCursor != nil { readChat(anchor, direction: 1); return }
            if reviewing { friendEnd = true; return }
        }
        guard !reading, !friendEnd, pageBudget > 0, let filter = friendFilter else { return }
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
            for raw in batch.messages {
                let message = EngineMessage(raw)
                guard message.id.peerId != self.chatAnchor?.id.peerId, PGReviewCard(message) == nil,
                      message.timestamp >= (self.friendSince ?? 0), self.accepts(message, filter: filter),
                      let link = PawlyGramClip.firstPost(in: message.text) else { continue }
                let key = Self.friendKey(message.id)
                if self.friendSeen.contains(key) { self.hasWatchedMatches = true; continue }
                guard self.friendMessages[key] == nil else { continue }
                self.friendMessages[key] = message
                self.friendRows.append((key, link))
            }
            self.pump()
        }))
    }

    func resumeAfterNetwork(at index: Int) {
        failures = 0
        failed = false
        exhausted = false
        friendEnd = false
        if index + 1 >= items.count { skipped.removeAll() }
        if ranked { recommendations.retryCatalog() }
        open(at: index)
    }

    func preferHighQuality(_ value: Bool) {
        if value != hd { rejected.removeAll(); refreshed.removeAll() }
        hd = value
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
    var reactionFailed: (() -> Void)?
    var postError: (() -> Void)?
    var recoveryFailed: ((URL) -> Void)?

    init(context: AccountContext) {
        self.context = context
        hearts = ClipHeartWriter(context: context)
        recommendations = PGRecommendations(context: context)
        let key = "PawlyGram.Clips.local." + String(describing: context.account.id)
        localKey = key
        localLikes = UserDefaults.standard.stringArray(forKey: key) ?? []
        aliases = UserDefaults.standard.dictionary(forKey: key + ".aliases") as? [String: String] ?? [:]
        recommendations.monitor.changed = { [weak self] in self?.controlChanged() }
        PawlyGramClipCovers.request = { [weak self] key in self?.requestPreview(key) }
    }

    private func requestPreview(_ key: String) {
        guard let url = PawlyGramClip.postURL(key), previewTasks[url] == nil,
              previewTasks.count < 4, PawlyGramClipCovers.image(for: key) == nil else { return }
        guard permitted else {
            if previewQueue.count < 4 && !previewQueue.contains(key) { previewQueue.append(key) }
            checkControl()
            return
        }
        if let clip = resolved[url]?.1 { loadCover(clip, for: url) }
        else { resolve(url, preview: true) }
    }

    private func loadCover(_ clip: PawlyGramClip, for url: URL) {
        guard let cover = clip.cover else { return }
        let token = coverGeneration
        let task = details.dataTask(with: cover) { [weak self] data, _, _ in
            let thumbnail = data.flatMap { $0.count < 5000000 ? UIImage(data: $0) : nil }?.preparingThumbnail(of: CGSize(width: 360, height: 480))
            DispatchQueue.main.async {
                guard let self, self.coverGeneration == token else { return }
                self.previewTasks[url] = nil
                guard let thumbnail else { return }
                PawlyGramClipCovers.save(thumbnail, for: url.absoluteString)
                if clip.link != url { PawlyGramClipCovers.save(thumbnail, for: clip.link.absoluteString) }
            }
        }
        previewTasks[url] = task
        task.resume()
    }

    deinit {
        page.dispose()
        latest.dispose()
        lookup.dispose()
        details.invalidateAndCancel()
    }

    // Retain the channel's original short code when sharing so a second
    // device can find the same post without our local redirect history.
    func shareURL(_ clip: PawlyGramClip) -> URL {
        clip.channelId.flatMap { posts[$0]?.url } ?? clip.link
    }

    func messageId(_ clip: PawlyGramClip) -> EngineMessage.Id? { clip.channelId.flatMap { posts[$0]?.id } }
    func liked(_ clip: PawlyGramClip) -> Bool { clip.channelId.flatMap { posts[$0]?.liked } ?? localLikes.contains(clip.id) }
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
        limit = max(0, index - beforeCount) + lookAhead
    }

    func reset(liked: Bool, link: URL? = nil, origin: EngineMessage? = nil, reload: Bool = false, friends: Bool = false, repeatSeen: Bool = false) {
        warmingStartup = false
        self.friends = friends
        recommendations.reset()
        recommendations.includeSeen = repeatSeen
        if !liked && !friends { recommendations.reloadNeeded = false }
        friendRows.removeAll()
        friendMessages.removeAll()
        chatAnchor = friends ? origin : nil
        didSearchChat = false
        earlier.removeAll()
        newerCursor = nil
        olderCursor = nil
        beforeLimit = 1
        beforeCount = 0
        if let chatAnchor { friendMessages[Self.friendKey(chatAnchor.id)] = chatAnchor }
        friendState = nil
        friendEnd = false
        pageBudget = 4
        let filter = PawlyGramClipsSettings(context: context)
        friendFilter = friends ? filter : nil
        friendSince = filter.friendDays > 0 ? Int32(clamping: Int(Date().timeIntervalSince1970) - filter.friendDays * 86400) : nil
        hasWatchedMatches = false
        friendSeen = !friends || filter.includeSeen ? [] : Set(UserDefaults.standard.stringArray(forKey: libraryKey + ".seen") ?? [])
        generation += 1
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        page.set(nil)
        reading = false
        likedOnly = liked
        lookup.set(nil)
        searched = false
        match = nil
        standalone = link
        skipped.removeAll()
        slow.removeAll()
        failures = 0
        items.removeAll()
        limit = lookAhead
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
        resolved = resolved.filter { Date().timeIntervalSince($0.value.0) < (reload ? 90 : 900) }
        open()
    }

    func open(at index: Int = 0) {
        if failures >= 5 { failures = 0 }
        if hasOlder && index + 1 >= items.count && !items.isEmpty { pageBudget = 4 }
        if anchored && index <= 2 { beforeLimit = max(beforeLimit, beforeCount + 3) }
        limit = max(limit, max(0, index - beforeCount) + lookAhead)
        pump()
    }

    private func readPage() {
        if ranked && !reading { recommendations.useLatestForNextPage() }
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
                    self.failures = 5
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
                    self.posts[item.row.mid] = ClipPost(message: item.message, url: item.link)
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
                    self.posts[message.id.id] = ClipPost(message: EngineMessage(message), url: url)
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

    private func locate(_ link: URL, clip: PawlyGramClip) {
        guard match == nil, let peerId else { return }
        if let id = (recommendations.order + order.recent).first(where: { key in
            guard let post = posts[key] else { return false }
            return matches(post, clip: clip, link: link)
        }) {
            match = id
            lookup.set(nil)
            return
        }
        guard !searched else { return }
        searched = true
        let token = generation
        let location = SearchMessagesLocation.peer(peerId: peerId, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
        var terms = [clip.id]
        if !PawlyGramClip.isPostPath(link.path) { terms.append(link.lastPathComponent) }
        // A shared canonical URL may refer to a short link we already resolved.
        for (raw, knownId) in aliases where knownId == clip.id && terms.count < 3 {
            guard let url = PawlyGramClip.postURL(raw), !terms.contains(url.lastPathComponent) else { continue }
            terms.append(url.lastPathComponent)
        }
        let queries = terms.map { term in
            context.engine.messages.searchMessages(location: location, query: term, state: nil, limit: 16)
        }
        lookup.set((combineLatest(queries) |> deliverOnMainQueue).start(next: { [weak self] batches in
            guard let self, token == self.generation, self.match == nil else { return }
            for (batch, _) in batches {
                for message in batch.messages where message.id.peerId == peerId {
                    guard let url = PawlyGramClip.firstPost(in: message.text) else { continue }
                    let post = ClipPost(message: EngineMessage(message), url: url)
                    guard self.matches(post, clip: clip, link: link) else { continue }
                    if !self.hearts.busy(post.id) { self.posts[post.id.id] = post }
                    self.match = post.id.id
                    self.pump()
                    return
                }
            }
        }))
    }

    // Only ranked suggestions can pass a slow URL. Never reorder cards the
    // user already sees or change the chronology of a chat or likes.
    private var orderedIds: [Int32] {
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
        wantsFeed = true
        if !permitted {
            checkControl()
            waitingForControl = recommendations.monitor.checking
            loading = waitingForControl && disabledReason == nil
            failed = !loading && disabledReason == nil
            changed?()
            return
        }
        var queue: [(Int32?, URL, String?)] = []
        if let standalone {
            if let clip = resolved[standalone]?.1 { locate(standalone, clip: clip) }
            queue.append((match, standalone, chatAnchor.map { Self.friendKey($0.id) }))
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
        for id in orderedIds {
            if friends { break }
            guard let post = posts[id], !likedOnly || post.liked else { continue }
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
        if let anchor = chatAnchor, didSearchChat, olderCursor != nil, earlier.count < beforeLimit {
            readChat(anchor, direction: -1)
        }
        if queue.count < limit && failures < 5 {
            if friends { readFriends() }
            else if !likedOnly || pageBudget > 0 { readPage() }
        }
        var result: [PawlyGramClip] = []
        let canPassSlow = ranked && !recommendations.fallback && standalone == nil
        var blocked = false
        for (id, url, friend) in queue.prefix(limit) {
            if var clip = resolved[url]?.1 {
                if !blocked {
                    clip = clip.quality(hd, excluding: rejected[clip.id] ?? [])
                    clip.friendKey = friend
                    clip.channelId = id
                    if friend != nil && id == nil {
                        let matchedPost = order.recent.first(where: { key in
                            guard let post = posts[key] else { return false }
                            return matches(post, clip: clip, link: url)
                        })
                        clip.channelId = matchedPost
                    }
                    clip.source = url
                    if standalone != nil, id != nil, result.first?.id == clip.id {
                        if result[0].channelId == nil { result[0].channelId = id }
                    } else {
                        result.append(clip)
                    }
                }
            } else {
                if failures >= 5 && tasks[url] == nil { break }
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
        if anchored {
            var prefix = [PawlyGramClip]()
            for (key, url) in earlier where !skipped.contains(url) {
                if prefix.count >= beforeLimit { break }
                guard var clip = resolved[url]?.1 else {
                    if tasks[url] == nil && tasks.count < 2 { resolve(url) }
                    break
                }
                clip = clip.quality(hd, excluding: rejected[clip.id] ?? [])
                clip.friendKey = key
                clip.source = url
                prefix.append(clip)
            }
            if !result.isEmpty {
                beforeCount = prefix.count
                result.insert(contentsOf: prefix.reversed(), at: 0)
            }
        }
        loading = reading || blocked || !tasks.isEmpty
        items = result
        if warmingStartup {
            for clip in result.prefix(2) where clip.photos.isEmpty {
                videoCache.warm(clip.media, session: details)
            }
        }
        changed?()
    }

    private func resolve(_ url: URL, preview: Bool = false) {
        if PawlyGramClip.isPostPath(url.path) { fetch(url, canonical: url, preview: preview); return }
        let token = preview ? coverGeneration : generation
        let task = details.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { [weak self] _, response, _ in
            DispatchQueue.main.async {
                guard let self, token == (preview ? self.coverGeneration : self.generation) else { return }
                guard let raw = response?.url, let link = PawlyGramClip.postURL(raw.absoluteString),
                      PawlyGramClip.isPostPath(link.path) else { self.finish(url, nil, preview: preview); return }
                self.fetch(url, canonical: link, preview: preview)
            }
        }
        if preview { previewTasks[url] = task } else { tasks[url] = task }
        task.resume()
    }

    private func fetch(_ url: URL, canonical: URL, preview: Bool, retry: Bool = false) {
        let path = canonical.path.replacingOccurrences(of: "/photo/", with: "/video/")
        let target = retry ? canonical.absoluteString : "https://www.tiktok.com" + path + "?lang=ru-RU&region=US"
        guard let endpoint = URL(string: target) else { finish(url, nil, preview: preview); return }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: retry ? 8 : 7)
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.5", forHTTPHeaderField: "Accept-Language")
        let token = preview ? coverGeneration : generation
        let task = details.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let clip = status == 200 ? data.flatMap { PawlyGramClip.parse($0, requestedID: canonical.lastPathComponent).first } : nil
            let code = (error as? URLError)?.code
            let transient = status == 200 || status == 408 || (500...599).contains(status) || code == .timedOut || code == .networkConnectionLost
            DispatchQueue.main.async {
                guard let self, token == (preview ? self.coverGeneration : self.generation) else { return }
                if clip == nil && !preview {
                    let again = !retry && transient && self.permitted
                    let action = again ? "повтор по прямой ссылке" : "пропуск"
                    self.recommendations.monitor.log.add("Метаданные TikTok · HTTP \(status) · \(data?.count ?? 0) Б · \(action)")
                    if again {
                        self.fetch(url, canonical: canonical, preview: false, retry: true)
                        return
                    }
                } else if retry {
                    self.recommendations.monitor.log.add("Метаданные TikTok · повтор успешен")
                }
                self.finish(url, clip, preview: preview)
            }
        }
        if preview { previewTasks[url] = task } else { tasks[url] = task }
        task.resume()
    }

    private func finish(_ url: URL, _ clip: PawlyGramClip?, preview: Bool) {
        if let clip, !PawlyGramClip.isPostPath(url.path), aliases[url.absoluteString] != clip.id {
            if aliases.count >= 1000, let old = aliases.keys.first { aliases[old] = nil }
            aliases[url.absoluteString] = clip.id
            UserDefaults.standard.set(aliases, forKey: localKey + ".aliases")
        }
        if preview {
            previewTasks[url] = nil
            if let clip { loadCover(clip, for: url) }
            return
        }
        tasks[url] = nil
        slow.remove(url)
        if var clip {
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
            failures += 1
            failed = items.isEmpty || failures >= 5
            skipped.insert(url)
            if standalone == url { standalone = nil; match = nil; lookup.set(nil); postError?() }
        }
        pump()
    }

    func refreshPost(_ clip: PawlyGramClip) {
        guard permitted, let id = messageId(clip), !hearts.busy(id) else { return }
        latest.set((context.engine.messages.getVerifiedClipMessages([id])
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self, !self.hearts.busy(id), case let .result(messages) = value,
                  let message = messages.first, let post = self.posts[id.id] else { return }
            self.posts[id.id] = ClipPost(message: EngineMessage(message), url: post.url)
            self.pump()
        }))
    }

    func toggle(_ clip: PawlyGramClip) {
        guard permitted else { return }
        guard let id = messageId(clip), let post = posts[id.id] else {
            if localLikes.contains(clip.id) { localLikes.removeAll { $0 == clip.id } }
            else { localLikes = Array(([clip.id] + localLikes).prefix(2000)) }
            UserDefaults.standard.set(localLikes, forKey: localKey)
            changed?()
            return
        }
        let desired = !post.liked
        let learn = learningId(clip)
        posts[id.id]?.liked = desired
        hearts.set(desired, id: id) { [weak self] result in
            guard let self else { return }
            let actual = result?.liked ?? post.confirmed
            self.posts[id.id]?.liked = actual
            self.posts[id.id]?.confirmed = actual
            if let learn, result != nil && actual == desired {
                self.recommendations.record(learn) { $0.liked = actual }
            }
            self.pump()
            if actual != desired || result == nil { self.reactionFailed?() }
        }
        pump()
    }
}
