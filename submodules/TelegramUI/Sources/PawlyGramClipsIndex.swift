import Foundation
import UIKit
import AccountContext
import TelegramCore
import SwiftSignalKit

// Caller resolves the trusted channel first, uses the main queue, and retains this object.
// This is a read path. A Postbox value alone is not proof of a server-side write.
final class PGTelegramWindow {
    struct Bound {
        let row: PGSnapshot.Row
        let message: EngineMessage
        let link: URL
    }

    enum Result {
        case ready([Bound], missing: [UInt64])
        case unavailable
    }

    private let pending = MetaDisposable()
    private var generation = 0

    deinit {
        pending.dispose()
    }

    func cancel() {
        generation &+= 1
        pending.set(nil)
    }

    func read(
        context: AccountContext,
        snapshot: PGSnapshot,
        peerId: EnginePeer.Id,
        ids: [UInt64],
        completion: @escaping (Result) -> Void
    ) {
        cancel()
        guard peerId.namespace == Namespaces.Peer.CloudChannel,
              peerId.id._internalGetInt64Value() == snapshot.source,
              (1...20).contains(ids.count), Set(ids).count == ids.count else {
            completion(.unavailable)
            return
        }
        let rows: [PGSnapshot.Row] = ids.compactMap { id in
            guard let index = snapshot.byTikTokId[id] else { return nil }
            return snapshot.rows[index]
        }
        guard rows.count == ids.count else {
            completion(.unavailable)
            return
        }
        let request = rows.map {
            EngineMessage.Id(peerId: peerId, namespace: Namespaces.Message.Cloud, id: $0.mid)
        }
        let token = generation
        let subscription = MetaDisposable()
        pending.set(subscription)
        let finish: (Result) -> Void = { [weak self] value in
            guard let self, self.generation == token else { return }
            self.cancel()
            completion(value)
        }
        let signal = context.engine.messages.getVerifiedClipMessages(request)
        subscription.set((signal |> deliverOnMainQueue).start(next: { value in
            guard case let .result(messages) = value else { return }
            var byId = [EngineMessage.Id: EngineMessage]()
            var repeated = Set<EngineMessage.Id>()
            for raw in messages {
                let message = EngineMessage(raw)
                if byId.updateValue(message, forKey: message.id) != nil {
                    repeated.insert(message.id)
                }
            }
            var ready = [Bound]()
            var missing = [UInt64]()
            for (row, key) in zip(rows, request) {
                guard !repeated.contains(key), let message = byId[key],
                      let link = PawlyGramClip.firstPost(in: message.text),
                      PawlyGramClip.isPostPath(link.path),
                      message.text.trimmingCharacters(in: .whitespacesAndNewlines) == link.absoluteString,
                      link.lastPathComponent == String(row.tiktokId) else {
                    missing.append(row.tiktokId)
                    continue
                }
                ready.append(Bound(row: row, message: message, link: link))
            }
            finish(.ready(ready, missing: missing))
        }, error: { _ in
            finish(.unavailable)
        }, completed: {
            finish(.unavailable)
        }))
    }
}


// All mutable UI/session state is owned by the main queue. Catalog parsing, disk I/O
// and recommendation work are serial per account, outside the UI thread.
final class PGRecommendations: PGInterestModel {
    private let context: AccountContext
    private let worker = DispatchQueue(label: "PawlyGram.Index", qos: .userInitiated)
    private let folder: URL
    private let subscription = MetaDisposable()
    private let fetch = MetaDisposable()
    private let window = PGTelegramWindow()
    private var timeout: DispatchWorkItem?
    private var generation = 0
    private var ranker: PGRanker?
    private var checked = false
    private var previous: [UInt64] = []
    private var reserved = Set<UInt64>()
    private var misses = 0
    private var reasons = [UInt64: Int]()
    var includeSeen = false

    func hidden(_ id: UInt64) -> Bool {
        if let ranker { return ranker.hidden(id, history: history) }
        return history.events[id]?.mark == -1
    }

