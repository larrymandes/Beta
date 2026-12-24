import UIKit
import WebKit
import Display
import AccountContext
import TelegramCore
import SwiftSignalKit

private struct ClipPost {
    let id: EngineMessage.Id
    let url: URL
    var replies: Int
    var liked: Bool
    var others: [UpdateMessageReaction] = []

    init(message: EngineMessage, url: URL) {
        self.id = message.id
        self.url = url
        self.replies = Int(message.attributes.compactMap { $0 as? ReplyThreadMessageAttribute }.first?.count ?? 0)
        self.liked = false
        let reactions = message.attributes.compactMap { $0 as? ReactionsMessageAttribute }.first?.reactions ?? []
        for reaction in reactions where reaction.isSelected {
            switch reaction.value {
            case let .builtin(value):
                if value.replacingOccurrences(of: "\u{FE0F}", with: "") == "❤" {
                    liked = true
                } else {
                    others.append(.builtin(value))
                }
            case let .custom(fileId): others.append(.custom(fileId: fileId, file: nil))
            case .stars: break
            }
        }
    }
}

final class PawlyGramClipsFeed {
    private let context: AccountContext
    let details = URLSession(configuration: .ephemeral)
    private let page = MetaDisposable()
    private let latest = MetaDisposable()
    private var writes: [Int32: MetaDisposable] = [:]
    private var peerId: EnginePeer.Id?
    private var state: SearchMessagesState?
    private var posts: [Int32: ClipPost] = [:]
    private var order: [Int32] = []
    private var exhausted = false
    private var failures = 0
    private var reading = false
    private var resolved: [URL: (Date, PawlyGramClip)] = [:]
    private var tasks: [URL: URLSessionDataTask] = [:]
    private var previewTasks: [URL: URLSessionDataTask] = [:]
    private var skipped = Set<URL>()
    private var standalone: URL?
    private var limit = 7
    private var generation = 0
    private(set) var items: [PawlyGramClip] = []
    private(set) var likedOnly = false
    private(set) var loading = false
    private(set) var failed = false
    var changed: (() -> Void)?
    var reactionFailed: (() -> Void)?
    var postError: (() -> Void)?
    let store: WKWebsiteDataStore