    func row(_ id: UInt64) -> PGSnapshot.Row? {
        guard let catalog = ranker?.snapshot, let i = catalog.byTikTokId[id] else { return nil }
        return catalog.rows[i]
    }

    func why(_ id: UInt64, russian: Bool) -> String {
        switch reasons[id] {
        case 1: return russian ? "По недавним просмотрам" : "Based on recent views"
        case 2: return russian ? "Смежная тема" : "A related topic"
        case 3: return russian ? "Недавняя публикация" : "A recent post"
        case 4: return russian ? "Знакомство с новой темой" : "Exploring other topics"
        default: return russian ? "Учитываем интересы, язык, свежесть и популярность" : "Based on interests, language, freshness and popularity"
        }
    }

    func toggle(author: UInt64, handle: String) {
        if history.hiddenAuthors.remove(author) == nil {
            history.hiddenAuthors.insert(author)
            history.authorNames[author] = handle
        } else { history.authorNames[author] = nil }
        reloadNeeded = true
        persist()
    }

    func toggle(topic: UInt16) {
        if history.hiddenTags.remove(topic) == nil { history.hiddenTags.insert(topic) }
        reloadNeeded = true
        persist()
    }
    private(set) var exhausted = false
    private(set) var fallback = false
    private(set) var order: [Int32] = []
    var language: UInt8 = 1
    var reloadNeeded = false
    private(set) var history = PGHistory()
    private var loaded = false
    private var waiting: [() -> Void] = []
    private var saveJob: DispatchWorkItem?

    init(context: AccountContext) {
        self.context = context
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.folder = base.appendingPathComponent("PawlyGramRank-" + String(describing: context.account.id), isDirectory: true)
        let folder = self.folder
        let marks = UserDefaults.standard.stringArray(forKey: "PawlyGram.Clips.interest." + String(describing: context.account.id)) ?? []
        worker.async { [weak self] in
            var directory = folder
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var properties = URLResourceValues()
            properties.isExcludedFromBackup = true
            try? directory.setResourceValues(properties)
            let data = try? Data(contentsOf: directory.appendingPathComponent("state.json"))
            var state = data.flatMap { try? JSONDecoder().decode(PGHistory.self, from: $0) } ?? PGHistory()
            if data == nil {
                for mark in marks.reversed() {
                    if let id = UInt64(mark.dropFirst()), mark.first == "-" || mark.first == "+" {
                        // Undated legacy marks have no recent-interest boost.
                        state.record(id, at: Date().timeIntervalSince1970 - 21 * 86400) { $0.mark = mark.first == "+" ? 1 : -1 }
                    }
                }
            }
            let history = state
            let cached = try? Data(contentsOf: directory.appendingPathComponent("catalog.bin"))
            let ranker = cached.flatMap { try? PGSnapshot.read($0, source: PGChannels.source, newerThan: 0) }.map(PGRanker.init)
            DispatchQueue.main.async {
                guard let self else { return }
                self.history = history
                self.ranker = ranker
                self.loaded = true
                let tasks = self.waiting
                self.waiting.removeAll()
                for task in tasks { task() }
            }
        }
    }

    deinit {
        timeout?.cancel()
        subscription.dispose()
        fetch.dispose()
    }

    func whenReady(_ block: @escaping () -> Void) {
        if loaded { block() } else { waiting.append(block) }
    }

    private func persist() {
        saveJob?.cancel()
        let url = folder.appendingPathComponent("state.json")
        let current = history
        let job = DispatchWorkItem {
            guard let data = try? JSONEncoder().encode(current) else { return }
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        saveJob = job
        worker.async(execute: job)
    }

    func record(_ id: UInt64, _ change: @escaping (inout PGHistory.Event) -> Void) {
        whenReady { [weak self] in
            guard let self else { return }
            self.history.record(id, at: Date().timeIntervalSince1970, change)
            self.persist()
        }
    }

    func apply(_ value: PGInterests, reset: Bool = false) {
        if reset {
            history.events = history.events.filter { $0.value.mark < 0 }
            UserDefaults.standard.removeObject(forKey: "PawlyGram.Clips.interest." + String(describing: context.account.id))
        }
        history.imported = value
        history.importedAt = Date().timeIntervalSince1970
        reloadNeeded = true
        persist()
    }

    func export(_ completion: @escaping (PGInterests) -> Void) {
        let model = ranker, current = history
        worker.async {
            var result = current.imported
            if let model {
                let profile = model.learn(current, now: Date().timeIntervalSince1970)
                for (id, value) in profile.long {
                    result.topics[String(id)] = max(-12, min(value, 12))
                }
            }
            let value = result
            DispatchQueue.main.async { completion(value) }
        }
    }

    func reset() {
        cancel()
        includeSeen = false
        reasons.removeAll()
        previous.removeAll()
        reserved.removeAll()
        order.removeAll()
        fallback = false
        exhausted = false
        checked = false
        misses = 0
    }

    private func cancel() {
        generation &+= 1
        subscription.set(nil)
        fetch.set(nil)
        timeout?.cancel()
        timeout = nil
        window.cancel()
    }

    func next(peer: EnginePeer.Id, completion: @escaping ([PGTelegramWindow.Bound]) -> Void) {
        let token = generation
        whenReady { [weak self] in
            guard let self, self.generation == token else { return }
            if self.checked {
                self.select(peer, completion)
            } else {
                self.checked = true
                self.loadCatalog { [weak self] in self?.select(peer, completion) }
            }
        }
    }

    private func loadCatalog(_ done: @escaping () -> Void) {
        cancel()
        let token = generation
        let current = ranker?.snapshot.revision ?? 0
        let finish: (PGRanker?, Data?) -> Void = { [weak self] model, bytes in
            guard let self, self.generation == token else { return }
            self.cancel()
            if let model, let bytes {
                self.ranker = model
                let path = self.folder.appendingPathComponent("catalog.bin")
                self.worker.async { try? bytes.write(to: path, options: .atomic) }
            }
            done()
        }
        let timer = DispatchWorkItem { finish(nil, nil) }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + (current == 0 ? 12 : 4), execute: timer)
        let resolver = MetaDisposable()
        subscription.set(resolver)
        resolver.set((context.engine.peers.resolvePeerByName(name: "pawlygramindexes", referrer: nil)
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self, self.generation == token, case let .result(peer) = value else { return }
            guard let id = peer?.id, id.namespace == Namespaces.Peer.CloudChannel,
                  id.id._internalGetInt64Value() == PGChannels.index else { finish(nil, nil); return }
            let location = SearchMessagesLocation.peer(peerId: id, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
            let search = MetaDisposable()
            self.subscription.set(search)
            search.set((self.context.engine.messages.searchMessages(location: location, query: "", state: nil, limit: 12)
            |> take(1) |> deliverOnMainQueue).start(next: { [weak self] result in
                guard let self, self.generation == token else { return }
                for message in result.0.messages.sorted(by: { $0.id.id > $1.id.id }) where message.id.peerId == id {
                    guard let file = message.media.compactMap({ $0 as? TelegramMediaFile }).first,
                          let name = file.fileName, name.hasPrefix("pawlygram-"), name.hasSuffix(".bin"),
                          let revision = UInt64(name.dropFirst(10).dropLast(4)),
                          let size = file.size, size >= 64, size <= Int64(PGSnapshot.maxBytes) else { continue }
                    guard revision > current else { finish(nil, nil); return }
                    let resource = EngineMediaResource(file.resource)
                    let read = MetaDisposable()
                    self.subscription.set(read)
                    read.set((self.context.engine.resources.data(resource: resource)
                    |> filter { $0.isComplete } |> take(1) |> deliverOnMainQueue).start(next: { [weak self] data in
                        guard let self, self.generation == token else { return }
                        self.worker.async {
                            guard data.availableSize == size, let bytes = data.read(), bytes.count == Int(size),
                                  let snapshot = try? PGSnapshot.read(bytes, source: PGChannels.source, newerThan: current),
                                  snapshot.revision == revision else {
                                DispatchQueue.main.async { finish(nil, nil) }
                                return
                            }
                            let model = PGRanker(snapshot)
                            DispatchQueue.main.async { finish(model, bytes) }
                        }
                    }))
                    self.fetch.set((self.context.engine.resources.fetchedResource(resource: resource)
                    |> deliverOnMainQueue).start(error: { _ in finish(nil, nil) }))
                    return
                }
                finish(nil, nil)
            }))
        }))
    }