    init(context: AccountContext) {
        self.context = context
        let accountKey = String(describing: context.account.id)
        if #available(iOS 17.0, *) {
            let key = "PawlyGram.Clips.store." + accountKey
            let identifier = UserDefaults.standard.string(forKey: key).flatMap { UUID(uuidString: $0) } ?? UUID()
            UserDefaults.standard.set(identifier.uuidString, forKey: key)
            store = WKWebsiteDataStore(forIdentifier: identifier)
        } else {
            store = .nonPersistent()
        }
        PawlyGramClipCovers.request = { [weak self] key in
            guard let self, let url = PawlyGramClip.postURL(key), self.previewTasks[url] == nil,
                  self.previewTasks.count < 4, PawlyGramClipCovers.image(for: key) == nil else { return }
            if let clip = self.resolved[url]?.1 { self.loadCover(clip, for: url) }
            else { self.resolve(url, preview: true) }
        }
    }

    private func loadCover(_ clip: PawlyGramClip, for url: URL) {
        guard let cover = clip.cover else { return }
        let task = details.dataTask(with: cover) { [weak self] data, _, _ in
            let thumbnail = data.flatMap { $0.count < 5000000 ? UIImage(data: $0) : nil }?.preparingThumbnail(of: CGSize(width: 360, height: 480))
            DispatchQueue.main.async {
                self?.previewTasks[url] = nil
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
        for write in writes.values { write.dispose() }
        details.invalidateAndCancel()
    }

    func messageId(_ clip: PawlyGramClip) -> EngineMessage.Id? { clip.channelId.flatMap { posts[$0]?.id } }
    func liked(_ clip: PawlyGramClip) -> Bool { clip.channelId.flatMap { posts[$0]?.liked } ?? false }
    func comments(_ clip: PawlyGramClip) -> Int? { clip.channelId.flatMap { posts[$0]?.replies } }

    func updateComments(id: EngineMessage.Id, count: Int) {
        guard posts[id.id]?.id == id else { return }
        posts[id.id]?.replies = max(0, count)
        changed?()
    }

    func reset(liked: Bool, link: URL? = nil, reload: Bool = false) {
        generation += 1
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        page.set(nil)
        reading = false
        likedOnly = liked
        standalone = link
        skipped.removeAll()
        failures = 0
        items.removeAll()
        limit = 7
        failed = false
        if reload {
            state = nil
            exhausted = false
            order.removeAll()
            resolved.removeAll()
        }
        resolved = resolved.filter { Date().timeIntervalSince($0.value.0) < 900 }
        open()
    }

    func open(at index: Int = 0) {
        limit = max(limit, index + 7)
        pump()
    }

    private func readPage() {
        guard !reading, !exhausted else { return }
        reading = true
        let token = generation
        guard let peerId else {
            page.set((context.engine.peers.resolvePeerByName(name: "pawlygramvideos", referrer: nil)
            |> deliverOnMainQueue).start(next: { [weak self] value in
                guard let self, self.generation == token, case let .result(peer) = value else { return }
                self.reading = false
                self.peerId = peer?.id
                if peer == nil { self.exhausted = true; self.failed = true }
                self.pump()
            }))
            return
        }
        let location = SearchMessagesLocation.peer(peerId: peerId, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
        page.set((context.engine.messages.searchMessages(location: location, query: "", state: state, limit: 32)
        |> deliverOnMainQueue).start(next: { [weak self] result in
            guard let self, self.generation == token else { return }
            self.reading = false
            let (batch, cursor) = result
            let stalled = self.state.map { $0 == cursor } ?? false
            self.state = cursor
            self.exhausted = batch.completed || stalled || batch.messages.isEmpty || batch.messages.count >= Int(batch.totalCount)
            let existing = Set(self.order)
            for message in batch.messages.sorted(by: { $0.id.id > $1.id.id }) where message.id.peerId == peerId && !existing.contains(message.id.id) {
                guard let url = PawlyGramClip.firstPost(in: message.text) else { continue }
                if self.writes[message.id.id] == nil {
                    self.posts[message.id.id] = ClipPost(message: EngineMessage(message), url: url)
                }
                self.order.append(message.id.id)
            }
            self.pump()
        }))
    }

    // Only publish a contiguous prefix. A fast response for an older post
    // must not move the item currently under the user's finger.
    private func pump() {
        var queue: [(Int32?, URL)] = []
        if let standalone { queue.append((nil, standalone)) }
        for id in order {
            guard let post = posts[id], !likedOnly || post.liked else { continue }
            if !skipped.contains(post.url) {
                if standalone == post.url { queue[0] = (id, post.url) }
                else { queue.append((id, post.url)) }
            }
            if queue.count >= limit + 1 { break }
        }
        if queue.count < limit && !exhausted && failures < 5 { readPage() }
        var result: [PawlyGramClip] = []
        var blocked = false
        for (id, url) in queue.prefix(limit) {
            if var clip = resolved[url]?.1 {
                if !blocked {
                    clip.channelId = id
                    clip.source = url
                    if standalone != nil, id != nil, result.first?.id == clip.id {
                        result[0] = clip
                    } else {
                        result.append(clip)
                    }
                }
            } else {
                if failures >= 5 && tasks[url] == nil { break }
                blocked = true
                if tasks[url] == nil && tasks.count < 2 { resolve(url) }
            }
        }
        loading = reading || blocked || !tasks.isEmpty
        items = result
        changed?()
    }

    private func resolve(_ url: URL, preview: Bool = false) {
        if PawlyGramClip.isPostPath(url.path) { fetch(url, canonical: url, preview: preview); return }
        let token = generation
        let task = details.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { [weak self] _, response, _ in
            DispatchQueue.main.async {
                guard let self, preview || token == self.generation else { return }
                guard let raw = response?.url, let link = PawlyGramClip.postURL(raw.absoluteString),
                      PawlyGramClip.isPostPath(link.path) else { self.finish(url, nil, preview: preview); return }
                self.fetch(url, canonical: link, preview: preview)
            }
        }
        if preview { previewTasks[url] = task } else { tasks[url] = task }
        task.resume()
    }

    private func fetch(_ url: URL, canonical: URL, preview: Bool) {
        let path = canonical.path.replacingOccurrences(of: "/photo/", with: "/video/")
        guard let endpoint = URL(string: "https://www.tiktok.com" + path + "?lang=ru-RU&region=US") else { return }
        var request = URLRequest(url: endpoint, timeoutInterval: 12)
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.5", forHTTPHeaderField: "Accept-Language")
        let token = generation
        let task = details.dataTask(with: request) { [weak self] data, response, _ in
            let valid = (response as? HTTPURLResponse)?.statusCode == 200
            let clip = valid ? data.flatMap { PawlyGramClip.parse($0).first(where: { path.hasSuffix("/" + $0.id) }) } : nil
            DispatchQueue.main.async {
                guard let self, preview || token == self.generation else { return }
                self.finish(url, clip, preview: preview)
            }
        }
        if preview { previewTasks[url] = task } else { tasks[url] = task }
        task.resume()
    }

    private func finish(_ url: URL, _ clip: PawlyGramClip?, preview: Bool) {
        if preview {
            previewTasks[url] = nil
            if let clip { loadCover(clip, for: url) }
            return
        }
        tasks[url] = nil
        if let clip {
            failures = 0
            resolved[url] = (Date(), clip)
            resolved[clip.link] = (Date(), clip)
        } else {
            failed = true
            failures += 1
            skipped.insert(url)
            if standalone == url { standalone = nil; postError?() }
        }
        pump()
    }

    func refreshPost(_ clip: PawlyGramClip) {
        guard let id = messageId(clip), writes[id.id] == nil else { return }
        latest.set((context.engine.messages.getMessagesLoadIfNecessary([id], strategy: .cloud(skipLocal: true))
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self, self.writes[id.id] == nil, case let .result(messages) = value,
                  let message = messages.first, let post = self.posts[id.id] else { return }
            self.posts[id.id] = ClipPost(message: EngineMessage(message), url: post.url)
            self.pump()
        }))
    }

    func toggle(_ clip: PawlyGramClip) {
        guard let id = messageId(clip), writes[id.id] == nil, let original = posts[id.id] else { return }
        let desired = !original.liked
        posts[id.id]?.liked = desired
        let write = MetaDisposable()
        writes[id.id] = write
        pump()
        let rollback: () -> Void = { [weak self] in
            guard let self else { return }
            self.writes.removeValue(forKey: id.id)?.dispose()
            self.posts[id.id] = original
            self.pump()
            self.reactionFailed?()
        }
        // History search may not have inserted this message into Postbox yet.
        write.set((context.engine.messages.getMessagesLoadIfNecessary([id], strategy: .cloud(skipLocal: true))
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self, case let .result(messages) = value else { return }
            guard let message = messages.first else { rollback(); return }
            var reactions = ClipPost(message: EngineMessage(message), url: original.url).others
            if desired { reactions.append(.builtin("❤")) }
            self.context.engine.messages.setMessageReactions(ids: [id], reactions: reactions)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let write = self.writes[id.id] else { return }
                write.set((self.context.engine.messages.getMessagesLoadIfNecessary([id], strategy: .cloud(skipLocal: true))
                |> deliverOnMainQueue).start(next: { [weak self] value in
                    guard let self, case let .result(messages) = value else { return }
                    guard let message = messages.first else { rollback(); return }
                    let actual = ClipPost(message: EngineMessage(message), url: original.url)
                    self.writes.removeValue(forKey: id.id)?.dispose()
                    self.posts[id.id] = actual
                    self.pump()
                    if actual.liked != desired { self.reactionFailed?() }
                }, error: { _ in rollback() }))
            }
        }, error: { _ in rollback() }))
    }
}

final class ClipAccountController: UIViewController {
    init(store: WKWebsiteDataStore) {
        super.init(nibName: nil, bundle: nil)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.mediaTypesRequiringUserActionForPlayback = .all
        let web = WKWebView(frame: .zero, configuration: config)
        view = web
        title = "TikTok"
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        web.load(URLRequest(url: URL(string: "https://www.tiktok.com/login")!))
    }

    required init?(coder: NSCoder) { return nil }

    @objc private func close() { dismiss(animated: true) }
}