    private func select(_ peer: EnginePeer.Id, _ done: @escaping ([PGTelegramWindow.Bound]) -> Void) {
        guard let model = ranker else { fallback = true; done([]); return }
        let token = generation, history = self.history, recent = previous, blocked = reserved, language = self.language
        let includeSeen = self.includeSeen
        worker.async { [weak self] in
            let now = Date().timeIntervalSince1970
            let picks = model.page(history: history, reserved: blocked, previous: recent, language: language, now: now, includeSeen: includeSeen)
            let ids = picks.map { $0.id }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                guard !ids.isEmpty else {
                    if self.order.isEmpty && self.misses > 0 { self.fallback = true }
                    else { self.exhausted = true }
                    done([])
                    return
                }
                let finish: (PGTelegramWindow.Result) -> Void = { [weak self] result in
                    guard let self, self.generation == token else { return }
                    self.cancel()
                    guard case let .ready(rows, _) = result else {
                        self.fallback = true
                        done([])
                        return
                    }
                    for pick in picks { self.reasons[pick.id] = pick.reason }
                    self.reserved.formUnion(ids)
                    self.previous = Array((self.previous + rows.map { $0.row.tiktokId }).suffix(9))
                    self.order.append(contentsOf: rows.map { $0.row.mid })
                    self.misses = rows.isEmpty ? self.misses + 1 : 0
                    if self.misses >= 3 { self.fallback = true }
                    done(rows)
                }
                let timer = DispatchWorkItem { finish(.unavailable) }
                self.timeout = timer
                DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timer)
                self.window.read(context: self.context, snapshot: model.snapshot, peerId: peer, ids: ids, completion: finish)
            }
        }
    }
}


final class PGHiddenScreen: UITableViewController {
    private let model: PGRecommendations
    private let ru: Bool
    private var topics: [UInt16] = []
    private var authors: [UInt64] = []

    init(model: PGRecommendations, russian: Bool) {
        self.model = model
        ru = russian
        super.init(style: .insetGrouped)
        topics = model.history.hiddenTags.sorted()
        authors = model.history.hiddenAuthors.sorted()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = ru ? "Скрытые" : "Hidden"
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
    }
    @objc private func close() { dismiss(animated: true) }
    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? topics.count : authors.count
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? (ru ? "Темы" : "Topics") : (ru ? "Авторы" : "Creators")
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        if topics.isEmpty && authors.isEmpty { return ru ? "Ничего не скрыто" : "Nothing hidden" }
        return ru ? "Нажмите на строку, чтобы снова видеть такие клипы." : "Tap an entry to show these clips again."
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        if indexPath.section == 0 {
            let key = topics[indexPath.row]
            cell.textLabel?.text = PGTopics.shared?.names[key] ?? "#\(key)"
        } else {
            let key = authors[indexPath.row]
            cell.textLabel?.text = "@" + (model.history.authorNames[key] ?? String(key))
        }
        cell.imageView?.image = UIImage(systemName: "eye.slash")
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section == 0 { model.toggle(topic: topics.remove(at: indexPath.row)) }
        else { model.toggle(author: authors.remove(at: indexPath.row), handle: "") }
        tableView.reloadData()
    }
}
